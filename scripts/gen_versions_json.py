#!/usr/bin/env python3
"""把已发布的 Release 资产汇总成 versions.json（版本 + 校验和 + 下载地址）。

updater.exe 目前按资产名从 `releases/latest/download/` 直接下载，
versions.json 用于给后续版本校验完整性、给站点/第三方镜像提供元数据。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from datetime import datetime, timezone

PACKAGE_SUFFIX = "-Windows-x86_64.zip"


def sha256sum(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_previous(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return {}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--assets", required=True, help="已下载的 Release 资产目录")
    parser.add_argument("--output", default="versions.json")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    args = parser.parse_args()

    tag = f"v{args.version}"
    release_url = f"https://github.com/{args.repo}/releases/download/{tag}" if args.repo else tag

    assets: dict[str, dict] = {}
    for name in sorted(os.listdir(args.assets)):
        path = os.path.join(args.assets, name)
        if not os.path.isfile(path):
            continue
        assets[name] = {
            "sha256": sha256sum(path),
            "size": os.path.getsize(path),
            "url": f"{release_url}/{name}",
        }

    package = next((name for name in assets if name.endswith(PACKAGE_SUFFIX)), None)

    previous = load_previous(args.output)
    prev_app = previous.get("app", {})
    released_at = prev_app.get("released_at")
    if prev_app.get("version") != args.version or not released_at:
        released_at = datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace(
            "+00:00", "Z"
        )

    data = {
        "schema": 1,
        "app": {
            "name": "EasyCall",
            "version": args.version,
            "tag": tag,
            "channel": "prerelease" if "-" in args.version else "stable",
            "released_at": released_at,
            "assets": assets,
            "package": {
                "file": package,
                "sha256": assets[package]["sha256"],
                "size": assets[package]["size"],
                "url": assets[package]["url"],
            }
            if package
            else None,
        },
    }

    with open(args.output, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
