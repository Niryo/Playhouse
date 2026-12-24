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
xvfb-run -a dbus-run-session -- pnpm test
