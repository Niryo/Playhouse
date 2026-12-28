#!/usr/bin/env python3
"""Build or reuse the content-matched app bundle used by CLI/XPC verification."""
import argparse
import fcntl
import hashlib
import json
import os
import plistlib
from pathlib import Path
import subprocess
import stat
import sys
import tempfile
import time

import e2e_build_cache

parser = argparse.ArgumentParser()
parser.add_argument("--root", required=True, type=Path)
parser.add_argument("--profile-bundle-id", required=True)
parser.add_argument("--architecture", required=True)
parser.add_argument("--fingerprint-only", action="store_true", help="Print the build key without building or locking.")
arguments = parser.parse_args()
root = arguments.root.resolve()


def toolchain_fingerprint():
    commands = [
        ["xcode-select", "-p"],
        ["xcodebuild", "-version"],
        ["xcrun", "--sdk", "macosx", "--show-sdk-version"],
        ["xcrun", "--sdk", "macosx", "--show-sdk-build-version"],
    ]
    return "\n".join(
        subprocess.run(command, check=True, capture_output=True, text=True).stdout.strip()
        for command in commands
    )


def source_fingerprint():
    paths = subprocess.run(
        ["git", "-C", str(root), "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        check=True,
        capture_output=True,
    ).stdout.split(b"\0")
    digest = hashlib.sha256()
    digest.update(arguments.architecture.encode())
    digest.update(arguments.profile_bundle_id.encode())
    digest.update(toolchain_fingerprint().encode())
    for raw_path in sorted(path for path in paths if path):
        relative_path = Path(os.fsdecode(raw_path))
        # These directories are development instructions/docs, not Xcode inputs. No build phase
        # reads electron/ either: it has its own build, and its parity ledger changes with every run.
        # Keep app resources, project settings, and build scripts conservative.
        if relative_path.parts[0] in {"docs", ".agents", ".codex", "electron"}:
            continue
        # The bridge cases and provider fixtures run from the checkout at test time;
        # no build phase reads them, so editing them must not force a rebuild.
        if relative_path.parts[:2] in {("scripts", "bridge_test_cases"), ("scripts", "fixtures")}:
            continue
        if relative_path.as_posix() in {
            "README.md",
            "AGENTS.md",
            "Playhouse/BridgeTests/BridgeTestContracts.json",
            "scripts/check-button-feedback.py",
            "scripts/check-e2e-build-cache.py",
            "scripts/check-electron-parity.py",
            "scripts/check-hover-scrollers.py",
            "scripts/check-test-parity.py",
            "scripts/prepare-e2e-fixture.py",
            "scripts/run-every-suite.py",
            "scripts/suite_inputs.py",
            "scripts/test-bridge.py",
            "workflow-improvements.md",
        }:
            continue
        path = root / os.fsdecode(raw_path)
        digest.update(raw_path)
        try:
            digest.update(str(stat.S_IMODE(path.lstat().st_mode)).encode())
            if path.is_symlink():
                digest.update(b"L" + os.fsencode(os.readlink(path)))
            elif path.is_file():
                digest.update(b"F" + path.read_bytes())
            else:
                digest.update(b"D")
        except FileNotFoundError:
            digest.update(b"MISSING")
    return digest.hexdigest()


fingerprint = source_fingerprint()
if arguments.fingerprint_only:
    print(fingerprint)
    raise SystemExit(0)
cache_root = Path(tempfile.gettempdir()) / "Playhouse-E2E-BuildCache"
root_key = hashlib.sha256(os.fsencode(root)).hexdigest()[:16]
cache_path = cache_root / f"{root_key}-{fingerprint}"
derived_data = cache_path / "DerivedData"
app = derived_data / "Build/Products/Debug/Playhouse.app"
cli = app / "Contents/MacOS/playhouse-cli"
bundle_id = f"{arguments.profile_bundle_id}.e2e.{fingerprint[:16]}"
manifest = cache_path / "source-fingerprint"
cache_root.mkdir(parents=True, exist_ok=True)


def cache_bundle_is_valid():
    # The bridge daemon and CLI ship flat in Contents/MacOS and resolve their
    # identity from this same Info.plist via `Bundle.main` (no separate XPC
    # bundle/Info.plist to cross-check anymore).
    try:
        app_info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    except (OSError, plistlib.InvalidFileException):
        return False
    return (
        app_info.get("CFBundleIdentifier") == bundle_id
        and app_info.get("PlayhouseSourceWorktree") == str(root)
        and app_info.get("PlayhouseStoreCompatibilityVersion") == "2"
    )


with (cache_root / f"{root_key}.lock").open("a+") as lock_file:
    wait_started = time.monotonic()
    print(f"Waiting for E2E build cache lock: {lock_file.name}", file=sys.stderr, flush=True)
    fcntl.flock(lock_file, fcntl.LOCK_EX)
    print(f"E2E build cache lock wait_seconds={time.monotonic() - wait_started:.3f}", file=sys.stderr, flush=True)
    reusable = (
        manifest.is_file()
        and manifest.read_text(encoding="utf-8").strip() == fingerprint
        and cli.is_file()
        and os.access(cli, os.X_OK)
        and cache_bundle_is_valid()
    )
    if reusable:
        print(f"Reusing matching E2E build {fingerprint[:16]}.", file=os.sys.stderr)
    else:
        print(f"Building E2E cache miss {fingerprint[:16]}.", file=sys.stderr, flush=True)
        cache_path.mkdir(parents=True, exist_ok=True)
        e2e_build_cache.record_source_worktree(cache_path, root)
        subprocess.run(
            [
                "xcodebuild", "build-for-testing", "-quiet",
                "-project", str(root / "Playhouse.xcodeproj"),
                "-scheme", "Playhouse",
                "-configuration", "Debug",
                "-destination", f"platform=macOS,arch={arguments.architecture}",
                "-derivedDataPath", str(derived_data),
                "-only-testing:PlayhouseUITests/PlayhouseUITests",
                "CODE_SIGNING_ALLOWED=YES",
                "CODE_SIGN_IDENTITY=-",
                f"ARCHS={arguments.architecture}",
                "ONLY_ACTIVE_ARCH=YES",
                f"PLAYHOUSE_APP_BUNDLE_IDENTIFIER={bundle_id}",
            ],
            cwd=root,
            stdout=sys.stderr,
            check=True,
        )
        if source_fingerprint() != fingerprint:
            raise SystemExit("The source tree changed while the E2E app was building; refusing to cache a mixed build.")
        if not cli.is_file() or not os.access(cli, os.X_OK):
            raise SystemExit(f"The app build did not produce its bundled CLI at {cli}.")
        temporary_manifest = manifest.with_suffix(".tmp")
        temporary_manifest.write_text(fingerprint + "\n", encoding="utf-8")
        os.replace(temporary_manifest, manifest)
    # Each source edit adds a full build; drop superseded idle ones while this
    # worktree's cache lock is held. A pruning problem must never fail a run.
    e2e_build_cache.mark_used(cache_path)
    try:
        removed, freed = e2e_build_cache.prune(
            cache_root,
            cache_path,
            max_idle_seconds=max(
                e2e_build_cache.MINIMUM_MAX_IDLE_SECONDS,
                float(
                    os.environ.get(
                        "PLAYHOUSE_E2E_BUILD_CACHE_MAX_IDLE_SECONDS",
                        e2e_build_cache.DEFAULT_MAX_IDLE_SECONDS,
                    )
                ),
            ),
        )
        if removed:
            print(
                f"Pruned {len(removed)} superseded E2E build(s), freeing {freed / 1024 ** 3:.1f} GiB.",
                file=sys.stderr,
            )
    except Exception as error:  # noqa: BLE001 - best-effort cleanup
        print(f"Warning: could not prune the E2E build cache: {error}", file=sys.stderr)

print(json.dumps({"derivedData": str(derived_data), "bundleID": bundle_id}))
