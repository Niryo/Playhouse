"""Exercise a published board upgrade with the two apps' real macOS bridge binaries."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import subprocess
import tempfile
import time

SCRIPTS = Path(__file__).resolve().parent


def require(condition, message):
    if not condition:
        raise SystemExit(f"release upgrade: {message}")


def previous_app(root, repository, version, public_key):
    def download(pattern):
        subprocess.run(["gh", "release", "download", f"v{version}", "--repo", repository,
                        "--pattern", pattern, "--dir", root], check=True, timeout=300)

    download("playhouse-release.json")
    manifest = root / "playhouse-release.json"
    info = json.loads(subprocess.check_output([SCRIPTS / "release-tool.sh", "verify", manifest, public_key]))
    require(info["version"] == version, "the signed manifest names another release")
    asset = info["asset"]
    name = asset["name"]
    require(name in (f"Playhouse-{version}.zip", f"Playhouse-Electron-{version}.zip"), "unexpected archive name")
    download(name)
    archive = root / name
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    require(archive.stat().st_size == asset["size"] and digest.hexdigest() == asset["sha256"],
            "the previous archive does not match its signed manifest")
    subprocess.run(["ditto", "-x", "-k", archive, root / "previous"], check=True)
    app = root / "previous/Playhouse.app"
    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
    return app


def isolated_cli(app, destination, profile, identity):
    # Release binaries reject test overrides. Give unmodified copies their own worktree
    # identity so the daemon, preferences and store are separate from installed apps.
    source = app / "Contents"
    contents = destination / "Playhouse.app/Contents"
    binaries = contents / "MacOS"
    info = plistlib.loads((source / "Info.plist").read_bytes())
    info.update(CFBundleIdentifier=identity, PlayhouseApplicationBundleIdentifier=identity)
    runtime = Path("Resources/runtime/cli/identity.json")
    if (source / runtime).is_file():
        subprocess.run(["ditto", source, contents], check=True)
        metadata = json.loads((contents / runtime).read_text())
        metadata.update(bundleIdentifier=identity, channel="development")
        info.update(PlayhouseReleaseChannel="development")
        (contents / runtime).write_text(json.dumps(metadata))
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["codesign", "--force", "--sign", "-", contents.parent], check=True)
    else:
        # Upgrade from a published Swift build.
        binaries.mkdir(parents=True)
        for name in ("playhouse-cli", "playhouse-daemon"):
            shutil.copy2(source / "MacOS" / name, binaries / name)
        info.update(CFBundleExecutable="playhouse-cli")
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    env = {k: v for k, v in os.environ.items() if not k.startswith("PLAYHOUSE_")}
    env["PLAYHOUSE_DATA_DIRECTORY"] = str(profile)

    def cli(*args):
        stopping = args == ("daemon", "shutdown")
        if stopping:
            pid = cli("status")["processID"]
        result = subprocess.run([binaries / "playhouse-cli", *args], env=env, text=True,
                                stdout=subprocess.PIPE, timeout=60)
        require(result.returncode == 0, f"{destination.name} {args[:2]} failed: {result.stdout}")
        response = json.loads(result.stdout)
        require(response["ok"], f"{destination.name} {args[:2]} failed: {response.get('error')}")
        if stopping:
            for _ in range(200):
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.1)
            else:
                raise TimeoutError("The previous app still owns the profile")
        return response["result"]

    require(cli("version")["bundleIdentifier"] == identity, "CLI did not select the disposable profile")
    return cli


def check_upgrade(previous, candidate, profile):
    title, draft = "Release upgrade", "Keep this unsent draft."
    try:
        require(previous("task", "list")["tasks"] == [], "expected a new empty board")
        require((profile / "Playhouse-v3.sqlite").is_file(), "previous release opened the wrong store")
        task_id = previous("task", "create", "--title", title, "--prompt", draft)["id"]
    finally:
        previous("daemon", "shutdown")

    def check_task(prompt):
        task = candidate("task", "get", task_id)
        require((task["title"], task["status"], task["savedPrompt"]) == (title, "Backlog", prompt),
                "task title, status or draft did not survive")

    try:
        tasks = candidate("task", "list")["tasks"]
        require([task["id"] for task in tasks] == [task_id], "the upgraded board lost its task")
        candidate("epic", "list")
        candidate("label", "list")
        check_task(draft)
        edited = "Edited after the upgrade."
        candidate("task", "prompt", task_id, "--text", edited, "--status", "Backlog")
    finally:
        candidate("daemon", "shutdown")
    try:
        check_task(edited)
    finally:
        candidate("daemon", "shutdown")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository")
    parser.add_argument("version")
    parser.add_argument("public_key")
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="playhouse-upgrade-") as directory:
        root = Path(directory)
        previous = previous_app(root, args.repository, args.version, args.public_key)
        # Check the actual signed app before rewriting identities for store isolation.
        info = plistlib.loads((args.candidate / "Contents/Info.plist").read_bytes())
        require(info["PlayhouseApplicationBundleIdentifier"] == "com.playhouse.app" and
                info["PlayhouseReleaseFeedAsset"] == "playhouse-release.json",
                "candidate changed the native profile or update feed")
        subprocess.run([args.candidate / "Contents/MacOS" / info["CFBundleExecutable"],
                        SCRIPTS.parent / "app/profile.test.mjs"], check=True, timeout=60,
                       env={**os.environ, "ELECTRON_RUN_AS_NODE": "1",
                            "PLAYHOUSE_CANDIDATE_ASAR": str(args.candidate / "Contents/Resources/app.asar")})
        verified = subprocess.check_output([
            previous / "Contents/MacOS/playhouse-cli", "update", "verify-bundle",
            "--bundle", args.candidate, "--version", info["CFBundleShortVersionString"]],
            env={k: v for k, v in os.environ.items() if not k.startswith("PLAYHOUSE_")}, timeout=120)
        require(json.loads(verified)["result"]["certificateSHA256"], "previous updater rejected candidate")
        if not (previous / "Contents/Resources/runtime/cli/identity.json").exists():
            probe = subprocess.check_output([args.candidate / "Contents/MacOS/playhouse-daemon", "--version"], timeout=20)
            require(json.loads(probe)["result"]["version"] == info["CFBundleShortVersionString"],
                    "Swift installer health check failed")
        profiles = Path.home() / "Library/Application Support/Playhouse/Worktrees"
        profiles.mkdir(parents=True, exist_ok=True)
        profile = profiles / ("w" + secrets.token_hex(8))
        identity = f"com.playhouse.app.worktree.{profile.name}"
        profile.mkdir(mode=0o700)
        try:
            check_upgrade(isolated_cli(previous, root / "published", profile, identity),
                          isolated_cli(args.candidate, root / "candidate", profile, identity), profile)
        finally:
            # The daemon may have written preferences outside the profile directory.
            subprocess.run(["/usr/bin/defaults", "delete", identity], stderr=subprocess.DEVNULL)
            shutil.rmtree(profile)
    print(f"Task store upgrade from v{args.version} passed, including an edit and restart.")


if __name__ == "__main__":
    main()
