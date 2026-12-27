#!/usr/bin/env bash
set -euo pipefail
architecture="$(dpkg --print-architecture)"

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
cp /src/scripts/fixtures/*_fixture_*.py "$work/"
# The daemon-restart fixtures hold a turn across an update (`-reattach` in the executable name).
# Playhouse runs a provider override only from a folder its fixture marker owns.
mkdir "$work/provider-fixtures"
printf 'Playhouse bridge tests own this deterministic fixture (v1).\n' >"$work/provider-fixtures/.playhouse-bridge-fixture"
cp /src/scripts/fixtures/*_fixture_*.py "$work/provider-fixtures/"
install -m 755 /src/scripts/fixtures/claude-code-fixture.py "$work/provider-fixtures/claude-fixture-reattach"
install -m 755 /src/scripts/fixtures/codex-app-server-fixture.py "$work/provider-fixtures/codex-fixture-reattach"
cp /src/scripts/linux/serve-update-fixtures.py "$work/serve-packages.py"
cp "$work/public/releases/download/v0.1.10/playhouse_0.1.10_${architecture}.deb" "$work/prior.deb"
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

for relative in screenshots server.log wayland.log development.log socket/playhouse.sock.log data/playhouse/Updates/package-install.log data/playhouse/Updates/last-install.json; do
  if [[ -e "$work/$relative" ]]; then cp -a "$work/$relative" /update-results/; fi
done
cp -a "$work"/*.jsonl /update-results/ 2>/dev/null || true
find /home/playhouse-update "$work" -name Diagnostics.jsonl -type f -exec cp {} /update-results/ \; 2>/dev/null || true
exit "$result"
