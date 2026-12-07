//! Single-owner terminal grid. C callers serialize access on the UI thread.
use std::{collections::VecDeque, ffi::c_void, mem, slice};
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
    Csi(Vec<u8>),
    IgnoreCsi,
    String(bool),
}
const HISTORY_LINES: usize = 2000;
const HISTORY_CELLS: usize = 128 * 1024;
// History is immutable. Store glyph bytes once and share the style of consecutive cells.
struct ArchivedRow {
    glyphs: Box<[u8]>,
    styles: Box<[(usize, Style)]>,
    columns: usize,
    wrapped: bool,
}
impl ArchivedRow {
    fn new(cells: &[Cell], wrapped: bool) -> Self {
        let mut glyphs = Vec::new();
        let mut styles = Vec::new();
        let mut style = Style::default();
        for (column, cell) in cells.iter().enumerate().filter(|(_, c)| c.width != 0) {
            if cell.style != style {
                styles.push((column, cell.style));
                style = cell.style;
            }
            let bytes = cell.text.bytes();
            glyphs.extend([cell.width, bytes.len() as u8]);
            glyphs.extend_from_slice(bytes);
        }
        Self {
            glyphs: glyphs.into(),
            styles: styles.into(),
            columns: cells.len(),
            wrapped,
        }
    }
    fn visit(&self, cols: usize, mut visit: impl FnMut(usize, &[u8], u8, Style)) {
        let mut data = self.glyphs.as_ref();
        let mut styles = self.styles.iter().peekable();
        let mut style = Style::default();
        let mut x = 0;
        while !data.is_empty() {
            let width = data[0];
            let end = 2 + usize::from(data[1]);
            if x + usize::from(width) > cols {
                break;
            }
            if styles.peek().is_some_and(|run| run.0 == x) {
                style = styles.next().unwrap().1;
            }
            visit(x, &data[2..end], width, style);
            x += usize::from(width);
            data = &data[end..];
        }
    }
}
pub struct Grid {
    history: VecDeque<ArchivedRow>,
    history_cells: usize,
    output_scrolled: bool,
    offset: usize,
    rows: Vec<Vec<Cell>>,
    cols: usize,
    x: usize,
    y: usize,
    pending_wrap: bool,
    style: Style,
    state: State,
    utf8: Vec<u8>,
    dirty: Vec<bool>,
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
            history: VecDeque::new(),
            history_cells: 0,
            output_scrolled: false,
            offset: 0,
            rows: vec![vec![Cell::blank(Style::default()); cols]; h],
            cols,
            x: 0,
            y: 0,
            pending_wrap: false,
            style: Style::default(),
            state: State::Ground,
            utf8: Vec::new(),
            dirty: vec![true; h],
            wrapped: vec![false; h],
            reply: Vec::new(),
            saved: (0, 0),
            visible: true,
            app_keys: false,
            wrap: true,
            bracketed: false,
        }
    }
    fn archive(&mut self, row: &mut Vec<Cell>, wrapped: bool) {
        while row.last().is_some_and(|c| {
            c.width == 1 && c.text.bytes().is_empty() && c.style.bg == DEFAULT && c.style.flags == 0
        }) {
            row.pop();
        }
        self.history_cells += row.len();
        self.history.push_back(ArchivedRow::new(row, wrapped));
        while self.history.len() > HISTORY_LINES || self.history_cells > HISTORY_CELLS {
            self.history_cells -= self.history.pop_front().unwrap().columns;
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
    fn visit_row(&self, y: usize, mut visit: impl FnMut(usize, &[u8], u8, Style)) -> bool {
        if y < self.offset {
            let row = &self.history[self.history.len() - self.offset + y];
            row.visit(self.cols, visit);
            return row.wrapped;
        }
        let i = y - self.offset;
        for (x, cell) in self.rows[i]
            .iter()
            .enumerate()
            .filter(|(_, c)| c.width != 0)
        {
            visit(x, cell.text.bytes(), cell.width, cell.style);
        }
        self.wrapped[i]
    }
    fn resize(&mut self, cols: u32, rows: u32) {
        let (w, h) = (dimension(cols), dimension(rows));
        if w == self.cols && h == self.rows.len() {
            return;
        }
        let skip = (self.y + 1).saturating_sub(h);
        for i in 0..skip {
            let mut row = mem::take(&mut self.rows[i]);
            self.archive(&mut row, self.wrapped[i]);
        }
        self.rows.drain(..skip);
        self.wrapped.drain(..skip);
        self.wrapped.resize(h, false);
        if w != self.cols {
            self.wrapped.fill(false);
        }
        self.y -= skip;
        for r in &mut self.rows {
            r.resize(w, Cell::blank(Style::default()));
            Self::repair(r);
        }
        self.rows
            .resize_with(h, || vec![Cell::blank(Style::default()); w]);
        self.cols = w;
        self.x = self.x.min(w - 1);
        self.pending_wrap = false;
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
    fn clear(&mut self, y: usize, mut start: usize, mut end: usize) {
        if start >= end {
            return;
        }
        let r = &mut self.rows[y];
        if r[start].width == 0 {
            start = start.saturating_sub(1)
        }
        if r[end - 1].width == 2 {
            end = (end + 1).min(self.cols)
        }
        if end == self.cols {
            self.wrapped[y] = false;
        }
        r[start..end].fill(Cell::blank(self.style));
        self.dirty[y] = true;
    }
    fn lf(&mut self, soft: bool) {
        self.wrapped[self.y] = soft;
        self.pending_wrap = false;
        if self.y + 1 < self.rows.len() {
            self.y += 1
        } else {
            self.output_scrolled = true;
            let mut row = mem::take(&mut self.rows[0]);
            self.archive(&mut row, self.wrapped[0]);
            row.clear();
            row.resize(self.cols, Cell::blank(self.style));
            self.rows[0] = row;
            self.rows.rotate_left(1);
            self.wrapped.rotate_left(1);
            self.wrapped[self.y] = false;
            self.dirty.fill(true);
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
            if self.rows[self.y][i].width == 0 {
                i = i.saturating_sub(1)
            }
            let cell = &mut self.rows[self.y][i];
            if cell.text.bytes().len() < 128 {
                cell.text.append(c);
                self.dirty[self.y] = true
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
        self.clear(self.y, self.x, self.x + w);
        self.rows[self.y][self.x] = Cell {
            text: Glyph::scalar(c),
            width: w as u8,
            style: self.style,
        };
        if w == 2 {
            self.rows[self.y][self.x + 1].width = 0
        }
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
                self.history[self.history.len() - self.offset + y].wrapped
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
        let mut result = String::new();
        for y in start / stride..=end / stride {
            let mut occupied = result.len();
            let wrapped = self.visit_row(y, |x, bytes, width, _| {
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
                    self.history = VecDeque::new();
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
            b'P' | b'@' => {
                let end = self.cols;
                let r = &mut self.rows[self.y];
                let k = n.min(end - self.x);
                if cmd == b'P' {
                    r[self.x..].rotate_left(k);
                    r[end - k..].fill(Cell::blank(self.style))
                } else {
                    r[self.x..].rotate_right(k);
                    r[self.x..self.x + k].fill(Cell::blank(self.style))
                }
                Self::repair(r);
                self.dirty[self.y] = true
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
    fn feed(&mut self, data: &[u8]) {
        for &c in data {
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
                    b'[' => self.state = State::Csi(Vec::new()),
                    b']' | b'P' | b'_' | b'^' => self.state = State::String(false),
                    b'(' | b')' => self.state = State::Charset,
                    b'7' => self.saved = (self.x, self.y),
                    b'8' => {
                        self.x = self.saved.0.min(self.cols - 1);
                        self.y = self.saved.1.min(self.rows.len() - 1)
                    }
                    b'D' => self.lf(false),
                    _ => {}
                },
                State::Csi(mut v) => {
                    if (0x40..=0x7e).contains(&c) {
                        self.csi(&v, c)
                    } else if v.len() < 128 {
                        v.push(c);
                        self.state = State::Csi(v)
                    } else {
                        self.state = State::IgnoreCsi
                    }
                }
                State::IgnoreCsi => {
                    if !(0x40..=0x7e).contains(&c) {
                        self.state = State::IgnoreCsi
                    }
                }
                State::String(esc) => {
                    if !(c == 7 || esc && c == b'\\') {
                        self.state = State::String(c == 27)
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
        g.visit_row(y, |x, bytes, width, style| {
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
        for cell in &g.rows[g.y] {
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
        (g.visible && g.offset == 0) as u32 | (g.app_keys as u32) << 1 | (g.bracketed as u32) << 2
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
    if let Some(c) = g.rows.get(y as usize).and_then(|r| r.get(x as usize)) {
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
