#!/usr/bin/env bash
# Build a shipping arm64 package or an explicitly requested amd64 desktop test package.
set -euo pipefail

version="$1"
scratch="$2"
output="$3"
channel="${4:-development}"
build="${5:-$version}"
commit="${6:-}"
if [[ "$channel" != development && "$channel" != stable ]]; then
  printf 'Invalid Playhouse release channel: %s\n' "$channel" >&2
  exit 2
fi
if [[ "$channel" == stable && ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'A stable Linux release requires a major.minor.patch version.\n' >&2
  exit 2
fi
if [[ ! "$version" =~ ^[0-9][0-9A-Za-z.+~-]*$ ]]; then
  printf 'Invalid Debian package version: %s\n' "$version" >&2
  exit 2
fi
architecture="$(dpkg --print-architecture)"
case "${PLAYHOUSE_LINUX_AMD64_DESKTOP_TEST:-0}:$architecture:$channel" in
  0:amd64:stable)
    [[ "${PLAYHOUSE_AMD64_FIXTURE:-}:$commit:$(uname -m)" == 1:local-update-fixture:x86_64 ]] ;;
  0:arm64:*) ;;
  1:amd64:development)
    [[ "$version" == *+desktoptest* ]] || {
      echo 'The amd64 test package version must include +desktoptest.' >&2
      exit 2
    }
    ;;
  *) echo 'Shipping packages require arm64. AMD64 requires explicit desktop-test opt-in.' >&2; exit 2 ;;
esac
repo="$(cd "$(dirname "$0")/../.." && pwd)"
command -v dpkg-shlibdeps >/dev/null || {
  printf 'Install dpkg-dev in the package build environment.\n' >&2
  exit 2
}

options=(--configuration release --scratch-path "$scratch" --force-resolved-versions --static-swift-stdlib)
for product in playhouse playhouse-cli playhouse-daemon playhouse-package-installer; do
  swift build "${options[@]}" --product "$product"
done
binaries="$(swift build "${options[@]}" --show-bin-path)"

work="$(mktemp -d /tmp/playhouse-deb.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
target="$root/usr/lib/playhouse"
install -d "$target" "$root/DEBIAN" "$root/usr/bin" "$root/usr/share/applications"
install -d "$root/usr/share/icons/hicolor/512x512/apps" "$root/usr/share/doc/playhouse"
for product in playhouse playhouse-cli playhouse-daemon; do
  install -m 755 "$binaries/$product" "$target/$product"
  ln -s "../lib/playhouse/$product" "$root/usr/bin/$product"
done
install -m 755 "$binaries/playhouse-package-installer" "$target/playhouse-package-installer"
install -D -m 644 "$repo"/scripts/linux/com.playhouse.app.update.policy \
  "$root/usr/share/polkit-1/actions/com.playhouse.app.update.policy"
python3 - "$target/release.json" "$version" "$build" "$commit" "$channel" <<'MAPPING'
import json
import sys
from pathlib import Path

destination, version, build, commit, channel = sys.argv[1:]
Path(destination).write_text(json.dumps({"version": version, "build": build, "commit": commit, "channel": channel}) + "\n")
MAPPING
cp -R Resources/PluginRuntime "$target/PluginRuntime"
bash "$repo"/scripts/linux/stage-desktop-assets.sh "$PWD" "$target/Assets" \
  "$root/usr/share/icons/hicolor/512x512/apps/com.playhouse.app.png"
install -m 644 "$repo/LICENSE" "$root/usr/share/doc/playhouse/copyright"
install -m 644 Resources/LinuxFonts/*-OFL.txt "$root/usr/share/doc/playhouse/"
for license in Resources/LinuxIcons/*-LICENSE.txt; do
  install -m 644 "$license" "$root/usr/share/doc/playhouse/icons-$(basename "$license")"
done
install -m 644 "$repo"/scripts/linux/playhouse.desktop "$root/usr/share/applications/com.playhouse.app.desktop"
for unit in playhouse-scheduler.service playhouse-scheduler.timer; do
  install -D -m 644 "$repo/scripts/linux/$unit" "$root/usr/lib/systemd/user/$unit"
done

# Read the actual linked system libraries, so the package cannot silently
# depend on development libraries that only exist in the Swift build image.
mkdir "$work/debian"
cat >"$work/debian/control" <<CONTROL
Source: playhouse
Section: devel
Priority: optional
Maintainer: Playhouse <Niryo@users.noreply.github.com>

Package: playhouse
Architecture: $architecture
Description: Desktop workspace for coding agents
CONTROL
depends="$(cd "$work" && dpkg-shlibdeps -O \
  -e"$target/playhouse" -e"$target/playhouse-cli" -e"$target/playhouse-daemon" \
  -e"$target/playhouse-package-installer")"
depends="${depends#shlibs:Depends=}"
if [[ -z "$depends" || "$depends" == *$'\n'* ]]; then
  printf 'Could not determine Playhouse shared-library dependencies.\n' >&2
  exit 1
fi
install_size="$(du -sk "$root/usr" | cut -f1)"
cat >"$root/DEBIAN/control" <<CONTROL
Package: playhouse
Version: $version
Architecture: $architecture
Section: devel
Priority: optional
Maintainer: Playhouse <Niryo@users.noreply.github.com>
Homepage: https://github.com/Niryo/Playhouse
Installed-Size: $install_size
Depends: git, pkexec, libgtk-4-media-gstreamer, gstreamer1.0-libav, libcanberra-pulse, sound-theme-freedesktop, $depends
Description: Desktop workspace for coding agents
 Playhouse manages tasks, repositories, and coding-agent conversations.
CONTROL
install -d "$output"
deb="$output/playhouse_${version}_${architecture}.deb"
dpkg-deb --build --root-owner-group "$root" "$deb"
dpkg-deb --fsys-tarfile "$deb" | tar -tf - >"$work/archive-files"
for unit in playhouse-scheduler.service playhouse-scheduler.timer; do
  grep -Fxq "./usr/lib/systemd/user/$unit" "$work/archive-files"
done
dpkg-deb --info "$deb"
