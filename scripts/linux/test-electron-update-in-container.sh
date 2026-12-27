#!/usr/bin/env bash
# Root setup for scripts/linux/test-electron-update-installation.sh in a disposable arm64 container.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends sudo polkitd pkexec
mkdir -p /run/dbus /update-results
dbus-daemon --system --fork
useradd --create-home --shell /bin/bash playhouse-update
printf 'playhouse-update ALL=(root) NOPASSWD: ALL\n' >/etc/sudoers.d/playhouse-update
chmod 440 /etc/sudoers.d/playhouse-update

work="$(mktemp -d /var/tmp/playhouse-electron-update.XXXXXX)"
cp -a /fixtures/. "$work/"
cp -a /driver/. "$work/"
cp /src/scripts/linux/serve-update-fixtures.py "$work/serve-packages.py"
cp /src/scripts/linux/electron-window.mjs "$work/"
# The baseline the package manager installed, as a user would have it.
apt-get install -y --no-install-recommends "$work/public/releases/download/v0.1.10/playhouse-electron_0.1.10_arm64.deb"
chown -R playhouse-update:playhouse-update "$work"
result=0
runuser -u playhouse-update -- xvfb-run -a -s '-screen 0 1440x900x24' dbus-run-session -- bash -eu -c '
  openbox >/dev/null 2>&1 &
  manager=$!
  trap '\''kill "$manager" 2>/dev/null || true'\'' EXIT
  timeout 5s bash -c '\''until value="$(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null)" &&
    [[ "$value" == *"window id #"* ]]; do sleep 0.05; done'\''
  bash /src/scripts/linux/test-electron-update-installation.sh "$1"
' playhouse-update "$work" | tee /update-results/docker.log || result=$?

cp -a "$work/screenshots" "$work/server.log" "$work/electron.log" "$work/window.log" /update-results/ 2>/dev/null || true
data="$work/config/Playhouse Electron/playhouse"
for relative in Updates/package-install.log Updates/last-install.json Updates/state.json; do
  if [[ -e "$data/$relative" ]]; then cp -a "$data/$relative" /update-results/; fi
done
find "$work" -name Diagnostics.jsonl -type f -exec cp {} /update-results/ \; 2>/dev/null || true
exit "$result"
