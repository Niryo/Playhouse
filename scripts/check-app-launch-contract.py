#!/usr/bin/env python3
"""Exercise launcher rejection using a copy of the real built app, never a fake CLI."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

bundle, root, data = map(Path, sys.argv[1:])
linux = sys.platform.startswith('linux')
profile = subprocess.run(['bash', str(root / 'scripts/app-profile.sh'), str(root)], check=True, capture_output=True, text=True)
profile = json.loads(profile.stdout)
env = os.environ.copy()
env['PLAYHOUSE_DATA_DIRECTORY'] = str(data)
env.pop('PLAYHOUSE_BRIDGE_SERVICE_NAME', None)
validator = [sys.executable, str(root / 'scripts/validate-app-launch.py'), str(bundle), profile['root'], profile['bundleID'], profile['dataDirectory']]
validation = subprocess.run(validator, env=env, capture_output=True, text=True)
if validation.returncode != 0:
    detail = validation.stderr or validation.stdout or f"validator exited with {validation.returncode}"
    raise RuntimeError(f"App launch validation failed: {detail}")
copy = data / ('launch-check' if linux else 'launch-check.app')
if copy.exists():
    raise RuntimeError('Refusing to replace an existing app fixture')
if linux:
    # A Linux build is the folder holding the app, CLI and daemon, which read the identity
    # scripts/app-profile.sh wrote beside them. The copy links the real binaries and carries its
    # own identity file to tamper with.
    copy.mkdir()
    for name in ('playhouse-cli', 'playhouse-daemon'):
        try:
            os.link(bundle / name, copy / name)
        except OSError:
            (copy / name).symlink_to(bundle / name)
    shutil.copy2(bundle / 'playhouse-identity.json', copy / 'playhouse-identity.json')
else:
    shutil.copytree(bundle, copy, symlinks=True)


def read_identity():
    if linux:
        return json.loads((copy / 'playhouse-identity.json').read_text(encoding='utf-8'))
    return plistlib.loads((copy / 'Contents/Info.plist').read_bytes())


def write_identity(identity):
    if linux:
        (copy / 'playhouse-identity.json').write_text(json.dumps(identity), encoding='utf-8')
    else:
        (copy / 'Contents/Info.plist').write_bytes(plistlib.dumps(identity))


try:
    original = read_identity()
    foreign_test_id = (
        'com.playhouse.app.e2e.foreign'
        if profile['kind'] == 'linked'
        else 'com.playhouse.app.worktree.w0000000000000000.e2e.foreign'
    )
    # The daemon and CLI ship beside the app and resolve their identity from this same file
    # (Info.plist via `Bundle.main` on macOS), so every identity/compatibility check collapses
    # onto it. A Linux build also records its bridge service, which must be its app's.
    if linux:
        def identity_of(identifier):
            return {'applicationIdentifier': identifier, 'bridgeIdentifier': identifier + '.bridge'}
        cases = [
            ({'storeCompatibilityVersion': None}, 'predates store isolation'),
            ({'sourceWorktree': '/another-worktree'}, 'another source worktree'),
            ({'sourceWorktree': '.'}, 'no absolute source worktree'),
            (identity_of('com.playhouse.foreign'), 'does not match this worktree profile'),
            (identity_of(foreign_test_id), 'Unexpected test app identity'),
            ({'bridgeIdentifier': 'com.playhouse.foreign.bridge'}, 'bridge service of another app'),
            ({'worktreeKey': 'w0000000000000000'}, 'different worktree key'),
            ({'dataDirectory': 'relative'}, 'no absolute profile data directory'),
        ]
    else:
        cases = [
            ({'PlayhouseStoreCompatibilityVersion': None}, 'predates store isolation'),
            ({'PlayhouseSourceWorktree': '/another-worktree'}, 'another source worktree'),
            ({'CFBundleIdentifier': 'com.playhouse.foreign'}, 'does not match this worktree profile'),
            ({'CFBundleIdentifier': foreign_test_id}, 'Unexpected test app identity'),
        ]
    # A bridge service override inherited from another app is refused with the untouched copy.
    cases.append(({}, 'bridge service override does not match', 'com.playhouse.foreign.bridge'))
    diagnostics = data / 'Diagnostics.jsonl'
    diagnostics_before = diagnostics.read_bytes() if diagnostics.exists() else None
    def store_snapshots():
        return {
            path: hashlib.sha256(path.read_bytes()).hexdigest()
            for pattern in ('*.store*', 'Playhouse-v3.sqlite*')
            for path in data.glob(pattern)
            if path.is_file()
        }

    snapshots = store_snapshots()
    for changes, reason, *bridge_override in cases:
        identity = dict(original)
        for key, value in changes.items():
            if value is None:
                identity.pop(key, None)
            else:
                identity[key] = value
        write_identity(identity)
        env['PLAYHOUSE_APP_PATH'] = str(copy)
        if bridge_override:
            env['PLAYHOUSE_BRIDGE_SERVICE_NAME'] = bridge_override[0]
        else:
            env.pop('PLAYHOUSE_BRIDGE_SERVICE_NAME', None)
        result = subprocess.run(['bash', str(root / 'scripts/playhouse.sh'), 'task', 'list'], env=env, capture_output=True, text=True, timeout=15)
        assert result.returncode == 2 and not result.stdout and reason in result.stderr, (reason, result.returncode, result.stdout, result.stderr)
    env.pop('PLAYHOUSE_BRIDGE_SERVICE_NAME', None)
    write_identity(original)
    env['PLAYHOUSE_DATA_DIRECTORY'] = profile['supportDirectory']
    result = subprocess.run(['bash', str(root / 'scripts/playhouse.sh'), 'task', 'list'], env=env, capture_output=True, text=True, timeout=15)
    assert result.returncode == 2 and not result.stdout and 'isolated temporary' in result.stderr, result.stderr
    diagnostics_after = diagnostics.read_bytes() if diagnostics.exists() else None
    assert diagnostics_after == diagnostics_before, 'Rejected launch reached bridge diagnostics: ' + (diagnostics_after or b'')[len(diagnostics_before or b''):].decode('utf-8', 'replace')[-1500:]
    if linux:
        env['XDG_DATA_HOME'] = str(data / 'xdg-data')
        env['PLAYHOUSE_DATA_DIRECTORY'] = str(Path(env['XDG_DATA_HOME']) / 'playhouse')
        result = subprocess.run(['bash', str(root / 'scripts/playhouse.sh'), 'task', 'list'], env=env, capture_output=True, text=True, timeout=15)
        assert result.returncode == 2 and not result.stdout and 'isolated temporary' in result.stderr, result.stderr
    assert snapshots == store_snapshots(), 'Rejected launch changed the task store'
finally:
    shutil.rmtree(copy)
print('Launch compatibility, worktree, identity, and data-directory checks passed.')
