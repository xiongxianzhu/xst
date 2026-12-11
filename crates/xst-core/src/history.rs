//! Immutable scrollback, grouped so rows share allocation and formatting costs.
//! Log lines commonly differ only in their timestamp or line number. Store each
//! line's unique middle and borrow its matching prefix/suffix from a small
//! set of representative lines in its block. Any row can be read without decoding earlier rows.
use super::{ArchivedRow, OutputDirectory, StyleRuns};
use std::{collections::VecDeque, ops::Range, sync::Arc};

const ROW_BITS: u32 = 7;
const ROWS: usize = 1 << ROW_BITS;
const TEMPLATES: usize = 4;
#[derive(Default)]
pub(super) struct History {
    blocks: VecDeque<Block>,
    first: usize,
    len: usize,
}
#[derive(Default)]
struct Block {
    data: Vec<u8>,
    palette: Option<Box<Palette>>,
    rows: Vec<RowIndex>,
    shapes: Vec<Shape>,
    templates: [Range<usize>; TEMPLATES],
    template_count: usize,
    last_format: [Option<u8>; 2],
    formats: Vec<(OutputDirectory, Option<StyleRuns>)>,
}
// Each block has at most 128 rows and at most 128 shapes. The largest
// possible encoded block (128 rows × 1024 columns × 133 bytes) fits in 25 bits.
#[derive(Clone, Copy)]
struct RowIndex(u32);
impl RowIndex {
    fn new(end: usize, shape: usize) -> Self {
        debug_assert!(end <= (u32::MAX >> ROW_BITS) as usize && shape < ROWS);
        Self((end as u32) << ROW_BITS | shape as u32)
    }
    fn end(self) -> usize {
        (self.0 >> ROW_BITS) as usize
    }
    fn shape(self) -> usize {
        self.0 as usize & (ROWS - 1)
    }
}

#[derive(PartialEq, Eq)]
struct Shape {
    columns: u16,
    prefix: u16,
    suffix: u16,
    format: u8,
    template: u8,
    wrapped: bool,
    plain_ascii: bool,
}
pub(super) struct Row<'a> {
    pub cwd: &'a OutputDirectory,
    pub styles: &'a Option<StyleRuns>,
    pub columns: u16,
    pub wrapped: bool,
    pub plain_ascii: bool,
    block: &'a Block,
    prefix: Range<usize>,
    middle: Range<usize>,
    suffix: Range<usize>,
}

// Dense chunks of digits or other small alphabets need fewer bits per byte.
// The row index stays in decoded coordinates, so looking up one row never
// decompresses surrounding rows.
struct Palette {
    values: [u8; 32],
    bits: usize,
}
impl Palette {
    fn pack(data: &[u8]) -> Option<(Self, Vec<u8>)> {
        // Small, already prefix-compressed blocks do not repay a second pass.
        if data.len() < 1024 {
            return None;
        }
        let mut values = [0; 32];
        let mut ids = [u8::MAX; 256];
        let mut count = 0usize;
        for &byte in data {
            if ids[byte as usize] == u8::MAX {
                if count == values.len() {
                    return None;
                }
                values[count] = byte;
                ids[byte as usize] = count as u8;
                count += 1;
            }
        }
        let bits = (count.next_power_of_two().trailing_zeros() as usize).max(1);
        let len = (data.len() * bits).div_ceil(8);
        // A trailing zero lets reads straddling two bytes access a full word.
        if (len + 1 + size_of::<Self>()) * 5 > data.len() * 4 {
            return None;
        }
        let mut packed = Vec::with_capacity(len + 1);
        let mut pending = 0u16;
        let mut available = 0;
        for &byte in data {
            pending |= u16::from(ids[byte as usize]) << available;
            available += bits;
            if available >= 8 {
                packed.push(pending as u8);
                pending >>= 8;
                available -= 8;
            }
        }
        if available != 0 {
            packed.push(pending as u8);
        }
        packed.push(0);
        Some((Self { values, bits }, packed))
    }
    fn copy(&self, data: &[u8], start: usize, out: &mut [u8]) {
        let mask = (1 << self.bits) - 1;
        let mut bit = start * self.bits;
        for dest in out {
            let at = bit / 8;
            let pair = u16::from_le_bytes([data[at], data[at + 1]]);
            *dest = self.values[usize::from(pair >> (bit % 8)) & mask];
            bit += self.bits;
        }
    }
}
impl Row<'_> {
    pub fn with_bytes<T>(&self, f: impl FnOnce(&[u8]) -> T) -> T {
        let data = &self.block.data;
        if self.block.palette.is_none() {
            if self.prefix.is_empty() && self.suffix.is_empty() {
                return f(&data[self.middle.clone()]);
            }
            if self.middle.is_empty() && self.suffix.is_empty() {
                return f(&data[self.prefix.clone()]);
            }
        }
        let size = self.prefix.len() + self.middle.len() + self.suffix.len();
        let mut inline = [0; 256];
        let mut heap;
        let dest = if size <= inline.len() {
            &mut inline[..size]
        } else {
            heap = vec![0; size];
            &mut heap
        };
        let (prefix, rest) = dest.split_at_mut(self.prefix.len());
        let (middle, suffix) = rest.split_at_mut(self.middle.len());
        if let Some(palette) = &self.block.palette {
            palette.copy(data, self.prefix.start, prefix);
            palette.copy(data, self.middle.start, middle);
            palette.copy(data, self.suffix.start, suffix);
        } else {
            prefix.copy_from_slice(&data[self.prefix.clone()]);
            middle.copy_from_slice(&data[self.middle.clone()]);
            suffix.copy_from_slice(&data[self.suffix.clone()]);
        }
        f(dest)
    }
}

fn same<T: ?Sized>(a: &Option<Arc<T>>, b: &Option<Arc<T>>) -> bool {
    match (a, b) {
        (Some(a), Some(b)) => Arc::ptr_eq(a, b),
        (None, None) => true,
        _ => false,
    }
}
impl Block {
    fn push(&mut self, row: ArchivedRow, glyphs: &[u8]) {
        let kind = usize::from(row.wrapped);
        let identical = |(cwd, styles): &(OutputDirectory, Option<StyleRuns>)| {
            same(cwd, &row.cwd) && same(styles, &row.styles)
        };
        // Soft-wrapped continuation lines often alternate styles with the
        // beginning of the next log line. Keep both in circulation.
        let format = self.last_format[kind]
            .map(usize::from)
            .filter(|&i| identical(&self.formats[i]))
            .or_else(|| {
                self.formats
                    .iter()
                    .enumerate()
                    .rev()
                    .take(8)
                    .find(|(_, f)| identical(f))
                    .map(|(i, _)| i)
            })
            .unwrap_or_else(|| {
                self.formats.push((row.cwd, row.styles));
                self.formats.len() - 1
            });
        self.last_format[kind] = Some(format as u8);
        let (mut base, mut prefix, mut suffix) = (0, 0, 0);
        for (n, range) in self.templates[..self.template_count].iter().enumerate() {
            let pattern = &self.data[range.clone()];
            let p = pattern
                .iter()
                .zip(glyphs)
                .take_while(|(a, b)| a == b)
                .count()
                .min(u16::MAX as usize);
            let s = pattern[p..]
                .iter()
                .rev()
                .zip(glyphs[p..].iter().rev())
                .take_while(|(a, b)| a == b)
                .count()
                .min(u16::MAX as usize);
            if p + s > prefix + suffix {
                (base, prefix, suffix) = (n, p, s);
                if prefix + suffix == glyphs.len() {
                    break;
                }
            }
        }
        // Save a genuinely different line as another template. An unrelated
        // block of noisy output still stores each byte only once.
        if self.template_count < TEMPLATES && prefix + suffix < glyphs.len().div_ceil(2) {
            base = self.template_count;
            self.templates[base] = self.data.len()..self.data.len() + glyphs.len();
            self.template_count += 1;
            prefix = 0;
            suffix = 0;
        }
        self.data
            .extend_from_slice(&glyphs[prefix..glyphs.len() - suffix]);
        let shape = Shape {
            columns: row.columns,
            prefix: prefix as u16,
            suffix: suffix as u16,
            format: format as u8,
            template: base as u8,
            wrapped: row.wrapped,
            plain_ascii: row.plain_ascii,
        };
        // Nearby log lines and wrapped continuations repeat a small set of
        // layouts. Bound lookup cost even when every row is different.
        let id = self
            .shapes
            .iter()
            .enumerate()
            .rev()
            .take(8)
            .find(|(_, s)| **s == shape)
            .map(|(i, _)| i)
            .unwrap_or_else(|| {
                self.shapes.push(shape);
                self.shapes.len() - 1
            });
        self.rows.push(RowIndex::new(self.data.len(), id));
        if self.rows.len() == ROWS {
            if let Some((palette, packed)) = Palette::pack(&self.data) {
                self.data = packed;
                self.palette = Some(Box::new(palette));
            } else {
                self.data.shrink_to_fit();
            }
            self.shapes.shrink_to_fit();
            self.formats.shrink_to_fit();
        }
    }
    fn get(&self, n: usize) -> Row<'_> {
        let index = self.rows[n];
        let e = &self.shapes[index.shape()];
        let start = if n == 0 { 0 } else { self.rows[n - 1].end() };
        let template = &self.templates[usize::from(e.template)];
        let (cwd, styles) = &self.formats[e.format as usize];
        Row {
            cwd,
            styles,
            columns: e.columns,
            wrapped: e.wrapped,
            plain_ascii: e.plain_ascii,
            block: self,
            prefix: template.start..template.start + usize::from(e.prefix),
            middle: start..index.end(),
            suffix: template.end - usize::from(e.suffix)..template.end,
        }
    }
}
impl History {
    pub fn len(&self) -> usize {
        self.len
    }
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
    pub fn row(&self, index: usize) -> Row<'_> {
        debug_assert!(index < self.len);
        let pos = self.first + index;
        self.blocks[pos / ROWS].get(pos % ROWS)
    }
    pub fn last_styles(&self, wrapped: bool) -> Option<&StyleRuns> {
        let block = self.blocks.back()?;
        let index = block.last_format[usize::from(wrapped)]?;
        block.formats[usize::from(index)].1.as_ref()
    }
    pub fn push(&mut self, row: ArchivedRow, glyphs: &[u8]) {
        if self.blocks.back().is_none_or(|b| b.rows.len() == ROWS) {
            self.blocks.push_back(Block::default());
        }
        self.blocks.back_mut().unwrap().push(row, glyphs);
        self.len += 1;
    }
    // Preserve complete blocks across a width change when none of their
    // rows must reflow. Both deques stay directly indexable by block number.
    pub fn transfer_fitting_block(
        &mut self,
        target: &mut Self,
        width: usize,
    ) -> Option<(usize, usize)> {
        if target.len != 0 && (self.first != 0 || target.blocks.back()?.rows.len() != ROWS) {
            return None;
        }
        let block = self.blocks.front()?;
        let entries = &block.rows[self.first..];
        let mut cells = 0;
        for index in entries {
            let row = &block.shapes[index.shape()];
            if row.wrapped || usize::from(row.columns) > width {
                return None;
            }
            cells += usize::from(row.columns);
        }
        let count = entries.len();
        if target.len == 0 {
            target.first = self.first;
        }
        target.blocks.push_back(self.blocks.pop_front().unwrap());
        self.first = 0;
        self.len -= count;
        target.len += count;
        Some((count, cells))
    }
    pub fn pop_front(&mut self) -> usize {
        let block = &self.blocks[0];
        let n = block.shapes[block.rows[self.first].shape()].columns;
        self.first += 1;
        self.len -= 1;
        if self.first == self.blocks[0].rows.len() {
            self.blocks.pop_front();
            self.first = 0;
        }
        usize::from(n)
    }
    pub fn truncate(&mut self, len: usize) {
        if len == 0 {
            *self = Self::default();
            return;
        }
        let end = self.first + len;
        self.blocks.truncate(end.div_ceil(ROWS));
        let last = self.blocks.back_mut().unwrap();
        last.rows.truncate((end - 1) % ROWS + 1);
        let row = last.rows.last().unwrap();
        if last.rows.len() < ROWS
            && let Some(palette) = last.palette.take()
        {
            let mut data = vec![0; row.end()];
            palette.copy(&last.data, 0, &mut data);
            last.data = data;
        } else if last.palette.is_none() {
            last.data.truncate(row.end());
        }
        last.shapes
            .truncate(last.rows.iter().map(|i| i.shape()).max().unwrap() + 1);
        last.template_count =
            last.templates[..last.template_count].partition_point(|r| r.end <= row.end());
        for range in &mut last.templates[last.template_count..] {
            *range = 0..0;
        }
        // Format ids are interned and may recur out of order.
        last.formats
            .truncate(usize::from(last.shapes.iter().map(|e| e.format).max().unwrap()) + 1);
        last.last_format = [false, true].map(|wrapped| {
            last.rows
                .iter()
                .rev()
                .map(|i| &last.shapes[i.shape()])
                .find(|e| e.wrapped == wrapped)
                .map(|e| e.format)
        });
        self.len = len;
    }
    pub fn fits_hard_lines(&self, width: usize) -> bool {
        self.blocks.iter().enumerate().all(|(n, block)| {
            let start = if n == 0 { self.first } else { 0 };
            block.rows[start..]
                .iter()
                .map(|i| &block.shapes[i.shape()])
                .all(|e| !e.wrapped && usize::from(e.columns) <= width)
        })
    }
    #[cfg(test)]
    pub fn disable_ascii_search(&mut self) {
        for b in &mut self.blocks {
            for row in &mut b.shapes {
                row.plain_ascii = false;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn packed_ranges_restore_each_symbol_width_and_reject_high_entropy() {
        for size in [1, 3, 4, 7, 9, 17, 32] {
            let input: Vec<u8> = (0..4093)
                .map(|i| if i % 29 == 0 { 0 } else { (i % size) as u8 * 7 })
                .collect();
            let (palette, packed) = Palette::pack(&input).unwrap();
            for start in 0..input.len() {
                let len = 11.min(input.len() - start);
                let mut actual = [0; 11];
                palette.copy(&packed, start, &mut actual[..len]);
                assert_eq!(&actual[..len], &input[start..start + len]);
            }
        }
        assert!(Palette::pack(&(0..2000).map(|i| (i % 33) as u8).collect::<Vec<_>>()).is_none());
    }
    #[test]
    fn truncated_packed_block_can_accept_unrelated_replacement_rows() {
        let mut h = History::default();
        for n in 0..ROWS {
            let bytes: Vec<_> = (0..73).map(|i| ((n * 13 + i * 7) % 29) as u8).collect();
            h.push(
                ArchivedRow {
                    cwd: None,
                    styles: None,
                    columns: 73,
                    wrapped: false,
                    plain_ascii: false,
                },
                &bytes,
            );
        }
        assert!(h.blocks[0].palette.is_some());
        h.truncate(95);
        assert!(h.blocks[0].palette.is_none());
        for n in 95..ROWS {
            let bytes = [n as u8; 61];
            h.push(
                ArchivedRow {
                    cwd: None,
                    styles: None,
                    columns: 61,
                    wrapped: false,
                    plain_ascii: false,
                },
                &bytes,
            );
        }
        for n in 0..ROWS {
            h.row(n).with_bytes(|actual| {
                if n < 95 {
                    let expect: Vec<_> = (0..73).map(|i| ((n * 13 + i * 7) % 29) as u8).collect();
                    assert_eq!(actual, expect);
                } else {
                    assert_eq!(actual, &[n as u8; 61]);
                }
            });
        }
    }
    #[test]
    fn every_shape_fits_the_index_and_truncation_allows_new_shapes() {
        let last = RowIndex::new(128 * 1024 * 133, ROWS - 1);
        assert_eq!((last.end(), last.shape()), (128 * 1024 * 133, ROWS - 1));
        let mut history = History::default();
        for n in 0..ROWS {
            history.push(
                ArchivedRow {
                    cwd: None,
                    styles: None,
                    columns: n as u16,
                    wrapped: false,
                    plain_ascii: true,
                },
                &[b'Y'; 2],
            );
        }
        assert_eq!(history.blocks[0].shapes.len(), ROWS);
        history.truncate(57);
        for n in 57..ROWS {
            history.push(
                ArchivedRow {
                    cwd: None,
                    styles: None,
                    columns: n as u16,
                    wrapped: true,
                    plain_ascii: false,
                },
                &[b'Z'; 3],
            );
        }
        for n in 0..ROWS {
            let row = history.row(n);
            assert_eq!(row.columns as usize, n);
            assert_eq!(row.wrapped, n >= 57);
            row.with_bytes(|bytes| {
                assert_eq!(bytes, if n < 57 { &b"YY"[..] } else { &b"ZZZ"[..] })
            });
        }
    }
    #[test]
    fn block_slices_survive_front_eviction_and_tail_replacement() {
        let mut history = History::default();
        let mut expected = VecDeque::new();
        let template = vec![b'a'; 70_000]; // Prefix may exceed the compact field.
        for pass in 0..2 {
            for n in 0..270 {
                let bytes = match n % 5 {
                    0 => template.clone(),
                    1 => vec![],
                    2 => format!("row {pass} repeated end {n}").into_bytes(),
                    3 => [template.as_slice(), b"z"].concat(),
                    _ => [b"z", template.as_slice()].concat(),
                };
                let cwd: OutputDirectory =
                    Some(std::path::Path::new(if n % 2 == 0 { "/a" } else { "/b" }).into());
                history.push(
                    ArchivedRow {
                        cwd: cwd.clone(),
                        styles: None,
                        columns: 32,
                        plain_ascii: true,
                        wrapped: false,
                    },
                    &bytes,
                );
                expected.push_back((cwd, bytes));
            }
            for (i, (cwd, bytes)) in expected.iter().enumerate() {
                let row = history.row(i);
                assert_eq!(row.cwd, cwd);
                row.with_bytes(|got| assert_eq!(got, bytes));
            }
            for _ in 0..145 {
                assert_eq!(history.pop_front(), 32);
                expected.pop_front();
            }
            history.truncate(93);
            expected.truncate(93);
        }
    }
}
