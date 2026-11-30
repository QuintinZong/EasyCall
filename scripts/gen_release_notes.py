#!/usr/bin/env python3
"""根据 git 提交历史生成 GitHub Release 说明（Markdown，输出到 stdout）。

提交信息遵循 Conventional Commits 时会被自动归类：
    feat: 新增xxx / fix(teacher): 修复xxx / perf!: 不兼容的性能改动
不遵循约定式提交的信息会归入「其他改动」，不会丢失。
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys

SECTIONS: list[tuple[tuple[str, ...], str]] = [
    (("feat", "feature"), "✨ 新功能"),
    (("fix", "bugfix"), "🐛 问题修复"),
    (("perf",), "⚡ 性能优化"),
    (("refactor",), "♻️ 重构"),
    (("docs",), "📝 文档"),
    (("ci", "build"), "🔧 构建 / CI"),
    (("style",), "🎨 代码风格"),
    (("test",), "✅ 测试"),
    (("chore",), "🧹 杂项"),
]
OTHERS = "🧹 其他改动"
ORDER = [title for _, title in SECTIONS] + [OTHERS]
TYPE_TO_TITLE = {t: title for types, title in SECTIONS for t in types}

COMMIT_RE = re.compile(
    r"^(?P<type>[A-Za-z]+)(?:\((?P<scope>[^)]*)\))?(?P<breaking>!)?:\s*(?P<desc>.+)$"
)


def git(*args: str) -> str:
    proc = subprocess.run(
        ["git", *args], capture_output=True, encoding="utf-8", errors="replace"
    )
    if proc.returncode != 0:
        raise RuntimeError(proc.stderr.strip() or f"git {' '.join(args)} 执行失败")
    return proc.stdout


def collect(prev_tag: str, limit: int) -> str:
    """取上一版本之后的提交；没有上一版本时取最近 limit 条。"""
    if prev_tag:
        try:
            return git("log", f"{prev_tag}..HEAD", "--no-merges", "--pretty=format:%h\t%s")
        except RuntimeError:
            pass
    try:
        return git("log", f"HEAD~{limit}..HEAD", "--no-merges", "--pretty=format:%h\t%s")
    except RuntimeError:
        return git("log", "--no-merges", "-n", str(limit), "--pretty=format:%h\t%s")


def commit_url(repo: str, sha: str) -> str:
    return f"https://github.com/{repo}/commit/{sha}" if repo else sha


def main() -> int:
    # Windows 控制台默认 GBK，直接输出 emoji 会报错
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True, help="本次版本号，如 1.5.1")
    parser.add_argument("--prev-tag", default="", help="上一版本 tag，如 v1.5.0（可为空）")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    parser.add_argument("--limit", type=int, default=200)
    args = parser.parse_args()

    prev_tag = args.prev_tag.strip()
    groups: dict[str, list[str]] = {title: [] for title in ORDER}
    breaking: list[str] = []

    for line in collect(prev_tag, args.limit).splitlines():
        if "\t" not in line:
            continue
        sha, subject = line.split("\t", 1)
        subject = subject.strip()
        if not subject:
            continue

        match = COMMIT_RE.match(subject)
        if match:
            scope = (match.group("scope") or "").strip()
            desc = match.group("desc").strip()
            if scope:
                desc = f"**{scope}**: {desc}"
            title = TYPE_TO_TITLE.get(match.group("type").lower(), OTHERS)
            item = f"- {desc} ([{sha}]({commit_url(args.repo, sha)}))"
            if match.group("breaking"):
                breaking.append(item)
        else:
            title = OTHERS
            item = f"- {subject} ([{sha}]({commit_url(args.repo, sha)}))"
        groups[title].append(item)

    lines = [f"## EasyCall v{args.version}", ""]

    if breaking:
        lines += ["### ⚠️ 不兼容变更", *breaking, ""]

    has_commits = False
    for title in ORDER:
        items = groups[title]
        if not items:
            continue
        has_commits = True
        lines += [f"### {title}", *items, ""]

    if not has_commits:
        lines += ["本次发布没有可展示的提交记录。", ""]

    lines += [
        "## 下载",
        "",
        "| 文件 | 说明 |",
        "| --- | --- |",
        "| `EasyCall-Teacher.exe` | 教师端 |",
        "| `EasyCall-Board.exe` | 大屏端 |",
        "| `updater.exe` | 在线更新器（需与两端放在同一目录） |",
        f"| `EasyCall-v{args.version}-Windows-x86_64.zip` | 完整压缩包（推荐首次安装） |",
        "| `SHA256SUMS.txt` | SHA-256 校验和 |",
        "",
        "已安装旧版本的用户可直接在程序内检查更新，或下载对应的 exe 覆盖原文件"
        "（`updater.exe` 必须同时存在）。",
        "",
    ]

    if args.repo and prev_tag:
        lines.append(
            f"**完整更新日志**: https://github.com/{args.repo}/compare/"
            f"{prev_tag}...v{args.version}"
        )
    elif args.repo:
        lines.append(f"**完整更新日志**: https://github.com/{args.repo}/commits/v{args.version}")

    print("\n".join(lines).rstrip() + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
