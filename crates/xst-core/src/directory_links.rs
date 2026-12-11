//! Local directory links use terminal cell positions, not UTF-8 byte offsets.
use super::Grid;
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

#[derive(Default)]
pub(super) struct Links {
    spans: Vec<(usize, usize, CString)>,
    cache: HashMap<PathBuf, bool>,
    refreshed: Option<Instant>,
    cwd: Option<PathBuf>,
}
impl Links {
    pub(super) fn at(&self, pos: usize) -> Option<&CStr> {
        let i = self.spans.partition_point(|s| s.1 <= pos);
        self.spans
            .get(i)
            .filter(|s| s.0 <= pos)
            .map(|s| s.2.as_c_str())
    }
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
        if let Some(cwd) = cwd.filter(|_| !self.alternate) {
            let mut word = String::new();
            let mut start = None;
            let mut end = 0;
            let mut quote = None;
            let mut escaped = false;
            let mut finish = |word: &mut String, start: &mut Option<usize>, end| {
                if let Some(left) = start.take()
                    && let Some(path) = resolve(word, cwd)
                    && *links
                        .cache
                        .entry(path.clone())
                        .or_insert_with(|| path.is_dir())
                    && let Some(text) = path.to_str()
                    && let Ok(target) = CString::new(text)
                {
                    spans.push((left, end, target));
                }
                word.clear();
            };
            for y in 0..self.rows.len() {
                let wrapped = self.visit_row(y, |x, data, width, _| {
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
        }
        if spans != links.spans {
            self.dirty.fill(true);
        }
        links.spans = spans;
        self.links = links;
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
    if row as usize >= g.rows.len() || col as usize >= g.cols {
        return std::ptr::null();
    }
    g.links
        .at(row as usize * g.cols + col as usize)
        .map_or(std::ptr::null(), CStr::as_ptr)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_existing_directories_link_across_wrapped_cells() {
        let cwd = std::env::temp_dir().join(format!("xst-dir-links-{}", std::process::id()));
        std::fs::create_dir_all(cwd.join("中文 folder")).unwrap();
        std::fs::write(cwd.join("file"), []).unwrap();
        let mut g = Grid::new(8, 8);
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
