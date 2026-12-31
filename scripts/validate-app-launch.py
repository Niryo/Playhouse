#!/usr/bin/env python3
"""Validate a selected bundle before executing any of its code."""
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile


def build_identity(bundle):
    """The identity keys of a macOS bundle's Info.plist or a Linux build's playhouse-identity.json."""
    if sys.platform.startswith('linux'):
        # A Linux build is the folder holding the Electron launcher and CLI; scripts/app-profile.sh
        # writes the identity they read at startup beside them.
        identity = json.loads((bundle / 'playhouse-identity.json').read_text(encoding='utf-8'))
        if not isinstance(identity, dict):
            raise ValueError('The selected app has no readable build identity. Rebuild it with scripts/run.sh.')
        return {
            'identifier': identity['applicationIdentifier'],
            'bridge': identity.get('bridgeIdentifier'),
            'compatibility': identity.get('storeCompatibilityVersion'),
            'worktree': identity.get('sourceWorktree', '/'),
            'data': identity['dataDirectory'],
            'key': identity.get('worktreeKey'),
        }
    app = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
    # The bridge daemon and CLI ship flat in Contents/MacOS (no separate XPC
    # bundle/Info.plist anymore) and resolve their identity from this same
    # Info.plist via `Bundle.main`, so there's nothing to cross-check them
    # against: a single identifier now governs the app, the CLI, and the
    # daemon by construction.
    identifier = app['CFBundleIdentifier']
    return {
        'identifier': identifier,
        'bridge': identifier + '.bridge',
        'compatibility': app.get('PlayhouseStoreCompatibilityVersion'),
        'worktree': app.get('PlayhouseSourceWorktree', '/'),
        'data': None,
    }


def validate():
    bundle = Path(sys.argv[1]).resolve()
    root = Path(sys.argv[2]).resolve()
    expected_id = sys.argv[3]
    profile_data = Path(sys.argv[4])
    expected_data = profile_data.resolve()
    build = build_identity(bundle)
    identifier = build['identifier']
    if build['compatibility'] != '2':
        raise ValueError('The selected app predates store isolation version 2. Rebuild it with scripts/run.sh.')
    source_worktree = Path(build['worktree'])
    if sys.platform.startswith('linux') and not source_worktree.is_absolute():
        raise ValueError('The selected app has no absolute source worktree.')
    if source_worktree.resolve() != root:
        raise ValueError('The selected app was built from another source worktree.')
    # A Linux build names its bridge itself; the daemon serves the app's identifier plus .bridge.
    if build['bridge'] != identifier + '.bridge':
        raise ValueError('The selected app names a bridge service of another app.')
    override = os.environ.get('PLAYHOUSE_BRIDGE_SERVICE_NAME')
    if override and override != identifier + '.bridge':
        raise ValueError('The bridge service override does not match the selected app.')
    data = Path(os.environ.get('PLAYHOUSE_DATA_DIRECTORY') or expected_data).resolve()
    if sys.platform.startswith('linux'):
        if os.environ.get('PLAYHOUSE_BRIDGE_SOCKET_PATH') and not override:
            raise ValueError('The bridge socket override requires a matching bridge service.')
        expected_key = expected_id.split('.worktree.', 1)[1] if '.worktree.' in expected_id else None
        if build['key'] != expected_key:
            raise ValueError('The selected app has a different worktree key.')
        if not Path(build['data']).is_absolute():
            raise ValueError('The selected app has no absolute profile data directory.')
    if '.e2e.' in identifier:
        if not os.environ.get('PLAYHOUSE_DATA_DIRECTORY') or not any(data.is_relative_to(p.resolve()) and data != p.resolve() for p in (Path('/tmp'), Path(tempfile.gettempdir()))):
            raise ValueError('A test app requires an explicit isolated temporary data directory.')
        if not (
            identifier.startswith(expected_id + '.e2e.')
        ):
            raise ValueError('Unexpected test app identity.')
        if sys.platform.startswith('linux'):
            support = profile_data.parent.parent.resolve() if expected_key else expected_data
            if data.is_relative_to(support) or data.is_relative_to(Path(build['data']).resolve()):
                raise ValueError('A test app requires an explicit isolated temporary data directory.')
    elif identifier != expected_id or data != expected_data or (
        build['data'] is not None and Path(build['data']).resolve() != expected_data
    ):
        raise ValueError('The selected app or data directory does not match this worktree profile.')
    print(data)


try:
    validate()
except (OSError, KeyError, TypeError, ValueError, plistlib.InvalidFileException) as error:
    print(f'Playhouse launch rejected: {error}', file=sys.stderr)
    sys.exit(2)
