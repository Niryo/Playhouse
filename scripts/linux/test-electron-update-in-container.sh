#!/usr/bin/env bash
# Root setup for scripts/linux/test-electron-update-installation.sh in a disposable arm64 container.
# Usage: test-electron-update-in-container.sh [CASE_ID]   (no case: the whole update workflow)
set -euo pipefail
architecture="$(dpkg --print-architecture)"
test_case="${1:-}"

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
# Claude Code as a person has it installed, on the PATH (the installed cases put the work folder
# on it, as the GTK cases do): a daemon that no test override reaches, such as the one the window
# the installer reopened starts, still finds a Claude Code to reattach a running turn with.
install -m 755 /src/scripts/fixtures/claude-code-fixture.py "$work/claude"
cp /src/scripts/fixtures/*_fixture_*.py "$work/"
# The installed cases that hold a turn across an update run the provider fixtures (`-reattach` in
# the executable name), from a folder their fixture marker owns, as the GTK cases do.
mkdir "$work/provider-fixtures"
printf 'Playhouse bridge tests own this deterministic fixture (v1).\n' >"$work/provider-fixtures/.playhouse-bridge-fixture"
cp /src/scripts/fixtures/*_fixture_*.py "$work/provider-fixtures/"
install -m 755 /src/scripts/fixtures/claude-code-fixture.py "$work/provider-fixtures/claude-fixture-reattach"
install -m 755 /src/scripts/fixtures/codex-app-server-fixture.py "$work/provider-fixtures/codex-fixture-reattach"
# The baseline the package manager installed, as a user would have it.
apt-get install -y --no-install-recommends "$work/public/releases/download/v0.1.10/playhouse-electron_0.1.10_${architecture}.deb"
chown -R playhouse-update:playhouse-update "$work"
result=0
runuser -u playhouse-update -- xvfb-run -a -s '-screen 0 1440x900x24' dbus-run-session -- bash -eu -c '
  openbox >/dev/null 2>&1 &
  manager=$!
  trap '\''kill "$manager" 2>/dev/null || true'\'' EXIT
  timeout 5s bash -c '\''until value="$(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null)" &&
    [[ "$value" == *"window id #"* ]]; do sleep 0.05; done'\''
  bash /src/scripts/linux/test-electron-update-installation.sh "$1" "$2"
' playhouse-update "$work" "$test_case" 2>&1 | tee /update-results/docker.log || result=$?

cp -a "$work/screenshots" "$work/server.log" "$work/electron.log" "$work/window.log" /update-results/ 2>/dev/null || true
cp -a "$work"/*.jsonl "$work"/*.log /update-results/ 2>/dev/null || true
cp -a "$work"/provider-fixtures/*-reattach.* /update-results/ 2>/dev/null || true
find "$work/runtime" -name '*.sock.log' -type f -exec cp {} /update-results/ \; 2>/dev/null || true
data="$work/config/Playhouse Electron/playhouse"
for relative in Updates/package-install.log Updates/last-install.json Updates/state.json; do
  if [[ -e "$data/$relative" ]]; then cp -a "$data/$relative" /update-results/; fi
done
find "$work" -name Diagnostics.jsonl -type f -exec cp {} /update-results/ \; 2>/dev/null || true
exit "$result"
