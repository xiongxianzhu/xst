"""Validate the release page and derive plain text for the desktop updater."""
import re
import sys
from pathlib import Path

SECTIONS = ["新增功能", "使用体验", "问题修复", "升级提示"]


def release_notes(tag, source=None):
    if not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
        raise ValueError("无效的发布标签")
    if source is None:
        source = (Path(__file__).resolve().parents[1] / "releases" / f"{tag}.md").read_text(encoding="utf-8")
    body = source.strip()
    lines = [line for line in body.splitlines() if line.strip()]
    if len(lines) < 4 or lines[0].startswith(("#", "-", "[")):
        raise ValueError("请用一句话概括本版更新")
    link = re.fullmatch(r"\[完整变更\]\(https://github\.com/xiongxianzhu/xst/compare/v\d+\.\d+\.\d+\.\.\.(v[\d.]+)\)", lines[-1])
    if not link or link[1] != tag:
        raise ValueError("末行须链接到本版完整变更")
    previous = -1
    empty = True
    for line in lines[1:-1]:
        if line.startswith("## "):
            index = SECTIONS.index(line[3:])
            if index <= previous or (previous >= 0 and empty):
                raise ValueError("更新分类重复、顺序错误或内容为空")
            previous, empty = index, True
        elif previous >= 0 and line.startswith("- ") and line[2:].strip():
            empty = False
        else:
            raise ValueError("每条更新请使用独立的 Markdown 列表项")
    if empty:
        raise ValueError("更新分类不能为空")
    plain = body.rsplit("\n", 1)[0].strip().replace("## ", "").replace("`", "")
    if len(plain) > 1200:
        raise ValueError("应用内更新说明最多 1200 字")
    return body, plain


if __name__ == "__main__":
    body, plain = release_notes(sys.argv[1])
    Path("notes.md").write_text(body, encoding="utf-8")
    Path("notes.txt").write_text(plain, encoding="utf-8")
