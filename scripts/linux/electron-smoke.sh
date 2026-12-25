#!/usr/bin/env bash
set -euo pipefail
# Runs the bundle the host built (scripts/linux/electron-bundle.sh): node_modules, the built
# app in out/ and the Electron runtime (ELECTRON_OVERRIDE_DIST_PATH) are already in place, so
# this script downloads, installs and builds nothing. The host already ran pnpm check.
export PATH="$PWD/node_modules/.bin:$PATH"
# package.json's test:wire, run without pnpm.
bash -c "$(node -p 'require("./package.json").scripts["test:wire"]')"
# The Playwright parity suite on a reference-sized screen (scripts/screen-snapshots/fixtures.json
# captures a 1680 x 900 window at scale 1), then Electron's captures against the macOS references.
# PLAYHOUSE_REPOSITORY names the checkout for the seeders and fixtures, since this copy holds
# only electron/. Pass Playwright arguments (such as --grep) through this script.
# With --atoms (PLAYHOUSE_ELECTRON_ATOMS=1) it also captures every atom snapshot fixture, at scales 1
# and 2, for the same comparison; --atoms without --case captures only the atoms.
# The windows open under a window manager (with-window-manager.sh), Openbox as on the GTK runner.
window_manager="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/with-window-manager.sh"
# Status sounds play through a private PulseAudio server with a null sink, started as on the
# bridge runner (test-bridge-as-user.sh) in a private XDG_RUNTIME_DIR, so the daemon records them
# as played (at volume 0, PLAYHOUSE_MUTE_SOUNDS=1) on a machine without an audio device.
XDG_RUNTIME_DIR="$(mktemp -d)"
export XDG_RUNTIME_DIR
trap 'pulseaudio --kill >/dev/null 2>&1 || true; rm -rf "$XDG_RUNTIME_DIR"' EXIT
pulseaudio -n --log-target=stderr --daemonize=yes --disable-shm=true --exit-idle-time=-1 \
  --load=module-native-protocol-unix --load=module-null-sink
pactl get-default-sink >/dev/null
status=0
if [[ "${PLAYHOUSE_ELECTRON_ATOMS:-0}" != 1 || "${PLAYHOUSE_ELECTRON_CASES:-0}" != 0 ]]; then
  PLAYHOUSE_REPOSITORY=/src PLAYHOUSE_ELECTRON_ARTIFACTS="$PLAYHOUSE_ELECTRON_ARTIFACTS" \
    xvfb-run -a -s "-screen 0 1920x1200x24" dbus-run-session -- bash "$window_manager" playwright test "$@" || status=$?
fi
if [[ "${PLAYHOUSE_ELECTRON_ATOMS:-0}" == 1 ]]; then
  TZ=UTC LANG=en_US.UTF-8 xvfb-run -a -s "-screen 0 1920x1200x24" dbus-run-session -- \
    node capture-atoms.mjs "$PLAYHOUSE_ELECTRON_ARTIFACTS/atom_snapshots" || status=$?
fi
compare=0
python3 /src/electron/parity/compare.py "$PLAYHOUSE_ELECTRON_ARTIFACTS" || compare=$?
(( status )) || status=$compare
exit "$status"
