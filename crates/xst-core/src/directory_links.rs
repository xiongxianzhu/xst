//! Directory and web links use terminal cell positions, not UTF-8 byte offsets.
use super::Grid;
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

#[derive(Default)]
pub(super) struct Links {
    spans: Vec<(usize, usize, CString, bool)>,
    hover: Option<usize>,
    cache: HashMap<PathBuf, bool>,
    refreshed: Option<Instant>,
    cwd: Option<PathBuf>,
}
impl Links {
    fn span(&self, pos: usize) -> Option<&(usize, usize, CString, bool)> {
        self.spans
            .get(self.spans.partition_point(|s| s.1 <= pos))
            .filter(|s| s.0 <= pos)
    }
    pub(super) fn underline(&self, pos: usize) -> Option<bool> {
        let span = self.span(pos)?;
        Some(span.3 || self.hover.is_some_and(|h| (span.0..span.1).contains(&h)))
    }
    pub(super) fn at(&self, pos: usize) -> Option<&CStr> {
        self.span(pos).map(|s| s.2.as_c_str())
    }
}

// Read the displayed text independently of shell quoting. Only HTTP(S) may
// leave the terminal, never an arbitrary escape sequence or custom URI scheme.
fn web_target(token: &str) -> Option<&str> {
    if token.len() > 8192 {
        return None;
    }
    let (scheme, rest) = token.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("http") && !scheme.eq_ignore_ascii_case("https") {
        return None;
    }
    let mut url = token.trim_end_matches(['.', ',', ';', '!', '?', ':']);
    for (left, right) in [('(', ')'), ('[', ']')] {
        if url.ends_with(right) {
            let extra = url
                .matches(right)
                .count()
                .saturating_sub(url.matches(left).count());
            url = &url[..url.len() - extra.min(url.len() - url.trim_end_matches(right).len())];
        }
    }
    let authority = url
        .get(token.len() - rest.len()..)?
        .split(['/', '?', '#'])
        .next()?;
    if authority.is_empty()
        || authority.starts_with(':')
        || authority.contains('@')
        || url.contains(['\\', '"'])
        || url.chars().any(char::is_control)
    {
        return None;
    }
    Some(url)
}

fn resolve(word: &str, cwd: &Path) -> Option<PathBuf> {
    if word.is_empty() || word.chars().any(char::is_control) || word.contains("://") {
        return None;
    }
    #[cfg(windows)]
    if word.starts_with(r"\\") || word.starts_with("//") {
        return None;
    }
    let p = if word == "~" || word.starts_with("~/") {
        std::env::home_dir()?.join(word.strip_prefix("~/").unwrap_or(""))
    } else {
        cwd.join(word)
    };
    p.is_absolute().then_some(p)
}

// For shells without OSC 133, recognize the path-bearing prefix on the
// logical line. ConPTY can repaint a prompt without its original OSC marks.
fn looks_like_prompt_prefix(text: &str) -> bool {
    let text = text.trim_start();
    let bytes = text.as_bytes();
    text.starts_with("PS ")
        || text.starts_with(['/', '~', '['])
        || (bytes.len() >= 3
            && bytes[0].is_ascii_alphabetic()
            && bytes[1] == b':'
            && matches!(bytes[2], b'/' | b'\\'))
        || text
            .split_whitespace()
            .next()
            .is_some_and(|word| word.contains('@'))
}

impl Grid {
    fn refresh_links(&mut self, cwd: Option<&Path>) {
        let expired = self
            .links
            .refreshed
            .is_none_or(|t| t.elapsed() >= Duration::from_secs(1));
        if !expired && self.links.cwd.as_deref() == cwd && !self.dirty.contains(&true) {
            return;
        }
        let mut links = std::mem::take(&mut self.links);
        if expired {
            links.cache.clear();
            links.refreshed = Some(Instant::now());
        }
        links.cwd = cwd.map(Path::to_owned);
        let mut spans = Vec::new();
        if !self.alternate {
            let mut word = String::new();
            let mut start = None;
            let mut end = 0;
            let mut quote = None;
            let mut escaped = false;
            let cursor = self.y + self.offset;
            let mut logical_start = 0;
            let mut input_start = None;
            let mut input_range = 0..0;
            let mut prompt_ends = Vec::with_capacity(self.rows.len());
            let mut leading = String::new();
            let mut found_marker = false;
            let mut web = Vec::new();
            let mut token = String::new();
            let mut boundary = true;
            let mut token_start = 0;
            let mut token_end = 0;
            let mut finish_url = |token: &mut String, start, end: usize| {
                if let Some(url) = web_target(token)
                    && let Ok(target) = CString::new(url)
                {
                    // Only single-column ASCII punctuation is trimmed.
                    web.push((start, end - (token.len() - url.len()), target, false));
                }
                token.clear();
            };
            for y in 0..self.rows.len() {
                let mut prefix = 0;
                let mut seen_text = false;
                let mut marked_input = false;
                let wrapped = self.visit_row(y, |x, b, w, style| {
                    let text = str::from_utf8(b).unwrap_or("");
                    let ch = text.chars().next().unwrap_or(' ');
                    if ch.is_whitespace() || "<>\"'`|，。；：！？、（）【】“”‘’".contains(ch)
                    {
                        if !token.is_empty() {
                            finish_url(&mut token, token_start, token_end);
                        }
                        boundary = true;
                    } else if !token.is_empty() || (boundary && matches!(ch, 'h' | 'H')) {
                        if token.is_empty() {
                            token_start = y * self.cols + x;
                        }
                        if token.len() <= 8192 {
                            token.push_str(text);
                        }
                        token_end = y * self.cols + x + usize::from(w);
                    } else {
                        boundary = "([=".contains(ch);
                    }
                    if cwd.is_none() {
                        return;
                    }
                    let marker = matches!(b, b">" | b"$" | b"#" | b"%")
                        || b == "❯".as_bytes()
                        || b == "›".as_bytes();
                    let path_prompt = !found_marker && marker && looks_like_prompt_prefix(&leading);
                    if !found_marker {
                        leading.push_str(str::from_utf8(b).unwrap_or(""));
                    }
                    if b.is_empty() || b == b" " {
                        return;
                    }
                    let end = x + usize::from(w);
                    // Unmarked Powerline prompts end with a segment separator;
                    // plain prompts commonly begin with a standalone prompt glyph.
                    if style.flags & 32 != 0
                        || matches!(b, [0xee, 0x82, 0xb0..=0xbf])
                        || path_prompt
                        || (!seen_text && matches!(b, b"$" | b"%" | b"#" | b">"))
                        || b == "❯".as_bytes() && !seen_text
                    {
                        prefix = end;
                        if marker {
                            found_marker = true;
                        }
                    }
                    marked_input |= style.flags & 128 != 0;
                    seen_text = true;
                });
                if !wrapped || y + 1 == self.rows.len() {
                    finish_url(&mut token, token_start, token_end);
                    boundary = true;
                }
                if cwd.is_none() {
                    continue;
                }
                if prefix > 0 {
                    prompt_ends[logical_start..].fill(self.cols);
                }
                prompt_ends.push(prefix);
                if prefix > 0 {
                    input_start = Some(y * self.cols + prefix);
                } else if marked_input && input_start.is_none() {
                    input_start = Some(logical_start * self.cols);
                }
                if !wrapped || y + 1 == self.rows.len() {
                    if (logical_start..=y).contains(&cursor)
                        && let Some(left) = input_start
                    {
                        input_range = left..(y + 1) * self.cols;
                    }
                    leading.clear();
                    found_marker = false;
                    logical_start = y + 1;
                    input_start = None;
                }
            }
            let mut finish = |word: &mut String, start: &mut Option<usize>, end| {
                if let Some(left) = start.take()
                    && let Some(base) = {
                        let y = left / self.cols;
                        if y < self.offset {
                            self.history
                                .row(self.history.len() - self.offset + y)
                                .cwd
                                .as_deref()
                        } else {
                            self.row_cwds[y - self.offset].as_deref()
                        }
                    }
                    && let Some(path) = resolve(word, base)
                    && *links
                        .cache
                        .entry(path.clone())
                        .or_insert_with(|| path.is_dir())
                    && let Some(text) = path.to_str()
                    && let Ok(target) = CString::new(text)
                {
                    spans.push((left, end, target, input_range.contains(&left)));
                }
                word.clear();
            };
            for (y, prefix) in prompt_ends.into_iter().enumerate() {
                let wrapped = self.visit_row(y, |x, data, width, style| {
                    if x < prefix || style.flags & 32 != 0 {
                        finish(&mut word, &mut start, end);
                        quote = None;
                        escaped = false;
                        return;
                    }
                    let pos = y * self.cols + x;
                    let text = str::from_utf8(data).unwrap_or("");
                    let ch = text.chars().next().unwrap_or(' ');
                    if escaped {
                        word.push_str(text);
                        escaped = false;
                    } else if Some(ch) == quote {
                        quote = None;
                    } else if quote.is_none() && (ch.is_whitespace() || "|;<>()".contains(ch)) {
                        finish(&mut word, &mut start, end);
                        return;
                    } else if quote.is_none() && (ch == '\'' || ch == '"') {
                        quote = Some(ch);
                    } else if !cfg!(windows) && ch == '\\' && quote != Some('\'') {
                        escaped = true;
                    } else {
                        word.push_str(text);
                    }
                    start.get_or_insert(pos);
                    end = pos + usize::from(width);
                });
                if !wrapped {
                    finish(&mut word, &mut start, end);
                    quote = None;
                    escaped = false;
                }
            }
            finish(&mut word, &mut start, end);
            if !web.is_empty() {
                spans.retain(|s| {
                    let i = web.partition_point(|url| url.1 <= s.0);
                    web.get(i).is_none_or(|url| url.0 >= s.1)
                });
                spans.extend(web);
                spans.sort_unstable_by_key(|s| s.0);
            }
        }
        if spans != links.spans {
            self.dirty.fill(true);
        }
        links.spans = spans;
        self.links = links;
    }
}
// Capture the directory when PTY output arrives, including offscreen tabs.
#[unsafe(no_mangle)]
extern "C" fn xst_output_directory(g: &mut Grid, cwd: *const c_char) {
    let path = if cwd.is_null() {
        None
    } else {
        unsafe { CStr::from_ptr(cwd) }.to_str().ok().map(Path::new)
    };
    if g.output_cwd.as_deref() != path {
        g.output_cwd = path.map(std::sync::Arc::from);
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_directory_links(g: &mut Grid, cwd: *const c_char) {
    let path = if cwd.is_null() {
        None
    } else {
        unsafe { CStr::from_ptr(cwd) }.to_str().ok().map(Path::new)
    };
    g.refresh_links(path);
}
#[unsafe(no_mangle)]
extern "C" fn xst_directory_at(g: &Grid, row: u32, col: u32) -> *const c_char {
    link_at(g, row, col, false)
}

#[unsafe(no_mangle)]
extern "C" fn xst_web_at(g: &Grid, row: u32, col: u32) -> *const c_char {
    link_at(g, row, col, true)
}

fn link_at(g: &Grid, row: u32, col: u32, web: bool) -> *const c_char {
    if row as usize >= g.rows.len() || col as usize >= g.cols {
        return std::ptr::null();
    }
    g.links
        .at(row as usize * g.cols + col as usize)
        .filter(|link| {
            let bytes = link.to_bytes();
            let is_web = bytes
                .get(..7)
                .is_some_and(|s| s.eq_ignore_ascii_case(b"http://"))
                || bytes
                    .get(..8)
                    .is_some_and(|s| s.eq_ignore_ascii_case(b"https://"));
            is_web == web
        })
        .map_or(std::ptr::null(), CStr::as_ptr)
}

#[unsafe(no_mangle)]
extern "C" fn xst_directory_hover(g: &mut Grid, row: i32, col: i32) -> bool {
    let point = (row >= 0 && col >= 0 && (row as usize) < g.rows.len() && (col as usize) < g.cols)
        .then(|| row as usize * g.cols + col as usize);
    let range = |p: Option<usize>| {
        p.and_then(|v| g.links.span(v))
            .filter(|s| !s.3)
            .map(|s| (s.0, s.1))
    };
    let old = range(g.links.hover);
    let new = range(point);
    g.links.hover = point;
    if old == new {
        return false;
    }
    for (a, b) in [old, new].into_iter().flatten() {
        let height = g.dirty.len();
        for row in g
            .dirty
            .iter_mut()
            .take(((b - 1) / g.cols + 1).min(height))
            .skip(a / g.cols)
        {
            *row = true;
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn web_links_in_local_and_remote_output() {
        for cwd in [None, Some(Path::new("/"))] {
            let mut grid = Grid::new(19, 8);
            grid.feed("文档 (\x1b[4mhttp://127.0.0.1:8000/docs?a=1&b=2#api\x1b[0m).\r\nHTTPS://example.org/a(b) 。".as_bytes());
            grid.refresh_links(cwd);
            assert_eq!(grid.links.spans.len(), 2);
            assert_eq!(
                grid.links.spans[0].2.to_bytes(),
                b"http://127.0.0.1:8000/docs?a=1&b=2#api"
            );
            assert_eq!(
                grid.links.spans[1].2.to_bytes(),
                b"HTTPS://example.org/a(b)"
            );
            assert!(xst_web_at(&grid, 0, 5).is_null());
            assert!(!xst_web_at(&grid, 1, 3).is_null());
            assert!(xst_directory_at(&grid, 1, 3).is_null());
            assert_eq!(grid.links.underline(6), Some(false));
            assert!(xst_directory_hover(&mut grid, 1, 3));
            assert_eq!(grid.links.underline(6), Some(true));
        }
        for bad in [
            "file:///tmp",
            "javascript:alert(1)",
            "https:///path",
            "http://",
            "https://a@b",
        ] {
            assert!(web_target(bad).is_none());
        }
    }
    #[test]
    fn old_listing_keeps_its_directory_after_cd_scroll_and_reflow() {
        let root = std::env::temp_dir().join(format!("xst-cd-links-{}", std::process::id()));
        let next = root.join("Downloads");
        for cwd in [&root, &next] {
            std::fs::create_dir_all(cwd.join("shared")).unwrap();
        }
        let mut g = Grid::new(20, 2);
        g.output_cwd = Some(root.as_path().into());
        g.feed(b"shared/\r\n");
        g.output_cwd = Some(next.as_path().into());
        g.feed(b"shared/\r\nnext");
        for width in [20, 5, 16] {
            g.resize(width, 4);
            g.scroll(i32::MAX);
            g.refresh_links(Some(&next));
            let targets: Vec<_> = g
                .links
                .spans
                .iter()
                .map(|s| Path::new(s.2.to_str().unwrap()))
                .collect();
            assert_eq!(targets, [root.join("shared"), next.join("shared")]);
        }
        std::fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn prompt_output_and_command_have_distinct_link_behavior() {
        let cwd = std::env::temp_dir();
        let mut g = Grid::new(40, 5);
        g.output_cwd = Some(std::sync::Arc::from(cwd.as_path()));
        g.feed(b"./ ./\r\n\x1b]133;A\x07~ > \x1b]133;B\x07cd ./");
        g.refresh_links(Some(&cwd));
        assert_eq!(g.links.at(40), None);
        assert_eq!(g.links.underline(0), Some(false));
        assert_eq!(g.links.underline(3), Some(false));
        assert_eq!(g.links.underline(47), Some(true));
        assert!(xst_directory_hover(&mut g, 0, 1));
        assert_eq!(g.links.underline(0), Some(true));
        assert_eq!(g.links.underline(3), Some(false));
        assert!(xst_directory_hover(&mut g, -1, -1));
        assert_eq!(g.links.underline(0), Some(false));
        assert_eq!(g.links.underline(47), Some(true));
        g.output_cwd = Some(std::sync::Arc::from(cwd.as_path()));
        g.feed(b"\r\n\x1b]133;C\x07");
        g.refresh_links(Some(&cwd));
        assert_eq!(g.links.underline(47), Some(false));
    }
    #[test]
    fn unmarked_wrapped_prompt_paths_are_neither_links_nor_hover_targets() {
        let cwd = std::env::temp_dir();
        for prompt in ["PS ./ >", "[user@host ./]$", "user@host ./ %", "~/ ./ ❯"] {
            let mut grid = Grid::new(7, 12);
            grid.output_cwd = Some(cwd.as_path().into());
            grid.feed(format!("./\r\n{prompt} cd ./").as_bytes());
            grid.refresh_links(Some(&cwd));
            assert_eq!(grid.links.spans.len(), 2, "{prompt}");
            assert_eq!(grid.links.underline(0), Some(false));
            assert_eq!(grid.links.underline(7 + prompt.find("./").unwrap()), None);
            assert!(grid.links.spans[1].3);
        }
    }

    #[test]
    fn only_existing_directories_link_across_wrapped_cells() {
        let cwd = std::env::temp_dir().join(format!("xst-dir-links-{}", std::process::id()));
        std::fs::create_dir_all(cwd.join("中文 folder")).unwrap();
        std::fs::write(cwd.join("file"), []).unwrap();
        let mut g = Grid::new(8, 8);
        g.output_cwd = Some(std::sync::Arc::from(cwd.as_path()));
        g.feed("cd '中文 folder' file missing".as_bytes());
        g.refresh_links(Some(&cwd));
        assert_eq!(g.links.spans.len(), 1);
        let path = cwd.join("中文 folder");
        for cell in [4, 5, 8, 12] {
            assert_eq!(
                g.links.at(cell).unwrap().to_str().unwrap(),
                path.to_str().unwrap()
            );
        }
        g.refresh_links(None);
        assert!(g.links.spans.is_empty());
        std::fs::remove_dir_all(cwd).unwrap();
    }
}
