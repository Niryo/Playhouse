#!/usr/bin/env bash
set -euo pipefail
mkdir tools
curl --retry 3 -fsSL https://registry.npmjs.org/pnpm/-/pnpm-10.28.2.tgz | tar xz -C tools
export PATH="$PWD/tools/package/bin:$PATH"
ln -s pnpm.cjs tools/package/bin/pnpm
pnpm install --frozen-lockfile --fetch-retries=2
pnpm check

# Install before the Playwright launch timeout starts. Check against the
# checksums from the integrity-pinned npm package.
version="$(node -p 'require("./node_modules/electron/package.json").version')"
archive="electron-v$version-linux-x64.zip"
checksum="$(node -p 'require("./node_modules/electron/checksums.json")[process.argv[1]]' "$archive")"
curl --retry 3 -fLsS --max-time 300 "https://github.com/electron/electron/releases/download/v$version/$archive" -o "$archive"
echo "$checksum  $archive" | sha256sum -c -
export ELECTRON_OVERRIDE_DIST_PATH="$PWD/tools/runtime"
unzip -q "$archive" -d "$ELECTRON_OVERRIDE_DIST_PATH"
pnpm test:wire
# The Playwright parity suite on a reference-sized screen (scripts/screen-snapshots/fixtures.json
# captures a 1680 x 900 window at scale 1), then Electron's captures against the macOS references.
# PLAYHOUSE_REPOSITORY names the checkout for the seeders and fixtures, since this copy holds
# only electron/. Pass Playwright arguments (such as --grep) through this script.
# With --atoms (PLAYHOUSE_ELECTRON_ATOMS=1) it also captures every atom snapshot fixture, at scales 1
# and 2, for the same comparison; --atoms without --case captures only the atoms.
# The windows open under a window manager (with-window-manager.sh), Openbox as on the GTK runner.
window_manager="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/with-window-manager.sh"
status=0
if [[ "${PLAYHOUSE_ELECTRON_ATOMS:-0}" != 1 || "${PLAYHOUSE_ELECTRON_CASES:-0}" != 0 ]]; then
  PLAYHOUSE_REPOSITORY=/src PLAYHOUSE_ELECTRON_ARTIFACTS="$PLAYHOUSE_ELECTRON_ARTIFACTS" \
    xvfb-run -a -s "-screen 0 1920x1200x24" dbus-run-session -- bash "$window_manager" pnpm test:ui "$@" || status=$?
fi
if [[ "${PLAYHOUSE_ELECTRON_ATOMS:-0}" == 1 ]]; then
  pnpm build
  TZ=UTC LANG=en_US.UTF-8 xvfb-run -a -s "-screen 0 1920x1200x24" dbus-run-session -- \
    node capture-atoms.mjs "$PLAYHOUSE_ELECTRON_ARTIFACTS/atom_snapshots" || status=$?
fi
compare=0
python3 /src/electron/parity/compare.py "$PLAYHOUSE_ELECTRON_ARTIFACTS" || compare=$?
(( status )) || status=$compare
exit "$status"
