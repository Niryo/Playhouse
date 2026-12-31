#!/usr/bin/env bash
# Build the arm64 playhouse-electron package: the Electron app (electron/README.md, "Packaging and
# updates") with the Electron runtime, CLI and the privileged package installer, in
# /usr/lib/playhouse-electron beside the native /usr/lib/playhouse, which it never replaces.
# Run from the Playhouse Swift package folder in an arm64 Ubuntu build container.
# Usage: build-electron-deb.sh VERSION SCRATCH OUTPUT CHANNEL BUILD COMMIT INPUTS
#   INPUTS is the folder scripts/linux/electron-deb-inputs.sh prepared on the Mac.
set -euo pipefail

version="$1"
scratch="$2"
output="$3"
channel="${4:-development}"
build="${5:-$version}"
commit="${6:-}"
inputs="$7"
if [[ "$channel" != development && "$channel" != stable ]]; then
  printf 'Invalid Playhouse release channel: %s\n' "$channel" >&2
  exit 2
fi
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'The Electron package requires a major.minor.patch version.\n' >&2
  exit 2
fi
architecture="$(dpkg --print-architecture)"
[[ "$architecture" == arm64 || "${PLAYHOUSE_AMD64_FIXTURE:-}:$architecture:$channel:$commit:$(uname -m)" == 1:amd64:stable:local-update-fixture:x86_64 ]] || { echo 'The Electron package ships for arm64 only.' >&2; exit 2; }
for input in runtime/electron headers/include/node/node_api.h app/out/main/index.js node-pty/src/unix/pty.cc node-pty/node-addon-api/napi.h; do
  [[ -e "$inputs/$input" ]] || { printf 'Missing Electron package input: %s\n' "$input" >&2; exit 2; }
done
repo="$(cd "$(dirname "$0")/../.." && pwd)"
command -v dpkg-shlibdeps >/dev/null || { printf 'Install dpkg-dev in the package build environment.\n' >&2; exit 2; }

options=(--configuration release --scratch-path "$scratch" --static-swift-stdlib)
swift build "${options[@]}" --product playhouse-package-installer
binaries="$(swift build "${options[@]}" --show-bin-path)"

work="$(mktemp -d /tmp/playhouse-electron-deb.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
target="$root/usr/lib/playhouse-electron"
bin="$target/resources/bin"
install -d "$root/DEBIAN" "$root/usr/bin" "$root/usr/lib" "$root/usr/share/applications" \
  "$root/usr/share/icons/hicolor/512x512/apps" "$root/usr/share/doc/playhouse-electron"
cp -R "$inputs/runtime/." "$target"
mv "$target/electron" "$target/playhouse-electron"
rm -f "$target/resources/default_app.asar"
# Chromium's setuid sandbox helper, as electron-builder's package installs it.
chmod 4755 "$target/chrome-sandbox"
ln -s ../lib/playhouse-electron/playhouse-electron "$root/usr/bin/playhouse-electron"

cat >"$root/usr/bin/playhouse-electron-cli" <<'CLI'
#!/bin/sh
export XDG_DATA_HOME="${XDG_CONFIG_HOME:-$HOME/.config}/Playhouse Electron"
export PLAYHOUSE_DATA_DIRECTORY="$XDG_DATA_HOME/playhouse"
export PLAYHOUSE_BRIDGE_SERVICE_NAME=com.playhouse.app.worktree.we1ec700000000001.bridge
unset PLAYHOUSE_BRIDGE_SOCKET_PATH
exec /usr/lib/playhouse-electron/resources/bin/playhouse-cli "$@"
CLI
chmod 755 "$root/usr/bin/playhouse-electron-cli"

app="$target/resources/app"

install -d "$app" "$bin"
cp -R "$inputs/app/out" "$inputs/app/package.json" "$app/"
# node-pty's addon, built against Electron's Node-API headers.
pty="$app/node_modules/node-pty"
install -d "$pty/build/Release"
cp -R "$inputs/node-pty/lib" "$inputs/node-pty/package.json" "$inputs/node-pty/LICENSE" "$pty/"
clang++ -shared -fPIC -O2 -D_FORTIFY_SOURCE=2 -fexceptions -DNAPI_CPP_EXCEPTIONS -DBUILDING_NODE_EXTENSION \
  -I"$inputs/headers/include/node" -I"$inputs/node-pty/node-addon-api" \
  "$inputs/node-pty/src/unix/pty.cc" -lutil -o "$pty/build/Release/pty.node"

install -m 755 "$binaries/playhouse-package-installer" "$bin/playhouse-package-installer"
runtime="$target/resources/runtime"
mv "$app/out/runtime" "$runtime"
rm -f "$runtime/core/"*.node
clang -Wall -Werror -shared -fPIC -I"$inputs/headers/include/node" "$inputs/app/peer.c" -o "$runtime/core/peer.node"
cat > "$bin/playhouse-cli" <<'LAUNCHER'
#!/bin/sh
export PLAYHOUSE_CLI_EXECUTABLE=/usr/lib/playhouse-electron/resources/bin/playhouse-cli
export ELECTRON_RUN_AS_NODE=1
exec /usr/lib/playhouse-electron/playhouse-electron /usr/lib/playhouse-electron/resources/runtime/cli/index.cjs "$@"
LAUNCHER
chmod 755 "$bin/playhouse-cli"
python3 - "$target/release.json" "$version" "$build" "$commit" "$channel" <<'MAPPING'
import json
import sys
from pathlib import Path

destination, version, build, commit, channel = sys.argv[1:]
Path(destination).write_text(json.dumps({"version": version, "build": build, "commit": commit, "channel": channel}) + "\n")
identity = Path(destination).parent / "resources/runtime/cli/identity.json"
identity.write_text(json.dumps(dict(bundleIdentifier="com.playhouse.app.worktree.we1ec700000000001",
    version=version, build=build, commit=commit, channel=channel)) + "\n")
metadata = Path(destination).parent / "resources/app/package.json"
metadata.write_text(json.dumps({**json.loads(metadata.read_text()), "version": version}) + "\n")
MAPPING
install -D -m 644 "$repo"/scripts/linux/com.playhouse.electron.update.policy \
  "$root/usr/share/polkit-1/actions/com.playhouse.electron.update.policy"
install -m 644 "$repo/Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png" \
  "$root/usr/share/icons/hicolor/512x512/apps/com.playhouse.electron.png"
install -m 644 "$repo"/scripts/linux/playhouse-electron.desktop "$root/usr/share/applications/com.playhouse.electron.desktop"
install -m 644 "$repo/LICENSE" "$root/usr/share/doc/playhouse-electron/copyright"
install -m 644 "$target/LICENSES.chromium.html" "$root/usr/share/doc/playhouse-electron/"

mkdir "$work/debian"
cat >"$work/debian/control" <<CONTROL
Source: playhouse-electron
Section: devel
Priority: optional
Maintainer: Playhouse <Niryo@users.noreply.github.com>

Package: playhouse-electron
Architecture: $architecture
Description: Desktop workspace for coding agents
CONTROL
depends="$(cd "$work" && dpkg-shlibdeps -O --ignore-missing-info \
  -l"$target" -e"$target/playhouse-electron" -e"$pty/build/Release/pty.node" \
  -e"$runtime/core/peer.node" -e"$bin/playhouse-package-installer")"
depends="${depends#shlibs:Depends=}"
if [[ -z "$depends" || "$depends" == *$'\n'* ]]; then
  printf 'Could not determine the package shared-library dependencies.\n' >&2
  exit 1
fi
install_size="$(du -sk "$root/usr" | cut -f1)"
cat >"$root/DEBIAN/control" <<CONTROL
Package: playhouse-electron
Version: $version
Architecture: $architecture
Section: devel
Priority: optional
Maintainer: Playhouse <Niryo@users.noreply.github.com>
Homepage: https://github.com/Niryo/Playhouse
Installed-Size: $install_size
Depends: git, pkexec, $depends
Description: Desktop workspace for coding agents
 Playhouse manages tasks, repositories, and coding-agent conversations.
CONTROL
install -d "$output"
deb="$output/playhouse-electron_${version}_${architecture}.deb"
dpkg-deb --build --root-owner-group "$root" "$deb"
dpkg-deb --info "$deb"
