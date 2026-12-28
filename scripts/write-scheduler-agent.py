#!/usr/bin/env python3
"""Writes an app bundle's scheduler LaunchAgent: write-scheduler-agent.py <app>/Contents <bundle id>.

The agent fires scheduled tasks while the app is closed. The daemon registers it with SMAppService
only while a schedule exists. Each minute it runs a short-lived `playhouse-cli schedule tick`, which
starts the daemon on demand. The label follows the bundle identifier so worktree profiles never
share an agent. The native app (build-bridge.sh) and the Electron app (electron-builder.cjs) ship it.
"""
import plistlib
import sys
from pathlib import Path

contents, bundle_identifier = Path(sys.argv[1]), sys.argv[2]
folder = contents / "Library/LaunchAgents"
folder.mkdir(parents=True, exist_ok=True)
path = folder / f"{bundle_identifier}.scheduler.plist"
for other in folder.glob("*.scheduler.plist"):
    if other != path:
        other.unlink()
agent = {
    "Label": bundle_identifier + ".scheduler",
    "BundleProgram": "Contents/MacOS/playhouse-cli",
    "ProgramArguments": ["playhouse-cli", "schedule", "tick"],
    "AssociatedBundleIdentifiers": [bundle_identifier],
    "StartInterval": 60,
    "ProcessType": "Background",
    "StandardOutPath": "/dev/null",
    "StandardErrorPath": "/dev/null",
}
try:
    if plistlib.loads(path.read_bytes()) == agent:
        sys.exit(0)
except (OSError, plistlib.InvalidFileException):
    pass
path.write_bytes(plistlib.dumps(agent))
