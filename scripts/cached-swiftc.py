#!/usr/bin/env python3
"""Compiles a test helper binary with swiftc once per input fingerprint.

Usage: scripts/cached-swiftc.py --output <path> -- <swiftc command...>

The command is everything up to, and excluding, `-o <path>`. The fingerprint covers the
toolchain's version, the command's arguments, the content of every argument that names a
file, and every file under its -I and -L directories, so any source, flag or toolchain change
compiles afresh while unchanged inputs reuse the cached binary. Source paths are part of the
fingerprint, so each checkout keeps its own entries. Outputs are published atomically, so
concurrent runs of one checkout share them. Entries no run has used for a week are removed.
The binary is copied to --output.
"""

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def fingerprint(command, name):
    swiftc = command.index("swiftc") if "swiftc" in command else 0
    toolchain = subprocess.run([*command[:swiftc + 1], "-version"], capture_output=True, text=True, check=False)
    digest = hashlib.sha256()
    digest.update((toolchain.stdout + toolchain.stderr).encode())
    if command[0] == "xcrun":
        # Two Xcodes can share a Swift version and still build against different SDKs.
        sdk = subprocess.run([*command[:swiftc], "--show-sdk-path"], capture_output=True, text=True, check=False)
        digest.update(sdk.stdout.encode())
    digest.update("\0".join([name, *command]).encode())
    inputs = [Path(argument) for argument in command if os.path.isfile(argument)]
    for flag, value in zip(command, command[1:]):
        if flag in ("-I", "-L") and os.path.isdir(value):
            inputs.extend(path for path in sorted(Path(value).rglob("*")) if path.is_file())
    for path in inputs:
        digest.update(str(path).encode() + b"\0")
        digest.update(path.read_bytes())
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()
    command = arguments.command[1:] if arguments.command[:1] == ["--"] else arguments.command
    if not command:
        parser.error("Expected a swiftc command after --.")
    default_root = (Path.home() / ".cache" if sys.platform.startswith("linux") else Path.home() / "Library/Caches") / "PlayhouseBuild/TestSwift"
    cache_root = Path(os.environ.get("PLAYHOUSE_TEST_SWIFT_CACHE", default_root))
    temporary_root = None
    try:
        cache_root.mkdir(parents=True, exist_ok=True)
        if not os.access(cache_root, os.W_OK | os.X_OK):
            raise PermissionError(cache_root)
    except OSError:
        # A home the run cannot write to (as for a user with a reset environment) still
        # compiles; the binary is just not shared with later runs.
        cache_root = temporary_root = Path(tempfile.mkdtemp(prefix="playhouse-test-swift."))
    try:
        return publish(command, cache_root, arguments.output)
    finally:
        if temporary_root:
            shutil.rmtree(temporary_root, ignore_errors=True)


# Entries are per checkout and per source revision, so ones no run has used for a while go.
RETENTION_SECONDS = 7 * 24 * 3600


def prune(cache_root):
    cutoff = time.time() - RETENTION_SECONDS
    for entry in cache_root.iterdir():
        try:
            if entry.is_dir() and entry.stat().st_mtime < cutoff:
                shutil.rmtree(entry, ignore_errors=True)
        except FileNotFoundError:
            continue


def publish(command, cache_root, output):
    cached = cache_root / fingerprint(command, output.name) / output.name
    while True:
        if not cached.is_file():
            compiled = build(command, cache_root, cached)
            if compiled != 0:
                return compiled
        try:
            os.utime(cached.parent)
            install(cached, output)
            return 0
        except FileNotFoundError:
            # Another run's prune removed this week-old entry between the check and the copy,
            # so build it afresh. The new entry is fresh, so no prune removes it again.
            continue


def build(command, cache_root, cached):
    prune(cache_root)
    staging = Path(tempfile.mkdtemp(prefix=".staging.", dir=cache_root))
    try:
        compiled = subprocess.run([*command, "-o", str(staging / cached.name)])
        if compiled.returncode != 0:
            return compiled.returncode
        try:
            os.rename(staging, cached.parent)
        except OSError:
            # rename(2) refuses a non-empty target, so a concurrent build that published
            # the same fingerprint first wins; both outputs are identical.
            if not cached.is_file():
                raise
        return 0
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def install(cached, output):
    # Replace rather than overwrite: macOS keeps the code signature of a binary that has run, so
    # rewriting that file in place gets its next launch killed. A renamed copy is a new file.
    output.parent.mkdir(parents=True, exist_ok=True)
    descriptor, partial = tempfile.mkstemp(prefix=f".{output.name}.", dir=output.parent)
    os.close(descriptor)
    try:
        shutil.copy2(cached, partial)
        os.replace(partial, output)
    except BaseException:
        Path(partial).unlink(missing_ok=True)
        raise


if __name__ == "__main__":
    sys.exit(main())
