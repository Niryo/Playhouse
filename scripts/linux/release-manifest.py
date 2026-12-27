#!/usr/bin/env python3
"""Describe an arm64 Debian archive for the Playhouse Ed25519 signer."""

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
from urllib.parse import urlsplit


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("version")
    parser.add_argument("--build", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--notes", type=Path, required=True)
    parser.add_argument("--asset-url", required=True)
    # The Electron app's package (scripts/linux/build-electron-deb.sh) has its own name and manifest.
    parser.add_argument("--package-name", choices=["playhouse", "playhouse-electron"], default="playhouse")
    args = parser.parse_args()
    version = args.version
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
        parser.error("A release version must have canonical major.minor.patch components.")
    expected = f"{args.package_name}_{version}_arm64.deb"
    asset = urlsplit(args.asset_url)
    if args.package.name != expected or Path(asset.path).name != expected or asset.scheme != "https" or not asset.hostname:
        parser.error(f"Use {expected} and its HTTPS asset URL.")
    with args.package.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    print(json.dumps({
        "platform": "linux",
        "version": version,
        "build": args.build,
        "commit": args.commit,
        "publishedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "minimumSystemVersion": "26.04",
        "architecture": "arm64",
        "notes": args.notes.read_text(encoding="utf-8"),
        "asset": {
            "name": expected,
            "url": args.asset_url,
            "size": args.package.stat().st_size,
            "sha256": digest,
        },
    }, ensure_ascii=False))


if __name__ == "__main__":
    main()
