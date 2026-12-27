//! Search positions are monotone but several matches can start in the same
//! combining cell. Delta-code starts and widths, with a checkpoint every 64
//! results for fast indexed navigation and viewport highlighting.
const GROUP: usize = 64;
#[derive(Default, Debug, PartialEq, Eq)]
pub(super) struct Hits {
    groups: Vec<Checkpoint>,
    bytes: Vec<u8>,
    len: usize,
    last: u64,
}

#[derive(Debug, PartialEq, Eq)]
struct Checkpoint {
    offset: usize,
    start: u64,
    end: u64,
}

fn write_number(bytes: &mut Vec<u8>, mut n: u64) {
    while n >= 128 {
        bytes.push(n as u8 | 128);
        n >>= 7;
    }
    bytes.push(n as u8);
}
fn read_number(bytes: &mut &[u8]) -> u64 {
    let mut n = 0;
    for shift in (0..64).step_by(7) {
        let (b, rest) = bytes.split_first().unwrap();
        *bytes = rest;
        n |= u64::from(b & 127) << shift;
        if b & 128 == 0 {
            break;
        }
    }
    n
}
impl Hits {
    pub fn len(&self) -> usize {
        self.len
    }
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
    pub fn push(&mut self, (start, end): (u64, u64)) {
        if self.len.is_multiple_of(GROUP) {
            self.groups.push(Checkpoint {
                offset: self.bytes.len(),
                start,
                end,
            });
            self.last = start;
        }
        write_number(&mut self.bytes, start - self.last);
        write_number(&mut self.bytes, end - start);
        self.len += 1;
        self.last = start;
    }
    // Keep the encoded prefix in place. Only the final retained group needs
    // decoding to recover the write offset and the base for the next delta.
    pub fn retain_before(&mut self, cut: u64) {
        let keep = self.partition(cut, false);
        if keep == self.len {
            return;
        }
        self.len = keep;
        self.groups.truncate(keep.div_ceil(GROUP));
        let Some(first) = self.groups.last() else {
            self.bytes.clear();
            self.last = 0;
            return;
        };
        let mut rest = &self.bytes[first.offset..];
        self.last = first.start;
        for _ in 0..=(keep - 1) % GROUP {
            self.last += read_number(&mut rest);
            read_number(&mut rest);
        }
        self.bytes.truncate(self.bytes.len() - rest.len());
    }
    fn group(&self, n: usize) -> impl Iterator<Item = (u64, u64)> + '_ {
        let first = &self.groups[n];
        let mut pos = first.start;
        let mut bytes = &self.bytes[first.offset..];
        let remaining = (self.len - GROUP * n).min(GROUP);
        (0..remaining).map(move |_| {
            pos += read_number(&mut bytes);
            (pos, pos + read_number(&mut bytes))
        })
    }
    pub fn iter_from(&self, index: usize) -> impl Iterator<Item = (u64, u64)> + '_ {
        (index / GROUP..self.groups.len())
            .flat_map(move |n| self.group(n).skip(index.saturating_sub(n * GROUP)))
    }
    pub fn get(&self, index: usize) -> Option<(u64, u64)> {
        self.iter_from(index).next()
    }
    // Search by start or end. A glyph can contain several matches, so inspect
    // the preceding group even when a checkpoint starts exactly at the pivot.
    pub fn partition(&self, pivot: u64, by_end: bool) -> usize {
        if self.is_empty() {
            return 0;
        }
        let n = self
            .groups
            .partition_point(|first| {
                if by_end {
                    first.end <= pivot
                } else {
                    first.start < pivot
                }
            })
            .saturating_sub(1);
        n * GROUP
            + self
                .group(n)
                .take_while(|&(start, end)| if by_end { end <= pivot } else { start < pivot })
                .count()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn truncation_preserves_delta_encoding_when_appending_again() {
        // Exercise cuts on either side of checkpoints and inside repeated positions.
        for repeats in [1, 3, 70] {
            for cut in 0..=200 {
                let mut hits = Hits::default();
                let mut expected = Hits::default();
                for i in 0..192 {
                    let start = (i / repeats) * 1024;
                    let hit = (start, start + 256);
                    hits.push(hit);
                    if start < cut * 1024 {
                        expected.push(hit);
                    }
                }
                hits.retain_before(cut * 1024);
                assert_eq!(hits, expected);
                for n in 0..70 {
                    let start = cut * 1024 + n;
                    hits.push((start, start + 1));
                    expected.push((start, start + 1));
                }
                assert_eq!(hits, expected);
            }
        }
    }
    #[test]
    fn compressed_positions_agree_with_a_flat_index() {
        let expected: Vec<_> = (0..900u64)
            .map(|i| {
                let pos = u64::from(u32::MAX) + i / 100 * 1000;
                (pos, pos + 2)
            })
            .collect();
        let mut hits = Hits::default();
        for &hit in &expected {
            hits.push(hit);
        }
        for i in 0..expected.len() {
            assert_eq!(hits.get(i), Some(expected[i]));
            for offset in [0, 1, 2, 3] {
                let pivot = expected[i].0 + offset;
                assert_eq!(
                    hits.partition(pivot, false),
                    expected.partition_point(|h| h.0 < pivot)
                );
                assert_eq!(
                    hits.partition(pivot, true),
                    expected.partition_point(|h| h.1 <= pivot)
                );
            }
        }
        assert_eq!(hits.get(expected.len()), None);
    }
}
