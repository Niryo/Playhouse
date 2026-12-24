#!/usr/bin/env bash
# Run from the source worktree. Include working-tree edits and omit deleted files.
set -euo pipefail
git ls-files -z --cached --others --exclude-standard -- Playhouse Vendor scripts LICENSE electron |
  python3 -c '
import os, pathlib, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as archive:
    for name in sorted(set(sys.stdin.buffer.read().split(b"\0")) - {b""}):
        path = pathlib.Path(os.fsdecode(name))
        if any(p.is_symlink() for p in (path, *path.parents)):
            sys.exit(f"Refusing symlink in snapshot: {path}")
        if path.is_file():
            archive.add(path, recursive=False)
' "$1"
