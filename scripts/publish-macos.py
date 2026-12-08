#!/usr/bin/env python3
"""从指定稳定版标签的 GitHub Actions 产物发布 macOS ARM64 安装包。"""
import argparse
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import zipfile

REPO = "xiongxianzhu/xst"
API = f"https://api.github.com/repos/{REPO}"


class Redirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        request = super().redirect_request(*args)
        if request:
            request.remove_header("Authorization")
        return request


def credential():
    for key in ("GH_TOKEN", "GITHUB_TOKEN"):
        if os.environ.get(key):
            return os.environ[key]
    result = subprocess.run(
        ["git", "credential", "fill"], input="protocol=https\nhost=github.com\n\n",
        text=True, capture_output=True, env=dict(os.environ, GIT_TERMINAL_PROMPT="0"),
    )
    return next((line[9:] for line in result.stdout.splitlines() if line.startswith("password=")), None)


class GitHub:
    def __init__(self):
        self.token = credential()
        if not self.token:
            raise ValueError("请设置 GH_TOKEN，或配置 GitHub HTTPS 凭据。")
        self.opener = urllib.request.build_opener(Redirect)

    def request(self, url, data=None, method=None, content_type="application/json", binary=False):
        if not url.startswith(("https://api.github.com/", "https://uploads.github.com/")):
            raise ValueError("无效的 GitHub API 地址")
        headers = {"Authorization": f"Bearer {self.token}", "Content-Type": content_type,
                   "Accept": "application/octet-stream" if binary else "application/vnd.github+json"}
        request = urllib.request.Request(url, data=data, method=method, headers=headers)
        with self.opener.open(request, timeout=60) as response:
            return response.read() if binary else json.load(response)

    def pages(self, path, key=None):
        separator = "&" if "?" in path else "?"
        for page in range(1, sys.maxsize):
            data = self.request(f"{API}/{path}{separator}per_page=100&page={page}")
            items = data[key] if key else data
            yield from items
            if len(items) < 100:
                return


def release_files(gh, tag, name):
    sha = gh.request(f"{API}/commits/{tag}")["sha"]
    runs = gh.pages(f"actions/workflows/release.yml/runs?event=push&head_sha={sha}", "workflow_runs")
    run = next((r for r in runs if r["head_branch"] == tag and r["head_sha"] == sha), None)
    if not run or run["status"] != "completed":
        raise ValueError("请先推送标签，并等待该标签的 Release 工作流结束。")
    path = f"actions/runs/{run['id']}"
    jobs = {j["name"]: j["conclusion"] for j in gh.pages(path + "/jobs", "jobs")}
    for job in ("verify / macOS arm64 DMG", "verify / Rust core (macos-15)"):
        if jobs.get(job) != "success":
            raise ValueError(f"macOS 检查未通过：{job}")
    artifacts = gh.pages(path + "/artifacts", "artifacts")
    artifact = next((a for a in artifacts if a["name"] == "macos-arm64" and not a["expired"]), None)
    if not artifact:
        raise ValueError("macos-arm64 产物不存在或已过期，请重新运行标签工作流。")
    with zipfile.ZipFile(io.BytesIO(gh.request(artifact["archive_download_url"], binary=True))) as archive:
        files = {n: archive.read(n) for n in (name, name + ".sha256")}
    print(run["html_url"])
    return files


def verify(files, tag, name):
    digest = hashlib.sha256(files[name]).hexdigest()
    if files[name + ".sha256"].decode().split() != [digest, name]:
        raise ValueError("DMG 与 SHA-256 校验文件不一致")
    if "latest.json" in files:
        manifest = json.loads(files["latest.json"])
        if manifest["version"] != tag[1:] or manifest["macos_arm64"] != {"file": name, "sha256": digest}:
            raise ValueError("更新清单与 DMG 不一致")
    return digest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag", help="已推送的稳定版标签，如 v0.1.30")
    parser.add_argument("--dry-run", action="store_true", help="仅检查产物和清单，不修改 GitHub")
    parser.add_argument("--notes-file", type=argparse.FileType("r", encoding="utf-8"), help="新 Release 的 Markdown 说明")
    args = parser.parse_args()
    tag = args.tag
    if not re.fullmatch(r"v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", tag):
        parser.error("标签格式应为 v主.次.修订")
    name = f"xst-{tag[1:]}-arm64.dmg"
    expected = {name, name + ".sha256", "latest.json"}
    gh = GitHub()
    release = next((r for r in gh.pages("releases") if r["tag_name"] == tag), None)
    if release and not release["draft"]:
        assets = {a["name"]: a for a in release["assets"]}
        if set(assets) != expected:
            raise ValueError("已公开版本的附件与预期不符，已停止。")
        files = {n: gh.request(a["url"], binary=True) for n, a in assets.items()}
        print("已公开，校验通过：", verify(files, tag, name), release["html_url"])
        return

    files = release_files(gh, tag, name)
    digest = verify(files, tag, name)
    if release:
        notes = release["body"] or ""
    elif args.notes_file:
        notes = args.notes_file.read()
    else:
        notes = gh.request(API + "/releases/generate-notes",
                           json.dumps({"tag_name": tag}).encode())["body"]
    files["latest.json"] = json.dumps({"version": tag[1:], "notes": notes,
        "macos_arm64": {"file": name, "sha256": digest}}, ensure_ascii=False, indent=2).encode()
    verify(files, tag, name)
    print("附件：", ", ".join(files), "\nSHA-256：", digest)
    if args.dry_run:
        return
    if not release:
        release = gh.request(API + "/releases", json.dumps({
            "tag_name": tag, "name": "xst " + tag, "body": notes, "draft": True}).encode())
    assets = {a["name"]: a for a in release["assets"]}
    if set(assets) - expected:
        raise ValueError("草稿含其他附件，请先在 GitHub 核对。")
    for n, content in files.items():
        if n in assets:
            if gh.request(assets[n]["url"], binary=True) != content:
                raise ValueError(f"草稿中的 {n} 与此次产物不同，请核对。")
            continue
        gh.request(release["upload_url"].split("{")[0] + "?" + urllib.parse.urlencode({"name": n}),
                   content, content_type="application/json" if n == "latest.json" else "application/octet-stream")
    published = gh.request(release["url"], b'{"draft":false}', method="PATCH")
    attachments = {a["name"]: gh.request(a["url"], binary=True) for a in published["assets"]}
    if set(attachments) != expected or verify(attachments, tag, name) != digest:
        raise ValueError("发布后附件核验失败")
    print(published["html_url"])


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, zipfile.BadZipFile) as exc:
        sys.exit(f"发布检查失败：{exc}")
