#!/usr/bin/env bash
# Prepares, on this Mac, what scripts/linux/build-electron-deb.sh packages in a Linux
# container, so the container downloads nothing:
#   OUTPUT/runtime    Electron's linux-arm64 or test-only linux-x64 runtime, checked against the electron package's pinned checksum
#   OUTPUT/headers    Electron's Node headers for building node-pty's addon, checked against their SHASUMS256.txt
#   OUTPUT/app        electron/out (pnpm check and pnpm build from the working tree) and its package.json
#   OUTPUT/node-pty   node-pty's JavaScript, its Unix source and node-addon-api's headers
# Usage: scripts/linux/electron-deb-inputs.sh OUTPUT_DIR [amd64-test]
set -euo pipefail
output="$1"
[[ -n "$output" && ! -e "$output" ]] || { echo "Usage: $0 NEW_OUTPUT_DIR" >&2; exit 2; }
cache="${PLAYHOUSE_ELECTRON_BUNDLE_CACHE:-$HOME/Library/Caches/Playhouse/electron-linux}"
mkdir -p "$cache" "$output"
output="$(cd "$output" && pwd)"
cd "$(dirname "$0")/../../app"
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0 COPYFILE_DISABLE=1
pnpm=(corepack pnpm)
"${pnpm[@]}" install --frozen-lockfile --prefer-offline >&2
"${pnpm[@]}" check >&2
PLAYHOUSE_TEST_BUILD=0 "${pnpm[@]}" build >&2

version="$(node -p 'require("./node_modules/electron/package.json").version')"
case "${2:-arm64}" in
  arm64) runtime=arm64 ;;
  amd64-test) runtime=x64 ;;
  *) exit 2 ;;
esac
archive="electron-v$version-linux-$runtime.zip"
checksum="$(node -p 'require("./node_modules/electron/checksums.json")[process.argv[1]]' "$archive")"
[[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || { echo "No pinned checksum for $archive" >&2; exit 1; }
if [[ ! -s "$cache/$archive" ]] || ! echo "$checksum  $cache/$archive" | shasum -a 256 -c --quiet - 2>/dev/null; then
  curl --retry 3 -fLsS --max-time 600 "https://github.com/electron/electron/releases/download/v$version/$archive" -o "$cache/$archive.partial"
  echo "$checksum  $cache/$archive.partial" | shasum -a 256 -c --quiet -
  mv -f "$cache/$archive.partial" "$cache/$archive"
fi
mkdir "$output/runtime"
unzip -q "$cache/$archive" -d "$output/runtime"

headers="node-v$version-headers.tar.gz"
if [[ ! -s "$cache/$headers" ]]; then
  base="https://artifacts.electronjs.org/headers/dist/v$version"
  curl --retry 3 -fLsS --max-time 300 "$base/SHASUMS256.txt" -o "$cache/headers-$version.sha256"
  curl --retry 3 -fLsS --max-time 300 "$base/$headers" -o "$cache/$headers.partial"
  expected="$(awk -v name="$headers" '$2 == name { print $1 }' "$cache/headers-$version.sha256")"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { echo "No checksum for $headers" >&2; exit 1; }
  echo "$expected  $cache/$headers.partial" | shasum -a 256 -c --quiet -
  mv -f "$cache/$headers.partial" "$cache/$headers"
fi
mkdir "$output/headers"
tar -xzf "$cache/$headers" -C "$output/headers" --strip-components 1

mkdir -p "$output/app"
cp native/peer.c "$output/app/peer.c"
cp -R out "$output/app/out"
rm -rf "$output/app/out/renderer/snapshot.html" "$output/app/out/renderer/assets"/snapshot-* "$output/app/out/wire"
node -e '
const source = require("./package.json")
process.stdout.write(JSON.stringify({ name: source.name, productName: "Playhouse", version: source.version,
  main: source.main, dependencies: { "node-pty": source.dependencies["node-pty"] } }, null, 2) + "\n")
' > "$output/app/package.json"

pty="$(node -p 'require("node:fs").realpathSync("node_modules/node-pty")')"
addon="$(cd "$pty/.." && node -p 'require("node:path").dirname(require.resolve("node-addon-api/package.json", { paths: [process.argv[1]] }))' "$pty")"
mkdir -p "$output/node-pty/src/unix" "$output/node-pty/node-addon-api"
cp -R "$pty/lib" "$pty/package.json" "$pty/LICENSE" "$output/node-pty/"
cp "$pty/src/unix/pty.cc" "$output/node-pty/src/unix/"
cp "$addon"/*.h "$addon/package.json" "$output/node-pty/node-addon-api/"
printf '%s\n' "$version" > "$output/electron-version"
echo "$output"
