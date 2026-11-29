#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends sudo polkitd pkexec
mkdir -p /run/dbus /update-results
dbus-daemon --system --fork
useradd --create-home --shell /bin/bash playhouse-update
printf 'playhouse-update ALL=(root) NOPASSWD: ALL\n' >/etc/sudoers.d/playhouse-update
chmod 440 /etc/sudoers.d/playhouse-update

work="$(mktemp -d /var/tmp/playhouse-fusion-update.XXXXXX)"
cp -a /fixtures/. "$work/"
cp /src/scripts/linux/accessible-window.py /src/scripts/linux/task-operation-lock.py "$work/"
install -m 755 /src/scripts/fixtures/claude-code-fixture.py "$work/claude"
cp /src/scripts/fixtures/claude_fixture_handlers.py "$work/"
cp /src/scripts/linux/serve-update-fixtures.py "$work/serve-packages.py"
cp "$work/public/releases/download/v0.1.10/playhouse_0.1.10_arm64.deb" "$work/prior.deb"
apt-get install -y --no-install-recommends "$work/prior.deb"
chown -R playhouse-update:playhouse-update "$work"
result=0
runuser -u playhouse-update -- xvfb-run -a -s '-screen 0 1440x900x24' dbus-run-session -- bash -eu -c '
  openbox >/dev/null 2>&1 &
  manager=$!
  trap '\''kill "$manager" 2>/dev/null || true'\'' EXIT
  timeout 5s bash -c '\''until value="$(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null)" &&
    [[ "$value" == *"window id #"* ]]; do sleep 0.05; done'\''
  bash /src/scripts/linux/test-update-installation.sh "$1" docker "$2"
' playhouse-update "$work" "${1:-}" | tee /update-results/docker.log || result=$?

for relative in screenshots server.log wayland.log data/playhouse/Updates/package-install.log data/playhouse/Updates/last-install.json; do
  if [[ -e "$work/$relative" ]]; then cp -a "$work/$relative" /update-results/; fi
done
exit "$result"
