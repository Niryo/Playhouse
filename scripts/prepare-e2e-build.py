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


jobs = os.environ.get("PLAYHOUSE_E2E_JOBS", "4")
if not jobs.isascii() or not jobs.isdecimal() or not 1 <= int(jobs) <= 256:
    parser.error("PLAYHOUSE_E2E_JOBS must be an integer from 1 to 256")


def configuration_key():
    settings = {key: os.environ.get(key) for key in (
        "DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET",
        "SWIFT_EXEC", "OTHER_SWIFT_FLAGS", "SWIFT_OPTIMIZATION_LEVEL",
    )}
    if os.environ.get("XCODE_XCCONFIG_FILE"):
        override = Path(os.environ["XCODE_XCCONFIG_FILE"]).resolve()
        settings[str(override)] = hashlib.sha256(override.read_bytes()).hexdigest()
    return json.dumps([arguments.architecture, arguments.profile_bundle_id,
                       toolchain_fingerprint(), settings], sort_keys=True)


def source_fingerprint(configuration):
    paths = subprocess.run(
        ["git", "-C", str(root), "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        check=True,
        capture_output=True,
    ).stdout.split(b"\0")
    digest = hashlib.sha256()
    digest.update(configuration.encode())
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
            "scripts/test-e2e.sh",
            "scripts/cached-swiftc.py",
            "scripts/test-electron-live.sh",
            "scripts/test-ui-tart.sh",
            "scripts/check-e2e-locking.py",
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


configuration = configuration_key()
fingerprint = source_fingerprint(configuration)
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


workspace = cache_root / f"{root_key}-workspace"


def cache_bundle_is_valid(app):
    # The bridge daemon and CLI ship flat in Contents/MacOS and resolve their
    # identity from this same Info.plist via `Bundle.main` (no separate XPC
    # bundle/Info.plist to cross-check anymore).
    try:
        app_info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    except (OSError, plistlib.InvalidFileException):
        return False
    return (
        all(path.is_file() and os.access(path, os.X_OK)
            for path in (app / "Contents/MacOS" / name for name in
                         ("Playhouse", "playhouse-cli", "playhouse-daemon")))
        and app_info.get("CFBundleIdentifier") == bundle_id
        and app_info.get("PlayhouseSourceWorktree") == str(root)
        and app_info.get("PlayhouseStoreCompatibilityVersion") == "2"
    )


with (cache_root / f"{root_key}.lock").open("a+") as lock_file:
    wait_started = time.monotonic()
    print(f"Waiting for E2E build cache lock: {lock_file.name}", file=sys.stderr, flush=True)
    fcntl.flock(lock_file, fcntl.LOCK_EX)
    print(f"E2E build cache lock wait_seconds={time.monotonic() - wait_started:.3f}", file=sys.stderr, flush=True)
    if source_fingerprint(configuration_key()) != fingerprint:
        raise SystemExit("Source or configuration changed while waiting for the build lock.")
    reusable = (
        manifest.is_file()
        and manifest.read_text(encoding="utf-8").strip() == fingerprint
        and cli.is_file()
        and os.access(cli, os.X_OK)
        and cache_bundle_is_valid(app)
    )
    if reusable:
        print(f"Reusing matching E2E build {fingerprint[:16]}.", file=os.sys.stderr)
    else:
        print(f"Building E2E cache miss {fingerprint[:16]}.", file=sys.stderr, flush=True)
        marker = e2e_build_cache.begin_build(workspace, root, configuration)
        scratch = workspace / "DerivedData"
        print(f"Xcode jobs={jobs} workspace={scratch}", file=sys.stderr)
        subprocess.run(
            [
                "xcodebuild", "build-for-testing", "-jobs", jobs,
                *([] if os.environ.get("PLAYHOUSE_E2E_VERBOSE") == "1" else ["-quiet"]),
                f"PLAYHOUSE_E2E_JOBS={jobs}",
                f"OTHER_SWIFT_FLAGS=$(inherited) -j{jobs}",
                "-project", str(root / "Playhouse.xcodeproj"),
                "-scheme", "Playhouse",
                "-configuration", "Debug",
                "-destination", f"platform=macOS,arch={arguments.architecture}",
                "-derivedDataPath", str(scratch),
                "-only-testing:PlayhouseUITests/PlayhouseUITests",
                "CODE_SIGNING_ALLOWED=YES",
                "CODE_SIGN_IDENTITY=-",
                f"ARCHS={arguments.architecture}",
                "ONLY_ACTIVE_ARCH=YES",
                f"PLAYHOUSE_APP_BUNDLE_IDENTIFIER={bundle_id}",
            ],
            pass_fds=(lock_file.fileno(),),
            cwd=root,
            stdout=sys.stderr,
            check=True,
        )
        # Only the app is consumed. Never expose Xcode's writable products to a run.
        stage = workspace / "publish"
        staged_app = stage / app.relative_to(cache_path)
        staged_app.parent.mkdir(parents=True)
        subprocess.run(["cp", "-cR", str(scratch / app.relative_to(derived_data)),
                        str(staged_app)], check=True, pass_fds=(lock_file.fileno(),))
        if not cache_bundle_is_valid(staged_app):
            raise SystemExit("Invalid E2E app identity or missing executable.")
        e2e_build_cache.verify_revision(fingerprint, source_fingerprint(configuration_key()))
        e2e_build_cache.record_source_worktree(stage, root)
        (stage / manifest.name).write_text(fingerprint + "\n")
        e2e_build_cache.discard_invalid(cache_path)
        os.rename(stage, cache_path)
        marker.write_text(configuration)
        e2e_build_cache.mark_used(workspace)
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
