#!/usr/bin/env bash
# Builds, on this machine, everything the Linux runner needs to run the Electron
# Playwright cases, so the runner downloads, installs and builds nothing:
#   - a dependencies archive: node_modules installed from electron's lockfile (pure JavaScript at test time: the
#     native packages are build tools, which only run here, except node-pty, whose Linux addon the
#     runner compiles with its toolchain from the headers below), the Electron Linux x64 runtime,
#     checked against the electron package's pinned checksums, and Electron's Node headers,
#     checked against their SHASUMS256.txt. It changes only
#     with the lockfile, is cached here by lockfile, and the runner keeps it by content
#     digest, so a rerun uploads nothing for it.
#   - an app archive: electron/out, built here from the working tree on every run and
#     byte-stable, so an unchanged rerun transfers nothing for it either.
# Usage: scripts/linux/electron-bundle.sh OUTPUT_DIR
# Prints "<deps archive>\t<deps sha256>\t<app archive>\t<app sha256>".
set -euo pipefail
output="$1"
cache="${PLAYHOUSE_ELECTRON_BUNDLE_CACHE:-$HOME/Library/Caches/Playhouse/electron-linux}"
mkdir -p "$cache" "$output"
# One bundle build at a time across worktrees, so concurrent runs never write the shared cache
# at once (macOS has no flock(1); Python's holds the lock for the re-executed script).
if [[ -z "${PLAYHOUSE_ELECTRON_BUNDLE_LOCKED:-}" ]]; then
  exec env PLAYHOUSE_ELECTRON_BUNDLE_LOCKED=1 python3 -c '
import fcntl, subprocess, sys
with open(sys.argv[1], "w") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    sys.exit(subprocess.call(sys.argv[2:]))
' "$cache/.lock" bash "$0" "$@"
fi
cd "$(dirname "$0")/../.."
root="$PWD"
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0 COPYFILE_DISABLE=1
pnpm=(corepack pnpm)
cd electron

# Bump when the archive layout changes.
format=4
key="$( { echo "format $format"; cat pnpm-lock.yaml package.json; } | shasum -a 256 | cut -d' ' -f1)"
deps="$cache/deps-$key.tar.gz"
if [[ ! -s "$deps" || ! -s "$deps.sha256" ]]; then
  echo "Preparing the Electron dependencies archive for the Linux runner." >&2
  # Install from the key's inputs alone, in a staging directory, so the archive depends only on
  # its key and the worktree's own install is left alone. No install script is needed: the
  # runner runs no build tool, and the archive carries Electron's Linux runtime itself.
  staging="$(mktemp -d)"
  trap 'rm -rf "$staging"' EXIT
  cp package.json pnpm-lock.yaml "$staging/"
  (cd "$staging" && "${pnpm[@]}" install --frozen-lockfile --prefer-offline --ignore-scripts >&2)
  version="$(node -p 'require(process.argv[1]).version' "$staging/node_modules/electron/package.json")"
  archive="electron-v$version-linux-x64.zip"
  checksum="$(node -p 'require(process.argv[1])[process.argv[2]]' "$staging/node_modules/electron/checksums.json" "$archive")"
  if [[ ! -s "$cache/$archive" ]] || ! echo "$checksum  $cache/$archive" | shasum -a 256 -c --quiet - 2>/dev/null; then
    curl --retry 3 -fLsS --max-time 600 "https://github.com/electron/electron/releases/download/v$version/$archive" -o "$cache/$archive.partial"
    echo "$checksum  $cache/$archive.partial" | shasum -a 256 -c --quiet -
    mv -f "$cache/$archive.partial" "$cache/$archive"
  fi
  mkdir "$staging/runtime"
  unzip -q "$cache/$archive" -d "$staging/runtime"
  # node-pty 1.1.0 ships no Linux prebuild; test-in-container.sh builds its addon against these,
  # as build-electron-deb.sh does (the same cache as electron-deb-inputs.sh).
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
  mkdir "$staging/headers"
  tar -xzf "$cache/$headers" -C "$staging/headers" --strip-components 1
  # Leave out Electron's macOS app and its path.txt (which names the macOS executable, so the
  # runtime override falls back to runtime/electron) and the macOS-only native build tools.
  # Compressed (about a third of the size), since the first upload of a lockfile goes over SSH.
  tar --no-xattrs --no-mac-metadata -czf "$deps.partial" \
    --exclude 'node_modules/.pnpm/electron@*/node_modules/electron/dist' \
    --exclude 'node_modules/.pnpm/electron@*/node_modules/electron/path.txt' \
    --exclude 'node_modules/.pnpm/@esbuild+darwin-*' --exclude 'node_modules/.pnpm/@rollup+rollup-darwin-*' \
    --exclude 'node_modules/.pnpm/fsevents@*' \
    -C "$staging" node_modules runtime headers
  shasum -a 256 "$deps.partial" | cut -d' ' -f1 > "$deps.sha256"
  mv -f "$deps.partial" "$deps"
  # Keep the two newest dependency archives.
  ls -t "$cache"/deps-*.tar.gz 2>/dev/null | tail -n +3 | while read -r stale; do rm -f "$stale" "$stale.sha256"; done
fi

if [[ "${2:-}" == amd64-test ]]; then
  bash "$root/scripts/linux/electron-deb-inputs.sh" "$output/inputs" amd64-test >&2
  driver="$(node -p 'const fs = require("node:fs"), path = require("node:path")
    path.dirname(require.resolve("playwright-core/package.json", { paths: [fs.realpathSync("node_modules/playwright")] }))')"
  mkdir "$output/inputs/driver"
  cp -R "$driver" "$output/inputs/driver/playwright-core"
  app="$output/electron-app.tar.gz"
  tar -czf "$app" -C "$output/inputs" app node-pty driver electron-version
  printf '%s\t%s\t%s\t%s\n' "$deps" "$(cat "$deps.sha256")" "$app" "$(shasum -a 256 "$app" | cut -d' ' -f1)"
  exit
fi

echo "Building the Electron app for the Linux runner." >&2
# Build against the same lockfile the archive was installed from (close to free when current).
"${pnpm[@]}" install --frozen-lockfile --prefer-offline >&2
"${pnpm[@]}" check >&2
PLAYHOUSE_TEST_BUILD=1 "${pnpm[@]}" build >&2
app="$output/electron-app.tar.gz"
# Byte-stable for the same build (sorted entries, no times or owners, gzip without a timestamp),
# so rsync sends nothing when an unchanged rerun produces the same out/.
python3 - "$app" <<'PY'
import gzip, os, sys, tarfile
with open(sys.argv[1], "wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as compressed, \
        tarfile.open(fileobj=compressed, mode="w", format=tarfile.PAX_FORMAT) as archive:
    def normalize(info):
        info.mtime, info.uid, info.gid, info.uname, info.gname = 0, 0, 0, "", ""
        info.mode = 0o755 if info.isdir() or info.mode & 0o111 else 0o644
        info.pax_headers = {}
        return info
    paths = []
    for directory, folders, files in os.walk("out"):
        folders.sort()
        paths.append(directory)
        paths.extend(os.path.join(directory, name) for name in sorted(files))
    for path in paths:
        archive.add(path, recursive=False, filter=normalize)
PY
printf '%s\t%s\t%s\t%s\n' "$deps" "$(cat "$deps.sha256")" "$app" "$(shasum -a 256 "$app" | cut -d' ' -f1)"
