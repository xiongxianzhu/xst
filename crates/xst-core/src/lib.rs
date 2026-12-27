//! Single-owner terminal grid. C callers serialize access on the UI thread.
mod directory_links;
mod history;
mod search_hits;
use history::History;
use search_hits::Hits;
mod monitor;
mod otp;
mod sftp;
use std::time::{Duration, Instant};
use std::{ffi::c_void, mem, slice};
const DEFAULT: u32 = u32::MAX;
const RGB: u32 = 1 << 24;
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Style {
    fg: u32,
    bg: u32,
    flags: u32,
}
impl Default for Style {
    fn default() -> Self {
        Self {
            fg: DEFAULT,
            bg: DEFAULT,
            flags: 0,
        }
    }
}
// A single Unicode scalar fits inline. Allocate only for combining sequences.
#[derive(Clone)]
enum Glyph {
    Inline([u8; 4], u8),
    Combined(String),
}
impl Glyph {
    fn scalar(c: char) -> Self {
        let mut bytes = [0; 4];
        let len = c.encode_utf8(&mut bytes).len();
        Self::Inline(bytes, len as u8)
    }
    fn bytes(&self) -> &[u8] {
        match self {
            Self::Inline(data, len) => &data[..*len as usize],
            Self::Combined(s) => s.as_bytes(),
        }
    }
    fn append(&mut self, c: char) {
        if let Self::Inline(..) = self {
            *self = Self::Combined(std::str::from_utf8(self.bytes()).unwrap().to_owned());
        }
        if let Self::Combined(text) = self {
            text.push(c)
        }
    }
}
#[derive(Clone)]
struct Cell {
    text: Glyph,
    width: u8,
    style: Style,
}
// A live row stores only a prefix. Missing cells within the PTY width are
// ordinary default blanks, including when read through the C ABI.
static BLANK: Cell = Cell {
    text: Glyph::Inline([0; 4], 0),
    width: 1,
    style: Style {
        fg: DEFAULT,
        bg: DEFAULT,
        flags: 0,
    },
};
fn extend_row(row: &mut Vec<Cell>, end: usize) {
    if row.len() < end {
        row.resize(end, BLANK.clone());
    }
}
impl Cell {
    fn blank(style: Style) -> Self {
        Self {
            text: Glyph::Inline([0; 4], 0),
            width: 1,
            style,
        }
    }
}
#[derive(Default)]
enum State {
    #[default]
    Ground,
    Escape,
    Charset,
    Csi,
    IgnoreCsi,
    String {
        osc: bool,
        escaped: bool,
    },
}
const HISTORY_LINES: usize = 50_000;
const HISTORY_CELLS: usize = 4 * 1024 * 1024;
// History is immutable. Store glyph bytes once and share the style of consecutive cells.
type OutputDirectory = Option<std::sync::Arc<std::path::Path>>;
type StyleRuns = std::sync::Arc<[(usize, Style)]>;
struct ArchivedRow {
    cwd: OutputDirectory,
    styles: Option<StyleRuns>,
    columns: u16,
    plain_ascii: bool,
    wrapped: bool,
}
impl ArchivedRow {
    fn new(
        cells: &[Cell],
        wrapped: bool,
        cwd: OutputDirectory,
        previous: Option<&StyleRuns>,
        glyphs: &mut Vec<u8>,
    ) -> Self {
        glyphs.clear();
        glyphs.reserve(cells.len());
        let prior = previous.map_or(&[][..], |p| p.as_ref());
        let mut shared = true;
        let mut run_count = 0;
        let mut plain_ascii = true;
        let mut styles = Vec::new();
        let mut style = Style::default();
        for (column, cell) in cells.iter().enumerate().filter(|(_, c)| c.width != 0) {
            if cell.style != style {
                let run = (column, cell.style);
                if shared && prior.get(run_count) != Some(&run) {
                    styles.extend_from_slice(&prior[..run_count]);
                    shared = false;
                }
                if !shared {
                    styles.push(run);
                }
                run_count += 1;
                style = cell.style;
            }
            let bytes = cell.text.bytes();
            match (cell.width, bytes) {
                // Zero is an empty cell; a literal space remains selectable text.
                (1, []) => {
                    plain_ascii = false;
                    glyphs.push(0);
                }
                (1, [ascii @ 32..=126]) => glyphs.push(*ascii),
                (width, _) => {
                    plain_ascii = false;
                    glyphs.extend([width, bytes.len() as u8]);
                    glyphs.extend_from_slice(bytes);
                }
            }
        }
        Self {
            cwd,
            styles: if run_count == 0 {
                None
            } else if shared && run_count == prior.len() {
                previous.cloned()
            } else if shared {
                Some(prior[..run_count].into())
            } else {
                Some(styles.into())
            },
            columns: u16::try_from(cells.len()).expect("bounded grid width"),
            plain_ascii,
            wrapped,
        }
    }
}
impl history::Row<'_> {
    fn decode(&self, mut push: impl FnMut(Cell)) {
        self.visit(usize::from(self.columns), |_, bytes, width, style| {
            let mut cell = Cell::blank(style);
            cell.width = width;
            if bytes.len() <= 4 {
                let mut inline = [0; 4];
                inline[..bytes.len()].copy_from_slice(bytes);
                cell.text = Glyph::Inline(inline, bytes.len() as u8);
            } else {
                cell.text = Glyph::Combined(str::from_utf8(bytes).unwrap().to_owned());
            }
            push(cell);
        });
    }
    fn visit(&self, cols: usize, mut visit: impl FnMut(usize, &[u8], u8, Style)) {
        self.with_bytes(|mut data| {
            let mut styles = self.styles.as_deref().unwrap_or_default().iter().peekable();
            let mut style = Style::default();
            let mut x = 0;
            while !data.is_empty() {
                let (width, bytes, end) = match data[0] {
                    0 => (1, &data[..0], 1),
                    width @ (1 | 2) => {
                        let end = 2 + usize::from(data[1]);
                        (width, &data[2..end], end)
                    }
                    _ => (1, &data[..1], 1),
                };
                if x + usize::from(width) > cols {
                    break;
                }
                if styles.peek().is_some_and(|run| run.0 == x) {
                    style = styles.next().unwrap().1;
                }
                visit(x, bytes, width, style);
                x += usize::from(width);
                data = &data[end..];
            }
        });
    }
}
#[repr(C)]
#[derive(Default)]
pub struct ScrollCopy {
    source: u32,
    destination: u32,
    count: u32,
}
#[derive(Default)]
struct Search {
    query: String,
    hits: Hits,
    index: usize,
    stale: bool,
    // Absolute row after the last complete archived logical line scanned.
    stable_end: u64,
}
pub struct Grid {
    output_cwd: OutputDirectory,
    row_cwds: Vec<OutputDirectory>,
    links: directory_links::Links,
    search: Search,
    inactive: Option<Box<Grid>>,
    alternate: bool,
    margins: (usize, usize),
    history: History,
    archive_bytes: Vec<u8>,
    history_cells: usize,
    top_line: u64,
    painted_origin: u64,
    first_edited: u64,
    output_scrolled: bool,
    offset: usize,
    rows: Vec<Vec<Cell>>,
    cols: usize,
    x: usize,
    y: usize,
    pending_wrap: bool,
    style: Style,
    state: State,
    control_bytes: Vec<u8>,
    in_prompt: bool,
    in_input: bool,
    command_started: Option<Instant>,
    completed_command: Duration,
    utf8: Vec<u8>,
    dirty: Vec<bool>,
    // Conservative right edge of painted content per live row. The PTY grid
    // stays full-sized even when the renderer does not need all its pixels.
    paint_cols: Vec<usize>,
    wrapped: Vec<bool>,
    reply: Vec<u8>,
    saved: (usize, usize),
    visible: bool,
    app_keys: bool,
    wrap: bool,
    bracketed: bool,
}
fn width(c: char) -> usize {
    match c as u32 {
        0x300..=0x36f
        | 0x1ab0..=0x1aff
        | 0x1dc0..=0x1dff
        | 0x200d
        | 0xfe00..=0xfe0f
        | 0xfe20..=0xfe2f => 0,
        0x1100..=0x115f
        | 0x2e80..=0xa4cf
        | 0xac00..=0xd7a3
        | 0xf900..=0xfaff
        | 0xfe10..=0xfe19
        | 0xfe30..=0xfe6f
        | 0xff01..=0xff60
        | 0xffe0..=0xffe6
        | 0x1f300..=0x1faff
        | 0x20000..=0x3fffd => 2,
        _ => 1,
    }
}
fn dimension(n: u32) -> usize {
    n.clamp(1, 1024) as usize
}
impl Grid {
    fn new(cols: u32, rows: u32) -> Self {
        let (cols, h) = (dimension(cols), dimension(rows));
        Self {
            search: Search::default(),
            output_cwd: None,
            row_cwds: vec![None; h],
            links: directory_links::Links::default(),
            inactive: None,
            alternate: false,
            margins: (0, h - 1),
            history: History::default(),
            archive_bytes: Vec::new(),
            history_cells: 0,
            top_line: 0,
            painted_origin: 0,
            first_edited: 0,
            output_scrolled: false,
            offset: 0,
            rows: vec![Vec::new(); h],
            cols,
            x: 0,
            y: 0,
            pending_wrap: false,
            style: Style::default(),
            state: State::Ground,
            control_bytes: Vec::new(),
            in_prompt: false,
            in_input: false,
            command_started: None,
            completed_command: Duration::ZERO,
            utf8: Vec::new(),
            dirty: vec![true; h],
            paint_cols: vec![0; h],
            wrapped: vec![false; h],
            reply: Vec::new(),
            saved: (0, 0),
            visible: true,
            app_keys: false,
            wrap: true,
            bracketed: false,
        }
    }
    fn switch_screen(&mut self, on: bool, mode: usize) {
        if self.alternate == on {
            return;
        }
        let (w, h) = (self.cols as u32, self.rows.len() as u32);
        let mut other = self
            .inactive
            .take()
            .unwrap_or_else(|| Box::new(Grid::new(w, h)));
        other.resize(w, h);
        // Swap screen-local data only. The decoder, replies and input modes
        // belong to the byte stream and survive a buffer switch.
        macro_rules! swap_fields {
            ($($field:ident),*) => { $(mem::swap(&mut self.$field, &mut other.$field);)* };
        }
        swap_fields!(
            rows,
            row_cwds,
            wrapped,
            paint_cols,
            history,
            history_cells,
            offset,
            top_line,
            x,
            y,
            saved,
            style,
            pending_wrap,
            margins
        );
        self.search.stable_end = 0;
        self.alternate = on;
        other.alternate = !on;
        if on && mode == 1049 {
            for y in 0..self.rows.len() {
                self.clear(y, 0, self.cols);
            }
            self.x = 0;
            self.y = 0;
            self.pending_wrap = false;
        }
        self.inactive = if !on && mode != 47 { None } else { Some(other) };
        self.first_edited = 0;
        self.dirty.fill(true);
    }
    fn archive(&mut self, row: &mut Vec<Cell>, wrapped: bool, cwd: OutputDirectory) {
        self.top_line += 1;
        if self.alternate {
            return;
        }
        while row.last().is_some_and(|c| {
            c.width == 1 && c.text.bytes().is_empty() && c.style.bg == DEFAULT && c.style.flags == 0
        }) {
            row.pop();
        }
        self.history_cells += row.len();
        let previous = self.history.last_styles(wrapped);
        let archived = ArchivedRow::new(row, wrapped, cwd, previous, &mut self.archive_bytes);
        self.history.push(archived, &self.archive_bytes);
        while self.history.len() > HISTORY_LINES || self.history_cells > HISTORY_CELLS {
            // Cutting through a wrapped line can change which matches overlap.
            if self.search.stable_end != 0 && self.history.row(0).wrapped {
                self.search.stable_end = 0;
            }
            self.history_cells -= self.history.pop_front();
        }
        if self.offset > 0 {
            self.offset = (self.offset + 1).min(self.history.len());
        }
    }
    fn scroll(&mut self, delta: i32) -> bool {
        let offset = self
            .offset
            .saturating_add_signed(delta as isize)
            .min(self.history.len());
        if offset == self.offset {
            return false;
        }
        self.offset = offset;
        self.dirty.fill(true);
        true
    }
    fn visit_row(&self, y: usize, visit: impl FnMut(usize, &[u8], u8, Style)) -> bool {
        self.visit_absolute(self.history.len() - self.offset + y, visit)
    }
    fn visit_absolute(&self, y: usize, mut visit: impl FnMut(usize, &[u8], u8, Style)) -> bool {
        if y < self.history.len() {
            let row = self.history.row(y);
            row.visit(self.cols, visit);
            return row.wrapped;
        }
        let i = y - self.history.len();
        for (x, cell) in self.live_cells(i).enumerate().filter(|(_, c)| c.width != 0) {
            visit(x, cell.text.bytes(), cell.width, cell.style);
        }
        self.wrapped[i]
    }
    fn live_cells(&self, y: usize) -> impl Iterator<Item = &Cell> {
        self.rows[y]
            .iter()
            .chain(std::iter::repeat(&BLANK))
            .take(self.cols)
    }
    // Preserve logical lines when the normal screen changes width. Full-screen
    // applications own their alternate-screen layout and redraw it themselves.
    fn reflow_rows(&mut self, width: usize) {
        let mut rows = Vec::new();
        let mut wraps = Vec::new();
        let mut extents = Vec::new();
        let mut row = Vec::new();
        let mut directories = Vec::new();
        let mut row_cwd = None;
        if !self.history.fits_hard_lines(width) {
            let mut old_history = mem::take(&mut self.history);
            let oldest = self.top_line - old_history.len() as u64;
            let anchor = old_history.len() - self.offset;
            let mut anchor_line = oldest;
            self.top_line = oldest;
            self.history_cells = 0;
            let mut index = 0;
            while !old_history.is_empty() {
                if row.is_empty()
                    && let Some((count, cells)) =
                        old_history.transfer_fitting_block(&mut self.history, width)
                {
                    if (index..index + count).contains(&anchor) {
                        anchor_line = self.top_line + (anchor - index) as u64;
                    }
                    self.top_line += count as u64;
                    self.history_cells += cells;
                    index += count;
                    continue;
                }
                let archived = old_history.row(0);
                if index == anchor {
                    anchor_line = self.top_line + u64::from(row.len() == width);
                }
                index += 1;
                // Hard lines that still fit can skip cell decoding.
                if row.is_empty() && !archived.wrapped && usize::from(archived.columns) <= width {
                    self.top_line += 1;
                    self.history_cells += usize::from(archived.columns);
                    archived.with_bytes(|bytes| {
                        self.history.push(
                            ArchivedRow {
                                cwd: archived.cwd.clone(),
                                styles: archived.styles.clone(),
                                columns: archived.columns,
                                wrapped: false,
                                plain_ascii: archived.plain_ascii,
                            },
                            bytes,
                        )
                    });
                    old_history.pop_front();
                    continue;
                }
                archived.decode(|mut cell| {
                    let span = usize::from(cell.width).min(width);
                    if row.len() + span > width {
                        self.archive(&mut row, true, row_cwd.take());
                        row.clear();
                    }
                    if row.is_empty() {
                        row_cwd = archived.cwd.clone();
                    }
                    cell.width = span as u8;
                    let style = cell.style;
                    row.push(cell);
                    if span == 2 {
                        row.push(Cell {
                            width: 0,
                            ..Cell::blank(style)
                        });
                    }
                });
                if !archived.wrapped {
                    self.archive(&mut row, false, row_cwd.take());
                    row.clear();
                }
                old_history.pop_front();
            }
            while self.history.len() > HISTORY_LINES || self.history_cells > HISTORY_CELLS {
                self.history_cells -= self.history.pop_front();
            }
            if self.offset > 0 {
                self.offset =
                    (self.top_line.saturating_sub(anchor_line) as usize).min(self.history.len());
            }
        }
        let mut cursor = (0, 0, false);
        let mut saved = (0, 0);
        for (y, source) in mem::take(&mut self.rows).into_iter().enumerate() {
            let cursor_col = self.x + usize::from(self.pending_wrap);
            let mut used = self.paint_cols[y];
            if y == self.y {
                used = used.max(cursor_col);
            }
            if y == self.saved.1 {
                used = used.max(self.saved.0);
            }
            for (x, mut cell) in source
                .into_iter()
                .chain(std::iter::repeat_with(|| BLANK.clone()))
                .take(used)
                .enumerate()
            {
                if cell.width == 0 {
                    continue;
                }
                let span = usize::from(cell.width).min(width);
                if row.len() + span > width {
                    directories.push(row_cwd.take());
                    extents.push(row.len());
                    rows.push(mem::take(&mut row));
                    wraps.push(true);
                }
                if y == self.y && (x..x + span).contains(&cursor_col) {
                    cursor = (row.len() + cursor_col - x, rows.len(), false);
                }
                if y == self.saved.1 && (x..x + span).contains(&self.saved.0) {
                    saved = (row.len() + self.saved.0 - x, rows.len());
                }
                if row.is_empty() {
                    row_cwd = self.row_cwds[y].clone();
                }
                cell.width = span as u8;
                let style = cell.style;
                row.push(cell);
                if span == 2 {
                    row.push(Cell {
                        width: 0,
                        ..Cell::blank(style)
                    });
                }
            }
            if y == self.y && cursor_col >= used {
                cursor = (row.len().min(width - 1), rows.len(), row.len() == width);
            }
            if y == self.saved.1 && self.saved.0 >= used {
                saved = (row.len().min(width - 1), rows.len());
            }
            if !self.wrapped[y] || y + 1 == self.wrapped.len() {
                directories.push(row_cwd.take());
                extents.push(row.len());
                rows.push(mem::take(&mut row));
                wraps.push(false);
            }
        }
        self.row_cwds = directories;
        self.rows = rows;
        self.wrapped = wraps;
        self.paint_cols = extents;
        (self.x, self.y, self.pending_wrap) = cursor;
        self.saved = saved;
    }
    fn resize(&mut self, cols: u32, rows: u32) {
        let (w, h) = (dimension(cols), dimension(rows));
        if w == self.cols && h == self.rows.len() {
            return;
        }
        self.search.stale = true;
        self.search.stable_end = 0;
        let reflow = w != self.cols && !self.alternate;
        if reflow {
            self.reflow_rows(w);
        }
        // ConPTY repaints from the top of its own live buffer after resizing.
        // Pulling history into that region would overwrite archived lines and
        // displace the prompt. Unix PTYs do not replay the viewport.
        let pull = if self.alternate || cfg!(windows) {
            0
        } else {
            h.saturating_sub(self.rows.len()).min(self.history.len())
        };
        if pull > 0 {
            let mut directories = Vec::with_capacity(h);
            let mut restored = Vec::with_capacity(h);
            let mut extents = Vec::with_capacity(h);
            let mut wraps = Vec::with_capacity(h);
            let keep = self.history.len() - pull;
            for i in keep..self.history.len() {
                let archived = self.history.row(i);
                self.history_cells -= usize::from(archived.columns);
                let mut cells = Vec::with_capacity(usize::from(archived.columns));
                archived.decode(|cell| {
                    let wide = cell.width == 2;
                    let style = cell.style;
                    cells.push(cell);
                    if wide {
                        cells.push(Cell {
                            width: 0,
                            ..Cell::blank(style)
                        });
                    }
                });
                directories.push(archived.cwd.clone());
                extents.push(cells.len());
                wraps.push(archived.wrapped);
                restored.push(cells);
            }
            self.history.truncate(keep);
            directories.append(&mut self.row_cwds);
            self.row_cwds = directories;
            restored.append(&mut self.rows);
            wraps.append(&mut self.wrapped);
            extents.append(&mut self.paint_cols);
            self.rows = restored;
            self.wrapped = wraps;
            self.paint_cols = extents;
            self.top_line -= pull as u64;
            self.offset = self.offset.saturating_sub(pull);
            self.y += pull;
            self.saved.1 += pull;
        }
        let skip = (self.y + 1).saturating_sub(h);
        for i in 0..skip {
            let mut row = mem::take(&mut self.rows[i]);
            let cwd = self.row_cwds[i].take();
            self.archive(&mut row, self.wrapped[i], cwd);
        }
        self.row_cwds.drain(..skip);
        self.row_cwds.resize(h, None);
        self.rows.drain(..skip);
        self.paint_cols.drain(..skip);
        self.paint_cols.resize(h, 0);
        for extent in &mut self.paint_cols {
            *extent = (*extent).min(w);
        }
        self.wrapped.drain(..skip);
        self.wrapped.resize(h, false);
        if w != self.cols && !reflow {
            self.wrapped.fill(false);
        }
        self.margins = (0, h - 1);
        self.y -= skip;
        self.saved.1 = self.saved.1.saturating_sub(skip).min(h - 1);
        for r in &mut self.rows {
            r.truncate(w);
            Self::repair(r);
        }
        self.rows.resize_with(h, Vec::new);
        self.cols = w;
        self.x = self.x.min(w - 1);
        if !reflow {
            self.pending_wrap = false;
        }
        if reflow {
            self.saved.0 = self.saved.0.min(w - 1);
        }
        self.first_edited = 0;
        self.dirty = vec![true; h];
    }
    fn repair(row: &mut [Cell]) {
        for i in 0..row.len() {
            if (row[i].width == 2 && row.get(i + 1).is_none_or(|v| v.width != 0))
                || (row[i].width == 0 && (i == 0 || row[i - 1].width != 2))
            {
                row[i] = Cell::blank(row[i].style);
            }
        }
    }
    fn edited(&mut self, y: usize) {
        self.dirty[y] = true;
        self.first_edited = self.first_edited.min(self.top_line + y as u64);
    }

    // Reuse only the intersection of the previous and current viewport that
    // precedes every intervening edit. A cursor jump or erase naturally shortens it.
    fn begin_frame(&mut self, rows: u32, reuse: bool) -> ScrollCopy {
        let rows = u64::from(rows).min(self.rows.len() as u64);
        let origin = self.top_line - self.offset as u64;
        let previous = mem::replace(&mut self.painted_origin, origin);
        let edited = mem::replace(&mut self.first_edited, u64::MAX);
        let first = previous.max(origin);
        let end = (previous.min(origin) + rows).min(edited);
        if !reuse || origin == previous || end <= first {
            return ScrollCopy::default();
        }
        let dst = (first - origin) as usize;
        let count = (end - first) as usize;
        self.dirty[dst..dst + count].fill(false);
        ScrollCopy {
            source: (first - previous) as u32,
            destination: dst as u32,
            count: count as u32,
        }
    }
    fn clear(&mut self, y: usize, mut start: usize, mut end: usize) {
        if start >= end {
            return;
        }
        let r = &mut self.rows[y];
        if r.get(start).is_some_and(|c| c.width == 0) {
            start = start.saturating_sub(1)
        }
        if r.get(end - 1).is_some_and(|c| c.width == 2) {
            end = (end + 1).min(self.cols)
        }
        if end == self.cols {
            self.wrapped[y] = false;
        }
        if self.style == BLANK.style && end >= r.len() {
            r.truncate(start);
        } else {
            extend_row(r, end);
            r[start..end].fill(Cell::blank(self.style));
        }
        if self.style.bg != DEFAULT || self.style.flags & 6 != 0 {
            self.paint_cols[y] = self.paint_cols[y].max(end);
        } else if end >= self.paint_cols[y] {
            self.paint_cols[y] = self.paint_cols[y].min(start);
        }
        self.edited(y);
    }
    fn lf(&mut self, soft: bool) {
        self.wrapped[self.y] = soft;
        self.pending_wrap = false;
        if self.y == self.margins.1 {
            self.shift_rows(self.margins.0, self.margins.1, 1, true, true);
        } else {
            self.y = (self.y + 1).min(self.rows.len() - 1);
        }
    }
    fn shift_rows(&mut self, first: usize, last: usize, count: usize, up: bool, archive: bool) {
        let count = count.min(last - first + 1);
        let full = first == 0 && last + 1 == self.rows.len() && up && archive;
        if full {
            for i in 0..count {
                let mut row = mem::take(&mut self.rows[i]);
                let cwd = self.row_cwds[i].take();
                self.archive(&mut row, self.wrapped[i], cwd);
                row.clear();
                self.rows[i] = row;
            }
            self.output_scrolled = !self.alternate;
        } else {
            self.edited(first);
        }
        let range = first..=last;
        if up {
            self.row_cwds[range.clone()].rotate_left(count);
            self.rows[range.clone()].rotate_left(count);
            self.wrapped[range.clone()].rotate_left(count);
            self.paint_cols[range.clone()].rotate_left(count);
        } else {
            self.row_cwds[range.clone()].rotate_right(count);
            self.rows[range.clone()].rotate_right(count);
            self.wrapped[range.clone()].rotate_right(count);
            self.paint_cols[range.clone()].rotate_right(count);
        }
        let blank = if up { last + 1 - count } else { first };
        for y in blank..blank + count {
            self.clear(y, 0, self.cols);
        }
        self.dirty[range].fill(true);
    }
    // A printable ASCII span shares one style. Clear only the wide characters
    // that straddle its boundaries; the cells inside it will all be replaced.
    fn put_ascii(&mut self, mut bytes: &[u8]) {
        while !bytes.is_empty() {
            if self.wrap && self.pending_wrap {
                self.x = 0;
                self.lf(true);
            }
            self.row_cwds[self.y].clone_from(&self.output_cwd);
            let count = bytes.len().min(self.cols - self.x);
            let end = self.x + count;
            let row = &mut self.rows[self.y];
            extend_row(row, end);
            if self.x > 0 && row[self.x].width == 0 {
                row[self.x - 1] = Cell::blank(self.style);
            }
            let split_wide = row[end - 1].width == 2 && end < self.cols;
            if split_wide {
                row[end] = Cell::blank(self.style);
            }
            if end + usize::from(split_wide) == self.cols {
                self.wrapped[self.y] = false;
            }
            for (cell, &byte) in row[self.x..end].iter_mut().zip(bytes) {
                *cell = Cell {
                    text: Glyph::Inline([byte, 0, 0, 0], 1),
                    width: 1,
                    style: Style {
                        flags: self.style.flags
                            | if self.in_prompt {
                                32
                            } else if self.in_input {
                                128
                            } else {
                                0
                            },
                        ..self.style
                    },
                };
            }
            let painted_end =
                if split_wide && (self.style.bg != DEFAULT || self.style.flags & 6 != 0) {
                    end + 1
                } else {
                    end
                };
            self.paint_cols[self.y] = self.paint_cols[self.y].max(painted_end);
            self.edited(self.y);
            self.pending_wrap = end == self.cols;
            self.x = end.min(self.cols - 1);
            bytes = &bytes[count..];
        }
    }
    fn put(&mut self, c: char) {
        let w = width(c).min(self.cols);
        if w == 0 {
            if self.x == 0 && !self.pending_wrap {
                return;
            }
            let mut i = if self.pending_wrap {
                self.x
            } else {
                self.x - 1
            };
            extend_row(&mut self.rows[self.y], i + 1);
            if self.rows[self.y][i].width == 0 {
                i = i.saturating_sub(1)
            }
            let cell = &mut self.rows[self.y][i];
            if cell.text.bytes().len() < 128 {
                self.paint_cols[self.y] = self.paint_cols[self.y].max(i + usize::from(cell.width));
                cell.text.append(c);
                self.edited(self.y)
            }
            return;
        }
        if self.wrap && (self.pending_wrap || self.x + w > self.cols) {
            self.x = 0;
            self.lf(true)
        }
        if self.x + w > self.cols {
            return;
        }
        self.row_cwds[self.y].clone_from(&self.output_cwd);
        self.clear(self.y, self.x, self.x + w);
        extend_row(&mut self.rows[self.y], self.x + w);
        self.rows[self.y][self.x] = Cell {
            text: Glyph::scalar(c),
            width: w as u8,
            style: Style {
                flags: self.style.flags
                    | if self.in_prompt {
                        32
                    } else if self.in_input {
                        128
                    } else {
                        0
                    },
                ..self.style
            },
        };
        if w == 2 {
            self.rows[self.y][self.x + 1].width = 0
        }
        self.paint_cols[self.y] = self.paint_cols[self.y].max(self.x + w);
        self.x += w;
        self.pending_wrap = self.x == self.cols;
        self.x = self.x.min(self.cols - 1);
    }
    fn word_range(&self, row: usize, col: usize) -> Option<(usize, usize)> {
        if row >= self.rows.len() || col >= self.cols {
            return None;
        }
        let mut first = row;
        while first > 0 {
            let y = first - 1;
            let wrapped = if y < self.offset {
                self.history
                    .row(self.history.len() - self.offset + y)
                    .wrapped
            } else {
                self.wrapped[y - self.offset]
            };
            if !wrapped {
                break;
            }
            first = y;
        }
        let stride = self.cols + 1;
        let hit = row * stride + col;
        let mut start = None;
        let mut selected = None;
        for y in first..self.rows.len() {
            let mut reaches_margin = false;
            let wrapped = self.visit_row(y, |x, bytes, width, _| {
                let left = y * stride + x;
                let right = left + usize::from(width);
                let c = std::str::from_utf8(bytes).unwrap().chars().next();
                let word = c.is_some_and(|ch| {
                    !ch.is_whitespace() && !"'\"`()[]{}<>|;,，。；、！？（）【】《》“”".contains(ch)
                });
                if word {
                    let from = *start.get_or_insert(left);
                    if from <= hit && hit < right {
                        selected = Some((from, right));
                    }
                } else {
                    start = None;
                    if left <= hit && hit < right && c.is_some_and(|ch| !ch.is_whitespace()) {
                        selected = Some((left, right));
                    }
                }
                reaches_margin = x + usize::from(width) == self.cols && word;
            });
            if !wrapped || !reaches_margin {
                start = None;
            }
            if y >= row && (!wrapped || start.is_none() || start.is_some_and(|v| v > hit)) {
                break;
            }
        }
        selected
    }
    // Endpoints include the right margin so a hard newline can be selected.
    fn selection(&self, anchor: usize, head: usize) -> String {
        let stride = self.cols + 1;
        let limit = self.rows.len() * stride - 1;
        let start = anchor.min(head).min(limit);
        let end = anchor.max(head).min(limit);
        let origin = self.viewport_origin();
        self.history_selection(origin + start as u64, origin + end as u64)
    }
    fn viewport_origin(&self) -> u64 {
        (self.top_line - self.offset as u64) * (self.cols + 1) as u64
    }
    fn select_all(&self) -> (u64, u64) {
        let stride = (self.cols + 1) as u64;
        let start = (self.top_line - self.history.len() as u64) * stride;
        // Ignore unused rows below the output, even when viewing scrollback.
        for y in (0..self.history.len() + self.rows.len()).rev() {
            let mut end = 0;
            self.visit_absolute(y, |x, bytes, width, _| {
                if !bytes.is_empty() {
                    end = x + usize::from(width);
                }
            });
            if end > 0 {
                return (start, start + y as u64 * stride + end as u64);
            }
        }
        (0, 0)
    }
    fn history_selection(&self, anchor: u64, head: u64) -> String {
        let stride = self.cols + 1;
        let first = (self.top_line - self.history.len() as u64) * stride as u64;
        let last = (self.history.len() + self.rows.len()) * stride - 1;
        let relative = |pos: u64| pos.saturating_sub(first).min(last as u64) as usize;
        let start = relative(anchor.min(head));
        let end = relative(anchor.max(head));
        if start == end {
            return String::new();
        }
        let mut result = String::new();
        for y in start / stride..=end / stride {
            let mut occupied = result.len();
            let wrapped = self.visit_absolute(y, |x, bytes, width, _| {
                let pos = y * stride + x;
                if pos >= end || pos + usize::from(width) <= start {
                    return;
                }
                if bytes.is_empty() {
                    result.push(' ');
                } else {
                    result.push_str(std::str::from_utf8(bytes).unwrap());
                    occupied = result.len();
                }
            });
            result.truncate(occupied);
            if y < end / stride && !wrapped {
                result.push('\n');
            }
        }
        result
    }
    fn matches(&self, query: &str) -> Hits {
        self.scan_matches(query, 0, Hits::default())
    }
    fn scan_matches(&self, query: &str, from: usize, mut hits: Hits) -> Hits {
        if query.is_empty() {
            return hits;
        }
        let stride = self.cols + 1;
        let base = (self.top_line - self.history.len() as u64) * stride as u64;
        let mut line = String::new();
        // Map UTF-8 byte offsets to grid boundaries, including wide glyphs.
        let mut spans = Vec::new();
        let total = self.history.len() + self.rows.len();
        for y in from..total {
            // On these hard lines one byte is one visible cell. Search the
            // archive directly; wrapped lines still use the logical-line map.
            if y < self.history.len()
                && let row = self.history.row(y)
                && row.plain_ascii
                && !row.wrapped
                && line.is_empty()
            {
                row.with_bytes(|bytes| {
                    let text = str::from_utf8(&bytes[..bytes.len().min(self.cols)]).unwrap();
                    let start = base + (y * stride) as u64;
                    for (i, m) in text.match_indices(query) {
                        hits.push((start + i as u64, start + (i + m.len()) as u64));
                    }
                });
                continue;
            }
            let mut occupied = (line.len(), spans.len());
            let wrapped = self.visit_absolute(y, |x, bytes, width, _| {
                let pos = y * stride + x;
                spans.push((line.len(), pos, pos + width as usize));
                if bytes.is_empty() {
                    line.push(' ');
                } else {
                    line.push_str(std::str::from_utf8(bytes).unwrap());
                    occupied = (line.len(), spans.len());
                }
            });
            // Match the same text as copying, excluding unused right-margin cells.
            line.truncate(occupied.0);
            spans.truncate(occupied.1);
            let continues = wrapped && y + 1 < total;
            if continues && line.len() < 4096.max(query.len()).saturating_add(query.len()) {
                continue;
            }
            let mut matched_end = 0;
            for (i, _) in line.match_indices(query) {
                matched_end = i + query.len();
                let first = spans.partition_point(|s| s.0 <= i) - 1;
                let last = spans.partition_point(|s| s.0 < i + query.len()) - 1;
                hits.push((base + spans[first].1 as u64, base + spans[last].2 as u64));
            }
            if continues {
                // Only the still-unmatched suffix can start a match in the
                // next chunk of this logical line. Keep cell boundaries for
                // wide and combining glyphs when cutting inside a cluster.
                let mut drop = matched_end.max(line.len().saturating_sub(query.len() - 1));
                while !line.is_char_boundary(drop) {
                    drop += 1;
                }
                let first = if drop == line.len() {
                    spans.len()
                } else {
                    spans.partition_point(|s| s.0 <= drop) - 1
                };
                line.drain(..drop);
                spans.drain(..first);
                for span in &mut spans {
                    span.0 = span.0.saturating_sub(drop);
                }
            } else {
                line.clear();
                spans.clear();
            }
        }
        hits
    }
    fn reveal(&mut self, (start, end): (u64, u64)) -> (u32, u32) {
        let stride = (self.cols + 1) as u64;
        let first = self.top_line - self.offset as u64;
        let height = self.rows.len() as u64;
        if start / stride < first || (end - 1) / stride >= first + height {
            let offset = self.top_line.saturating_sub(start / stride) as i32;
            self.scroll(offset - self.offset as i32);
        }
        let top = (self.top_line - self.offset as u64) * stride;
        (
            (start - top) as u32,
            (end - top).min(height * stride - 1) as u32,
        )
    }
    fn find_text(&mut self, query: &str, from: u32, backward: bool) -> Option<(u32, u32)> {
        let hits = self.matches(query);
        if hits.is_empty() {
            return None;
        }
        let pivot = (self.top_line - self.offset as u64) * (self.cols + 1) as u64 + u64::from(from);
        let next = hits.partition(pivot, false);
        let i = if backward {
            (next + hits.len() - 1) % hits.len()
        } else {
            next % hits.len()
        };
        Some(self.reveal(hits.get(i).unwrap()))
    }
    fn refresh_matches(&mut self, query: &str, changed: bool) -> Hits {
        if query.is_empty() {
            self.search.stable_end = 0;
            return Hits::default();
        }
        let oldest = self.top_line - self.history.len() as u64;
        let end = self.search.stable_end;
        let stride = (self.cols + 1) as u64;
        let mut hits = mem::take(&mut self.search.hits);
        // Absolute hit positions survive scrolling unless a match was evicted.
        let from = if !changed && end > oldest && hits.get(0).is_none_or(|h| h.0 >= oldest * stride)
        {
            hits.retain_before(end * stride);
            (end - oldest) as usize
        } else {
            hits = Hits::default();
            0
        };
        // A logical line may straddle the archive and the editable screen.
        let mut complete = self.history.len();
        while complete > 0 && self.history.row(complete - 1).wrapped {
            complete -= 1;
        }
        self.search.stable_end = oldest + complete as u64;
        self.scan_matches(query, from, hits)
    }
    fn search_output(&mut self, query: &str, step: i32) -> (u32, u32) {
        let changed = self.search.query != query;
        if changed || self.search.stale {
            let previous = self.search.hits.get(self.search.index);
            let hits = self.refresh_matches(query, changed);
            let last = hits.len().saturating_sub(1);
            self.search.index = if changed {
                last
            } else {
                previous.map_or(last, |hit| hits.partition(hit.0, false).min(last))
            };
            self.search.hits = hits;
            if changed {
                self.search.query = query.to_owned();
            }
            self.search.stale = false;
            self.dirty.fill(true);
            self.first_edited = 0;
        }
        let count = self.search.hits.len();
        if count == 0 {
            return (0, 0);
        }
        if changed || step != 0 {
            if !changed {
                self.search.index =
                    (self.search.index as i64 + i64::from(step)).rem_euclid(count as i64) as usize;
            }
            self.reveal(self.search.hits.get(self.search.index).unwrap());
            self.dirty.fill(true);
            self.first_edited = 0;
        }
        (self.search.index as u32 + 1, count as u32)
    }
    fn sgr(&mut self, p: &[usize]) {
        let mut i = 0;
        while i < p.len() {
            match p[i] {
                0 => self.style = Style::default(),
                1 => self.style.flags |= 1,
                4 => self.style.flags |= 2,
                7 => self.style.flags |= 4,
                22 => self.style.flags &= !1,
                24 => self.style.flags &= !2,
                27 => self.style.flags &= !4,
                30..=37 => self.style.fg = (p[i] - 30) as u32,
                40..=47 => self.style.bg = (p[i] - 40) as u32,
                90..=97 => self.style.fg = (p[i] - 90 + 8) as u32,
                100..=107 => self.style.bg = (p[i] - 100 + 8) as u32,
                39 => self.style.fg = DEFAULT,
                49 => self.style.bg = DEFAULT,
                v @ (38 | 48) => {
                    let color = match p.get(i + 1) {
                        Some(5) if i + 2 < p.len() => {
                            i += 2;
                            Some(p[i].min(255) as u32)
                        }
                        Some(2) if i + 4 < p.len() => {
                            let c = RGB
                                | (p[i + 2].min(255) as u32) << 16
                                | (p[i + 3].min(255) as u32) << 8
                                | p[i + 4].min(255) as u32;
                            i += 4;
                            Some(c)
                        }
                        _ => None,
                    };
                    if let Some(c) = color {
                        if v == 38 {
                            self.style.fg = c
                        } else {
                            self.style.bg = c
                        }
                    }
                }
                _ => {}
            }
            i += 1;
        }
    }
    fn csi(&mut self, bytes: &[u8], cmd: u8) {
        // fish finishes terminal capability negotiation when it receives DA1.
        if cmd == b'c' && (bytes.is_empty() || bytes == b"0") {
            self.reply.extend(b"\x1b[?1;0c");
            return;
        }
        let private = bytes.first() == Some(&b'?');
        let b = if private { &bytes[1..] } else { bytes };
        if !b.iter().all(|c| c.is_ascii_digit() || *c == b';') {
            return;
        }
        let p: Vec<usize> = b
            .split(|&c| c == b';')
            .map(|n| {
                n.iter()
                    .fold(0usize, |s, c| (s * 10 + (c - b'0') as usize).min(65535))
            })
            .collect();
        let n = p[0].max(1);
        let h = self.rows.len();
        if private {
            if matches!(cmd, b'h' | b'l') {
                for m in p {
                    let on = cmd == b'h';
                    match m {
                        1 => self.app_keys = on,
                        7 => self.wrap = on,
                        25 => self.visible = on,
                        47 | 1047 | 1049 => self.switch_screen(on, m),
                        1048 if on => self.saved = (self.x, self.y),
                        1048 => {
                            self.x = self.saved.0.min(self.cols - 1);
                            self.y = self.saved.1.min(h - 1);
                        }
                        2004 => self.bracketed = on,
                        _ => {}
                    }
                }
            }
            return;
        }
        match cmd {
            b'A' => self.y = self.y.saturating_sub(n),
            b'B' => self.y = (self.y + n).min(h - 1),
            b'C' => self.x = (self.x + n).min(self.cols - 1),
            b'D' => self.x = self.x.saturating_sub(n),
            b'G' => self.x = (n - 1).min(self.cols - 1),
            b'd' => self.y = (n - 1).min(h - 1),
            b'H' | b'f' => {
                self.y = (n - 1).min(h - 1);
                self.x = p
                    .get(1)
                    .copied()
                    .unwrap_or(1)
                    .saturating_sub(1)
                    .min(self.cols - 1)
            }
            b'K' => match p[0] {
                0 => self.clear(self.y, self.x, self.cols),
                1 => self.clear(self.y, 0, self.x + 1),
                2 => self.clear(self.y, 0, self.cols),
                _ => {}
            },
            b'J' => match p[0] {
                3 => {
                    self.search.stable_end = 0;
                    self.history = History::default();
                    self.history_cells = 0;
                    self.offset = 0;
                    self.dirty.fill(true);
                }
                0 => {
                    self.clear(self.y, self.x, self.cols);
                    for y in self.y + 1..h {
                        self.clear(y, 0, self.cols)
                    }
                }
                1 => {
                    for y in 0..self.y {
                        self.clear(y, 0, self.cols)
                    }
                    self.clear(self.y, 0, self.x + 1)
                }
                2 => {
                    for y in 0..h {
                        self.clear(y, 0, self.cols)
                    }
                }
                _ => {}
            },
            b'r' => {
                let bottom = p.get(1).copied().filter(|v| *v > 0).unwrap_or(h);
                if n < bottom && bottom <= h {
                    self.margins = (n - 1, bottom - 1);
                    self.x = 0;
                    self.y = 0;
                }
            }
            b'L' | b'M' if (self.margins.0..=self.margins.1).contains(&self.y) => {
                self.shift_rows(self.y, self.margins.1, n, cmd == b'M', false)
            }
            b'S' | b'T' => self.shift_rows(self.margins.0, self.margins.1, n, cmd == b'S', true),
            b'P' | b'@' => {
                let end = self.cols;
                let r = &mut self.rows[self.y];
                extend_row(r, end);
                let k = n.min(end - self.x);
                if cmd == b'P' {
                    r[self.x..].rotate_left(k);
                    r[end - k..].fill(Cell::blank(self.style))
                } else {
                    r[self.x..].rotate_right(k);
                    r[self.x..self.x + k].fill(Cell::blank(self.style))
                }
                Self::repair(r);
                // Insert/delete can move text or introduce a styled blank at the right edge.
                self.paint_cols[self.y] = self.cols;
                self.edited(self.y)
            }
            b'X' => self.clear(self.y, self.x, (self.x + n).min(self.cols)),
            b'm' => {
                self.sgr(&p);
                return;
            }
            b's' => self.saved = (self.x, self.y),
            b'u' => {
                self.x = self.saved.0.min(self.cols - 1);
                self.y = self.saved.1.min(h - 1)
            }
            b'n' => {
                if p[0] == 6 {
                    self.reply
                        .extend(format!("\x1b[{};{}R", self.y + 1, self.x + 1).bytes())
                } else if p[0] == 5 {
                    self.reply.extend(b"\x1b[0n")
                }
                return;
            }
            _ => return,
        }
        self.pending_wrap = false;
    }
    fn finish_osc(&mut self) {
        // The first six bytes distinguish an OSC 133 marker and its optional parameters.
        // Parameters can include the entire command line and are never needed for timing.
        match self.control_bytes.as_slice() {
            b"133;C" | b"133;C;" => {
                self.in_prompt = false;
                self.in_input = false;
                self.command_started = Some(Instant::now());
            }
            b"133;D" | b"133;D;" => {
                self.in_prompt = false;
                self.in_input = false;
                if let Some(start) = self.command_started.take() {
                    self.completed_command = self.completed_command.max(start.elapsed());
                }
            }
            b"133;A" | b"133;A;" => {
                self.command_started = None;
                self.in_prompt = true;
                self.in_input = false;
            }
            b"133;B" | b"133;B;" => {
                self.in_prompt = false;
                self.in_input = true;
            }
            _ => {}
        }
    }
    fn feed(&mut self, mut data: &[u8]) {
        self.search.stale = !self.search.query.is_empty();
        while let Some((&c, rest)) = data.split_first() {
            if (32..=126).contains(&c)
                && matches!(self.state, State::Ground)
                && self.utf8.is_empty()
            {
                let len = 1 + rest.iter().take_while(|b| (32..=126).contains(*b)).count();
                self.put_ascii(&data[..len]);
                data = &data[len..];
                continue;
            }
            data = rest;
            let state = mem::take(&mut self.state);
            match state {
                State::Ground => {
                    if !self.utf8.is_empty() && c & 0xc0 != 0x80 {
                        self.utf8.clear();
                        self.put('\u{fffd}')
                    }
                    match c {
                        27 => self.state = State::Escape,
                        13 => {
                            self.x = 0;
                            self.pending_wrap = false
                        }
                        10..=12 => self.lf(false),
                        8 => {
                            self.x = self.x.saturating_sub(1);
                            self.pending_wrap = false
                        }
                        9 => {
                            self.x = ((self.x / 8 + 1) * 8).min(self.cols - 1);
                            self.pending_wrap = false
                        }
                        32..=126 => self.put(c as char),
                        128..=255 => {
                            self.utf8.push(c);
                            match std::str::from_utf8(&self.utf8) {
                                Ok(s) => {
                                    let ch = s.chars().next().unwrap();
                                    self.utf8.clear();
                                    self.put(ch)
                                }
                                Err(e) if e.error_len().is_some() => {
                                    self.utf8.clear();
                                    self.put('\u{fffd}')
                                }
                                _ => {}
                            }
                        }
                        _ => {}
                    }
                }
                State::Escape => match c {
                    b'[' => {
                        self.control_bytes.clear();
                        self.state = State::Csi;
                    }
                    b']' | b'P' | b'_' | b'^' => {
                        self.control_bytes.clear();
                        self.state = State::String {
                            osc: c == b']',
                            escaped: false,
                        };
                    }
                    b'(' | b')' => self.state = State::Charset,
                    b'7' => self.saved = (self.x, self.y),
                    b'8' => {
                        self.x = self.saved.0.min(self.cols - 1);
                        self.y = self.saved.1.min(self.rows.len() - 1)
                    }
                    b'D' => self.lf(false),
                    b'M' => {
                        self.pending_wrap = false;
                        if self.y == self.margins.0 {
                            self.shift_rows(self.y, self.margins.1, 1, false, false);
                        } else {
                            self.y = self.y.saturating_sub(1);
                        }
                    }
                    _ => {}
                },
                State::Csi => {
                    if (0x40..=0x7e).contains(&c) {
                        let bytes = mem::take(&mut self.control_bytes);
                        self.csi(&bytes, c);
                        self.control_bytes = bytes;
                    } else if self.control_bytes.len() < 128 {
                        self.control_bytes.push(c);
                        self.state = State::Csi
                    } else {
                        self.state = State::IgnoreCsi
                    }
                }
                State::IgnoreCsi => {
                    if !(0x40..=0x7e).contains(&c) {
                        self.state = State::IgnoreCsi
                    }
                }
                State::String { osc, escaped } => {
                    if c == 7 || (escaped && c == b'\\') {
                        if osc {
                            self.finish_osc();
                        }
                    } else if !matches!(c, 0x18 | 0x1a) {
                        if osc && !escaped && c != 27 && self.control_bytes.len() < 6 {
                            self.control_bytes.push(c);
                        }
                        self.state = State::String {
                            osc: osc && !escaped,
                            escaped: c == 27,
                        };
                    }
                }
                State::Charset => {}
            }
        }
    }
}
// Buffers passed to callbacks are borrowed only for that synchronous call.
type Visit = extern "C" fn(*mut c_void, u32, *const u8, usize, u8, Style);
#[unsafe(no_mangle)]
pub extern "C" fn xst_new(w: u32, h: u32) -> *mut Grid {
    Box::into_raw(Box::new(Grid::new(w, h)))
}
mod abi {
    #![allow(clippy::missing_safety_doc)]
    use super::*;
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn xst_free(g: *mut Grid) {
        if !g.is_null() {
            drop(unsafe { Box::from_raw(g) })
        }
    }
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn xst_feed(g: &mut Grid, p: *const u8, n: usize) -> bool {
        g.output_scrolled = false;
        if n > 0 {
            g.feed(unsafe { slice::from_raw_parts(p, n) });
            if g.offset > 0 && g.dirty.iter().any(|v| *v) {
                g.dirty.fill(true);
            }
        }
        g.output_scrolled
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_take_command_duration(g: &mut Grid) -> f64 {
        mem::take(&mut g.completed_command).as_secs_f64()
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_resize(g: &mut Grid, w: u32, h: u32) {
        g.resize(w, h)
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_scroll_position(g: &Grid, offset: &mut u32) -> u32 {
        *offset = g.offset as u32;
        g.history.len() as u32
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_scroll(g: &mut Grid, lines: i32) -> bool {
        g.scroll(lines)
    }
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn xst_find(
        g: &mut Grid,
        p: *const u8,
        n: usize,
        from: u32,
        backward: bool,
        start: &mut u32,
        end: &mut u32,
    ) -> bool {
        if n == 0 || p.is_null() {
            return false;
        }
        let Ok(query) = std::str::from_utf8(unsafe { slice::from_raw_parts(p, n) }) else {
            return false;
        };
        let Some(hit) = g.find_text(query, from, backward) else {
            return false;
        };
        (*start, *end) = hit;
        true
    }
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn xst_search(
        g: &mut Grid,
        p: *const u8,
        n: usize,
        step: i32,
        current: &mut u32,
    ) -> u32 {
        let bytes = if n == 0 || p.is_null() {
            &[]
        } else {
            unsafe { slice::from_raw_parts(p, n) }
        };
        let (index, total) = g.search_output(std::str::from_utf8(bytes).unwrap_or(""), step);
        *current = index;
        total
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_paint_extent(g: &Grid, cols: &mut u32, rows: &mut u32) {
        let mut right = 0;
        let mut bottom = 0;
        for y in 0..g.rows.len() {
            let extent = if y < g.offset {
                usize::from(g.history.row(g.history.len() - g.offset + y).columns).min(g.cols)
            } else {
                g.paint_cols[y - g.offset]
            };
            if extent > 0 {
                right = right.max(extent);
                bottom = y + 1;
            }
        }
        *cols = right as u32;
        *rows = bottom as u32;
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_begin_frame(g: &mut Grid, rows: u32, reuse: bool) -> ScrollCopy {
        g.begin_frame(rows, reuse)
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_row_dirty(g: &Grid, y: u32) -> bool {
        g.dirty.get(y as usize).copied().unwrap_or(false)
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_row(
        g: &mut Grid,
        y: u32,
        force: bool,
        ctx: *mut c_void,
        f: Visit,
    ) -> bool {
        let y = y as usize;
        if y >= g.rows.len() || (!force && !g.dirty[y]) {
            return false;
        }
        let start = (g.top_line - g.offset as u64 + y as u64) * (g.cols + 1) as u64;
        // Some ConPTY streams omit OSC 133 but retain Powerline delimiters.
        let mut powerline_end = 0;
        if cfg!(windows) && !g.alternate {
            g.visit_row(y, |x, b, span, _| {
                if matches!(b, [0xee, 0x82, 0xb0..=0xbf] | [0xee, 0x83, 0x80..=0x94]) {
                    powerline_end = x + usize::from(span);
                }
            });
        }
        let hits = &g.search.hits;
        let mut index = hits.partition(start, true);
        let mut remaining = hits.iter_from(index).peekable();
        g.visit_row(y, |x, bytes, width, mut style| {
            if x < powerline_end || (powerline_end != 0 && style.bg != DEFAULT) {
                style.flags |= 32;
            }
            if let Some(underline) = g.links.underline(y * g.cols + x) {
                style.flags = (style.flags & !2) | 64 | if underline { 2 } else { 0 };
            }
            let pos = start + x as u64;
            while remaining.peek().is_some_and(|hit| hit.1 <= pos) {
                remaining.next();
                index += 1;
            }
            if remaining
                .peek()
                .is_some_and(|hit| hit.0 < pos + u64::from(width))
            {
                style.flags |= if index == g.search.index { 16 } else { 8 };
            }
            f(ctx, x as u32, bytes.as_ptr(), bytes.len(), width, style)
        });
        g.dirty[y] = false;
        true
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_prompt_line(
        g: &Grid,
        ctx: *mut c_void,
        visit: extern "C" fn(*mut c_void, *const u8, usize),
    ) {
        let mut bytes = Vec::new();
        for cell in g.live_cells(g.y) {
            if cell.width == 0 {
                continue;
            }
            let text = cell.text.bytes();
            if text.is_empty() {
                bytes.push(b' ');
            } else {
                bytes.extend_from_slice(text);
            }
        }
        visit(ctx, bytes.as_ptr(), bytes.len());
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_word_range(
        g: &Grid,
        row: u32,
        col: u32,
        start: &mut u32,
        end: &mut u32,
    ) -> bool {
        if let Some((a, b)) = g.word_range(row as usize, col as usize) {
            *start = a as u32;
            *end = b as u32;
            return true;
        }
        false
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_viewport_origin(g: &Grid) -> u64 {
        g.viewport_origin()
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_select_all(g: &Grid, start: &mut u64, end: &mut u64) {
        (*start, *end) = g.select_all();
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_history_selection(
        g: &Grid,
        a: u64,
        b: u64,
        ctx: *mut c_void,
        visit: extern "C" fn(*mut c_void, *const u8, usize),
    ) {
        let text = g.history_selection(a, b);
        visit(ctx, text.as_ptr(), text.len());
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_selection(
        g: &Grid,
        anchor: u32,
        head: u32,
        ctx: *mut c_void,
        visit: extern "C" fn(*mut c_void, *const u8, usize),
    ) {
        let text = g.selection(anchor as usize, head as usize);
        visit(ctx, text.as_ptr(), text.len());
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_cursor(g: &Grid, x: &mut u32, y: &mut u32) -> u32 {
        *x = g.x as u32;
        *y = g.y as u32;
        (g.visible && g.offset == 0) as u32
            | (g.app_keys as u32) << 1
            | (g.bracketed as u32) << 2
            | (g.alternate as u32) << 3
    }
    #[unsafe(no_mangle)]
    pub extern "C" fn xst_reply(
        g: &mut Grid,
        ctx: *mut c_void,
        f: extern "C" fn(*mut c_void, *const u8, usize),
    ) {
        if !g.reply.is_empty() {
            f(ctx, g.reply.as_ptr(), g.reply.len());
            g.reply.clear()
        }
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn xst_cell(g: &Grid, x: u32, y: u32, ctx: *mut c_void, visit: Visit) {
    if let Some(row) = g.rows.get(y as usize)
        && (x as usize) < g.cols
    {
        let c = row.get(x as usize).unwrap_or(&BLANK);
        visit(
            ctx,
            x,
            c.text.bytes().as_ptr(),
            c.text.bytes().len(),
            c.width,
            c.style,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn line(g: &Grid, i: usize) -> String {
        g.rows[i]
            .iter()
            .map(|c| std::str::from_utf8(c.text.bytes()).unwrap())
            .collect()
    }
    #[test]
    fn osc_133_pairs_command_markers_across_reads_and_screen_changes() {
        let mut g = Grid::new(16, 4);
        for byte in b"\x1b]133;D;0\x07\x1bP133;C\x1b\\\x1b]133;Corrupt\x07" {
            g.feed(slice::from_ref(byte));
        }
        assert!(g.command_started.is_none());
        assert_eq!(abi::xst_take_command_duration(&mut g), 0.0);

        g.feed(b"\x1b]133;C;cmdline_url=");
        g.feed(&[b'x'; 2048]);
        assert_eq!(g.control_bytes, b"133;C;");
        g.feed(b"\x1b");
        assert!(g.command_started.is_none());
        g.feed(b"\\");
        let start = g.command_started.unwrap();
        g.command_started = Some(start - Duration::from_secs(10));
        g.feed(b"\x1b[?1049houtput\x1b[?1049l");
        // A second, short command in the same read must not hide the first completion.
        g.feed(b"\x1b]133;D;1\x07\x1b]133;C\x07\x1b]133;D\x1b\\ok");
        assert!(abi::xst_take_command_duration(&mut g) >= 10.0);
        assert_eq!(abi::xst_take_command_duration(&mut g), 0.0);
        assert_eq!(line(&g, 0), "ok");

        g.feed(b"\x1b]133;C\x07\x1b]133;A\x07\x1b]133;D;0\x07");
        assert_eq!(abi::xst_take_command_duration(&mut g), 0.0);
    }
    #[cfg(windows)]
    #[test]
    fn prompt_font_marker_stops_before_command_input() {
        let mut g = Grid::new(20, 2);
        g.feed("\x1b]133;A\x07A\x1b[31m中\x1b[0mB\x1b]133;B\x07cmd".as_bytes());
        assert_ne!(g.rows[0][0].style.flags & 32, 0);
        assert_ne!(g.rows[0][1].style.flags & 32, 0);
        assert_ne!(g.rows[0][3].style.flags & 32, 0);
        assert_eq!(g.rows[0][4].style.flags & 32, 0);
    }
    #[test]
    fn resizing_rewraps_visible_output_and_keeps_hard_breaks() {
        let mut g = Grid::new(12, 6);
        g.feed("abc中def\r\nnext".as_bytes());
        g.resize(5, 6);
        assert_eq!(line(&g, 0), "abc中");
        assert_eq!(line(&g, 1), "def");
        assert_eq!(line(&g, 2), "next");
        g.resize(12, 6);
        g.feed(b"!");
        assert_eq!(line(&g, 0), "abc中def");
        assert_eq!(line(&g, 1), "next!");
    }
    #[test]
    fn combined_glyph_survives_resize() {
        let mut g = Grid::new(4, 2);
        g.feed("e\u{301}中".as_bytes());
        g.resize(6, 2);
        assert_eq!(line(&g, 0), "e\u{301}中");
        assert_eq!(g.x, 3);
    }
    #[test]
    fn copy_preserves_hard_breaks_and_joins_wraps() {
        let mut g = Grid::new(4, 5);
        g.feed("abc中e\u{301}\r\n\r\nend".as_bytes());
        assert_eq!(g.selection(18, 0), "abc中e\u{301}\n\nend");
        assert_eq!(g.selection(6, 7), "中");
    }
    #[test]
    fn archived_cells_keep_width_styles_and_combining_text() {
        let mut g = Grid::new(8, 1);
        g.feed("A\x1b[31m中e\u{301}\x1b[0m!".as_bytes());
        let capture = |grid: &Grid| {
            let mut values = Vec::new();
            grid.visit_row(0, |x, text, width, style| {
                if !text.is_empty() {
                    values.push((x, text.to_vec(), width, style.fg));
                }
            });
            values
        };
        let live = capture(&g);
        g.feed(b"\r\n");
        g.scroll(1);
        assert_eq!(capture(&g), live);
        g.resize(2, 1);
        assert_eq!(g.selection(0, 2), "A");
    }
    #[test]
    fn search_can_reveal_the_same_old_output_as_full_scrollback() {
        let mut g = Grid::new(80, 4);
        g.feed(b"oldest marker\r\n");
        for _ in 0..5000 {
            g.feed(b"line of output\r\n");
        }
        assert_eq!(g.search_output("oldest marker", 0), (1, 1));
        assert_eq!(g.offset, g.history.len());
        assert_eq!(g.selection(0, 13), "oldest marker");
        g.scroll(i32::MIN);
        g.scroll(i32::MAX);
        assert_eq!(g.selection(0, 13), "oldest marker");
    }
    #[test]
    fn history_and_live_text_reflow_together() {
        let mut g = Grid::new(12, 3);
        let word = "12345678中文abcdefghijkl";
        g.feed(format!("{word}\r\nnext\r\nlast").as_bytes());
        for (width, height) in [(6, 2), (18, 4), (9, 3), (20, 5)] {
            g.resize(width, height);
            let (a, b) = g.find_text("中文abcdef", 0, false).unwrap();
            assert_eq!(g.selection(a as usize, b as usize), "中文abcdef");
            assert_eq!(g.matches(word).len(), 1);
        }
    }
    #[test]
    #[cfg(windows)]
    fn conpty_repaint_does_not_overwrite_history_on_grow() {
        let mut g = Grid::new(24, 3);
        g.feed(b"older\r\nrepeat\r\nrepeat\r\nuser@box$ ");
        g.resize(24, 6);
        g.feed(b"\x1b[Hrepeat\x1b[K\r\nrepeat\x1b[K\r\nuser@box$ \x1b[K\x1b[3;11H");
        g.feed(b"echo");
        let (a, b) = g.select_all();
        assert_eq!(
            g.history_selection(a, b),
            "older\nrepeat\nrepeat\nuser@box$ echo"
        );
        assert_eq!(g.matches("user@box").len(), 1);
    }
    #[test]
    fn incremental_search_agrees_with_full_scan_across_screen_changes() {
        let mut g = Grid::new(8, 3);
        let check = |g: &mut Grid, query: &str| {
            let (_, total) = g.search_output(query, 0);
            assert_eq!(g.search.hits, g.matches(query));
            assert_eq!(total as usize, g.search.hits.len());
        };
        let query = "中e\u{301}";
        g.feed("中e\u{301}\r\n".repeat(135).as_bytes());
        check(&mut g, query);
        g.search_output(query, -1);
        let anchored = g.search.hits.get(g.search.index).unwrap();
        // Finish a combining glyph on a later read, then overwrite a live row.
        for bytes in ["中e", "\u{301}", "\r\n", "\x1b[H\x1b[2Kother"] {
            g.feed(bytes.as_bytes());
            check(&mut g, query);
        }
        assert_eq!(g.search.hits.get(g.search.index), Some(anchored));
        for bytes in ["\x1b[?1049h中e\u{301}", "\x1b[?1049l", "\r\n新行"] {
            g.feed(bytes.as_bytes());
            check(&mut g, query);
        }
        for (cols, rows) in [(3, 5), (19, 3), (19, 8)] {
            g.resize(cols, rows);
            check(&mut g, query);
        }
        check(&mut g, "中");
        g.feed(b"\x1b[3J");
        check(&mut g, "中");
        check(&mut g, "");
    }
    #[test]
    fn incremental_search_rescans_the_logical_line_crossing_the_archive() {
        let mut g = Grid::new(5, 2);
        g.feed(b"aaaa\r\n");
        g.feed(&b"abcde".repeat(1100));
        let query = "deab";
        for bytes in [b"ab".as_slice(), b"\r\x1b[K", b"ab\r\nabcdeab\r\n"] {
            g.search_output(query, 0);
            g.feed(bytes);
            g.search_output(query, 0);
            assert_eq!(g.search.hits, g.matches(query));
        }
    }
    #[test]
    fn incremental_search_drops_evicted_hits() {
        let mut g = Grid::new(3, 1);
        g.feed(b"aaaaaa\r\naa\r\n");
        g.feed(&b"\r\n".repeat(HISTORY_LINES - 3));
        for _ in 0..4 {
            g.search_output("aa", 0);
            assert_eq!(g.search.hits, g.matches("aa"));
            g.feed(b"aa\r\n");
        }
    }
    #[test]
    fn compact_search_agrees_with_cell_search() {
        for width in 4..24 {
            let mut g = Grid::new(width, 3);
            for _ in 0..8 {
                g.feed(
                    "a\x1b[32mbc\x1b[0m\r\nabc abc \r\n中abc\r\nabcdefghi\r\n\x1b[4Gx\r\n"
                        .as_bytes(),
                );
            }
            let queries = [" ", "abc", "bc ", "中a", "defg", "x", "missing"];
            let fast = queries.map(|q| g.matches(q));
            g.history.disable_ascii_search();
            assert_eq!(fast, queries.map(|q| g.matches(q)));
        }
    }
    #[test]
    fn sparse_blank_rows_preserve_positions_and_styled_erases() {
        let mut g = Grid::new(1024, 1024);
        assert!(g.rows.iter().all(|r| r.capacity() == 0));
        g.feed(b"\x1b[1024;1000HX");
        assert_eq!(g.rows.iter().filter(|r| !r.is_empty()).count(), 1);
        assert_eq!(g.live_cells(0).count(), 1024);
        g.feed(b"\x1b[41m\x1b[K");
        assert_eq!(g.live_cells(1023).last().unwrap().style.bg, 1);
        g.feed(b"\x1b[0m\x1b[2K");
        assert!(g.rows[1023].is_empty());
        assert_eq!(g.live_cells(1023).last().unwrap().style.bg, DEFAULT);
    }
    #[test]
    fn reflow_preserves_a_viewport_anchored_inside_an_intact_block() {
        let mut g = Grid::new(24, 3);
        for n in 0..800 {
            g.feed(format!("row {n}\r\n").as_bytes());
            if n % 260 == 0 {
                g.feed(b"A wrapped line crossing this screen's right edge.\r\n");
            }
        }
        g.scroll(380);
        let before = g.selection(0, 24);
        for w in [18, 25, 15, 24] {
            g.resize(w, 3);
            assert_eq!(g.selection(0, w as usize), before);
        }
    }
    #[test]
    fn wrapped_search_keeps_only_the_unmatched_chunk_suffix() {
        let pattern = "e\u{301}中文abc";
        let line = pattern.repeat(1800);
        let mut grid = Grid::new(8, 4);
        grid.feed(line.as_bytes());
        for query in [
            "文ab",
            "中文",
            "ce",
            "\u{301}",
            "abce\u{301}中",
            &pattern.repeat(500),
        ] {
            let mut cells = Vec::new();
            for y in 0..grid.history.len() + grid.rows.len() {
                grid.visit_absolute(y, |x, bytes, width, _| {
                    cells.extend(std::iter::repeat_n(
                        ((y * 9 + x) as u64, (y * 9 + x + width as usize) as u64),
                        bytes.len(),
                    ));
                });
            }
            let expected: Vec<_> = line
                .match_indices(query)
                .map(|(i, m)| (cells[i].0, cells[i + m.len() - 1].1))
                .collect();
            assert_eq!(
                grid.matches(query).iter_from(0).collect::<Vec<_>>(),
                expected
            );
        }
    }
    #[test]
    fn archived_styles_reuse_only_exact_runs() {
        let make = |pattern: &[u32], prev: Option<&StyleRuns>| {
            let cells: Vec<_> = pattern
                .iter()
                .map(|&fg| {
                    Cell::blank(Style {
                        fg,
                        ..Style::default()
                    })
                })
                .collect();
            let mut bytes = Vec::new();
            let row = ArchivedRow::new(&cells, false, None, prev, &mut bytes);
            let mut h = History::default();
            h.push(row, &bytes);
            h
        };
        let base = make(&[1, 2, 3], None);
        for pattern in [
            &[1, 2, 3][..],
            &[1, 2],
            &[1, 4, 3],
            &[1, 2, 3, 4],
            &[DEFAULT],
        ] {
            let rows = make(pattern, base.last_styles(false));
            let row = rows.row(0);
            let mut got = Vec::new();
            row.decode(|c| got.push(c.style.fg));
            assert_eq!(got, pattern);
            if pattern == [1, 2, 3] {
                assert!(std::sync::Arc::ptr_eq(
                    row.styles.as_ref().unwrap(),
                    base.last_styles(false).unwrap()
                ));
            }
        }
    }
    #[test]
    fn history_keeps_view_anchored_until_scrolling_back_to_prompt() {
        let mut g = Grid::new(5, 2);
        g.feed("甲abcZ\r\nnext\r\nlast".as_bytes());
        assert!(g.scroll(i32::MAX));
        assert_eq!(g.selection(0, 8), "甲abcZ");
        g.feed(b"\r\nmore");
        assert_eq!(g.selection(0, 8), "甲abcZ");
        assert!(g.scroll(i32::MIN));
        assert_eq!(g.selection(0, 10), "last\nmore");
        for _ in 0..HISTORY_LINES + 5 {
            g.feed(b"x\r\n");
        }
        assert_eq!(g.history.len(), HISTORY_LINES);
        g.scroll(i32::MAX);
        g.feed(b"\x1b[3J");
        assert_eq!((g.history.len(), g.offset, g.history_cells), (0, 0, 0));
    }
    #[test]
    fn select_all_includes_history_and_skips_unused_rows() {
        let mut g = Grid::new(4, 4);
        assert_eq!(g.select_all(), (0, 0));
        g.feed("abcd中\r\n\r\n尾\r\n".as_bytes());
        g.scroll(i32::MAX);
        let (start, end) = g.select_all();
        assert_eq!(g.history_selection(start, end), "abcd中\n\n尾");
        g.feed(b"\x1b[3J");
        let (start, end) = g.select_all();
        assert_eq!(g.history_selection(start, end), "中\n\n尾");
    }
    #[test]
    fn drag_selection_spans_history_and_live_rows_in_both_directions() {
        let mut g = Grid::new(4, 2);
        g.feed("ab中e\u{301}\r\n\r\nend".as_bytes());
        let end = g.viewport_origin() + 5 + 3;
        g.scroll(i32::MAX);
        let start = g.viewport_origin() + 1;
        assert_eq!(g.history_selection(end, start), "b中e\u{301}\n\nend");
        g.scroll(i32::MIN);
        g.feed(b"\r\nmore");
        assert_eq!(g.history_selection(start, end), "b中e\u{301}\n\nend");
    }
    #[test]
    fn history_search_wraps_and_selects_display_cells() {
        let mut g = Grid::new(4, 3);
        g.feed("abc中e\u{301}\r\nother\r\nabc中e\u{301}\r\nend".as_bytes());
        let query = "bc中e\u{301}";
        let (start, end) = g.find_text(query, 0, false).unwrap();
        assert_eq!(g.selection(start as usize, end as usize), query);
        let newest = g.offset;
        let (start, end) = g.find_text(query, start, true).unwrap();
        assert!(g.offset > newest);
        assert_eq!(g.selection(start as usize, end as usize), query);
        assert!(g.find_text(query, start, true).is_some());
        assert_eq!(g.offset, newest);
        assert!(g.find_text("re", 0, false).is_none());
    }

    #[test]
    fn counted_search_marks_all_hits_and_preserves_focus_as_output_arrives() {
        extern "C" fn flags(ctx: *mut c_void, _: u32, _: *const u8, _: usize, _: u8, style: Style) {
            unsafe { (*ctx.cast::<Vec<u32>>()).push(style.flags) };
        }
        let mut g = Grid::new(8, 2);
        g.feed("中/中".as_bytes());
        assert_eq!(g.search_output("中", 0), (2, 2));
        let mut painted = Vec::<u32>::new();
        abi::xst_row(
            &mut g,
            0,
            true,
            (&mut painted as *mut Vec<u32>).cast(),
            flags,
        );
        assert_eq!(&painted[..3], &[8, 0, 16]);
        assert_eq!(g.search_output("中", -1), (1, 2));
        g.feed("\r\n中\r\nend".as_bytes());
        let viewport = g.offset;
        assert_eq!(g.search_output("中", 0), (1, 3));
        assert_eq!(g.offset, viewport);
        assert_eq!(g.search_output("中", -1), (3, 3));
        assert_eq!(g.search_output("中", 1), (1, 3));
        assert!(g.offset > 0);
        assert_eq!(g.search_output("未找到", 0), (0, 0));
        assert_eq!(g.search_output("", 0), (0, 0));
        assert!(g.search.hits.is_empty());
    }
    #[test]
    fn alternate_screen_preserves_main_history_cursor_and_pending_wrap() {
        let mut g = Grid::new(4, 2);
        g.feed(b"old\r\nmain\r\nlast");
        let saved = g.selection(0, 9);
        let history = g.history.len();
        for byte in b"\x1b[?1049hALT\x1b[?1049h" {
            g.feed(&[*byte]);
        }
        assert_eq!(g.selection(0, 4), "ALT");
        g.feed(b"\r\nline\r\nnext\x1b[3J");
        assert!(g.history.is_empty());
        g.feed(b"\x1b[?1049l");
        assert_eq!(g.selection(0, 9), saved);
        assert_eq!(g.history.len(), history);
        assert!(g.pending_wrap);
        g.feed(b"\x1b[?47hX\x1b[?47l\x1b[?47h");
        assert_eq!(g.selection(0, 1), "X");
        g.resize(3, 1);
        g.feed(b"\x1b[?47l!");
        assert_eq!(g.rows.len(), 1);
        assert_eq!(g.cols, 3);
    }

    #[test]
    fn scroll_region_keeps_status_lines_and_history_intact() {
        let mut g = Grid::new(6, 4);
        g.feed(b"header\r\na\r\nb\r\nfooter\x1b[2;3r\x1b[3;1H\n");
        assert_eq!(g.selection(0, 27), "header\nb\n\nfooter");
        g.feed(b"\x1b[2;1H\x1bM");
        assert_eq!(g.selection(0, 27), "header\n\nb\nfooter");
        g.feed(b"\x1b[M\x1b[L");
        assert_eq!(g.selection(0, 27), "header\n\nb\nfooter");
        assert!(g.history.is_empty());
    }
    #[test]
    fn double_click_selects_wrapped_tokens_in_history() {
        let mut g = Grid::new(8, 4);
        g.feed("a '/中文/x.rs'\r\nlast e\u{301}\r\n2\r\n3".as_bytes());
        g.scroll(i32::MAX);
        for (y, x) in [(0, 5), (1, 1)] {
            let (a, b) = g.word_range(y, x).unwrap();
            assert_eq!(g.selection(a, b), "/中文/x.rs");
        }
        assert!(g.word_range(0, 1).is_none());
        let (a, b) = g.word_range(2, 5).unwrap();
        assert_eq!(g.selection(a, b), "e\u{301}");
    }
    #[test]
    fn ascii_spans_match_scalar_edits_across_chunk_boundaries() {
        let input = concat!(
            "中ab界cd",
            "\x1b[2G",
            "ABCDE",
            "\x1b[6G",
            "X",
            "\x1b[1;31;44m",
            "long_word_with_wrap",
            "e\u{301}",
            "\x1b[0m",
            "\x1b[?7l",
            "abcdefghijklmnopqrstuvwxyz",
            "\r",
            "xy",
            "\x1b[?7h",
            "\r\n中",
            "\x1b[2G",
            "12345678",
            "\r\nend"
        );
        for chunk in [1, 2, 7, 31, input.len()] {
            let mut batched = Grid::new(8, 3);
            let mut scalar = Grid::new(8, 3);
            for bytes in input.as_bytes().chunks(chunk) {
                batched.feed(bytes);
                for &b in bytes {
                    if (32..=126).contains(&b)
                        && matches!(scalar.state, State::Ground)
                        && scalar.utf8.is_empty()
                    {
                        scalar.put(char::from(b));
                    } else {
                        scalar.feed(slice::from_ref(&b));
                    }
                }
                assert_eq!(
                    (batched.x, batched.y, batched.pending_wrap),
                    (scalar.x, scalar.y, scalar.pending_wrap)
                );
                assert_eq!(batched.wrapped, scalar.wrapped);
                for (a, b) in batched
                    .rows
                    .iter()
                    .flatten()
                    .zip(scalar.rows.iter().flatten())
                {
                    assert!(
                        a.text.bytes() == b.text.bytes()
                            && a.style == b.style
                            && a.width == b.width
                    );
                }
            }
            batched.scroll(i32::MAX);
            scalar.scroll(i32::MAX);
            assert_eq!(
                batched.selection(0, usize::MAX),
                scalar.selection(0, usize::MAX)
            );
        }
    }
    #[test]
    fn paint_extent_includes_wide_cells_and_styled_erases() {
        let mut g = Grid::new(100, 30);
        for input in [
            "prompt",
            "\x1b7\x1b[28;74H中\x1b8",
            "\x1b[44m\x1b[29;90H\x1b[K",
            "\x1b[30;1H\n",
            "\x1b[1;1H\x1b[2P",
            "\x1b[0m\x1b[2J",
        ] {
            g.feed(input.as_bytes());
            let (mut cols, mut rows) = (0, 0);
            abi::xst_paint_extent(&g, &mut cols, &mut rows);
            for y in 0..g.rows.len() {
                g.visit_row(y, |x, text, width, style| {
                    if !text.is_empty() || style.bg != DEFAULT || style.flags & 6 != 0 {
                        assert!(x + usize::from(width) <= cols as usize && y < rows as usize);
                    }
                });
            }
        }
        let (mut cols, mut rows) = (100, 30);
        abi::xst_paint_extent(&g, &mut cols, &mut rows);
        assert_eq!((cols, rows), (0, 0));
    }
    #[test]
    fn reused_rows_match_full_redraw_after_output_edits_and_scrolls() {
        let mut g = Grid::new(10, 6);
        let mut raster = vec![Vec::new(); 6];
        let mut reused = false;
        for (input, scroll) in [
            ("0\r\n1\r\n2\r\n3\r\n4\r\n5", 0),
            ("\r\n6", 0),
            ("\x1b[2;2H中\x1b[6;1H\r\n7", 0),
            ("", 1),
            ("\r\n8", 0),
            ("", -2),
            ("", 1),
            ("\x1b[3J", 0),
            ("\x1b[1;1H\x1b[45m\x1b[2J\x1b[6;1H\r\n", 0),
        ] {
            unsafe { abi::xst_feed(&mut g, input.as_ptr(), input.len()) };
            g.scroll(scroll);
            let copy = g.begin_frame(6, true);
            let old = raster.clone();
            for i in 0..copy.count {
                raster[(copy.destination + i) as usize] = old[(copy.source + i) as usize].clone();
                reused = true;
            }
            for (y, pixels) in raster.iter_mut().enumerate() {
                let mut expected = Vec::new();
                g.visit_row(y, |x, b, w, style| {
                    if !b.is_empty() || style.bg != DEFAULT || style.flags & 6 != 0 {
                        expected.push((x, b.to_vec(), w, style.fg, style.bg, style.flags));
                    }
                });
                if g.dirty[y] {
                    *pixels = expected.clone();
                    g.dirty[y] = false;
                }
                assert_eq!(*pixels, expected);
            }
        }
        assert!(reused);
    }
    #[test]
    fn device_attributes() {
        let mut g = Grid::new(80, 24);
        g.feed(b"\x1b[0c");
        assert_eq!(g.reply, b"\x1b[?1;0c");
    }
    #[test]
    fn split_stream() {
        let s = "ab\x1b[31m中文\x1b[0m!";
        for k in 0..=s.len() {
            let mut g = Grid::new(8, 2);
            g.feed(&s.as_bytes()[..k]);
            g.feed(&s.as_bytes()[k..]);
            assert_eq!(line(&g, 0), "ab中文!");
            assert_eq!(g.rows[0][2].style.fg, 1);
            assert_eq!(g.x, 7)
        }
    }
    #[test]
    fn wide_overwrite_resize() {
        let mut g = Grid::new(4, 2);
        g.feed("abc中".as_bytes());
        assert_eq!(line(&g, 1), "中");
        g.feed(b"\x1b[2Gx");
        assert_eq!(line(&g, 1), "x");
        g.resize(1, 1);
        assert_eq!(g.rows.len(), 1);
        assert_eq!(g.x, 0)
    }
    #[test]
    fn scroll_erase_reply() {
        let mut g = Grid::new(8, 2);
        g.feed(b"a\r\nb\r\nc\x1b[6n");
        assert_eq!(line(&g, 0), "b");
        assert_eq!(g.reply, b"\x1b[2;2R");
        g.feed(b"\x1b[2J");
        assert_eq!(line(&g, 1), "")
    }
    #[test]
    fn colors_and_strings() {
        let mut g = Grid::new(20, 2);
        g.feed(b"\x1b]0;title\x07\x1b[38;2;12;34;56mA\x1b[48;5;123mB");
        assert_eq!(line(&g, 0), "AB");
        assert_eq!(g.rows[0][0].style.fg, RGB | 0x0c2238);
        assert_eq!(g.rows[0][1].style.bg, 123)
    }
}
