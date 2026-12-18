#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
destination="$1"
scratch="$2"
shift 2
options=(-c release --scratch-path "$scratch" --force-resolved-versions -Xswiftc -DDEBUG "$@")
for product in playhouse playhouse-cli playhouse-daemon; do
  swift build "${options[@]}" --product "$product"
done
bin="$(swift build "${options[@]}" --show-bin-path)"
mkdir "$destination"
cp -a "$bin"/{playhouse,playhouse-cli,playhouse-daemon} "$bin"/GRDB_GRDB.* \
  Resources/PluginRuntime "$destination"/
bash "$repo/scripts"/linux/stage-desktop-assets.sh "$PWD" "$destination"/Assets/{PlayhouseLogo,AppIcon}.png
source "$repo/scripts"/app-profile.sh
playhouse_load_app_profile "$repo"
playhouse_write_linux_build_identity "$destination" "${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.linux"

