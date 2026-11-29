#!/usr/bin/env bash
# Exercise the signed apt transaction and relaunch in the dedicated Fusion guest.
set -euo pipefail

if (( $# != 6 )); then
  printf 'Usage: %s <ubuntu.vmx> <ssh-user> <ssh-key> <fixture-directory> <restore.deb> <artifact-directory>\n' "$0" >&2
  exit 2
fi
fixture="$4"
restore="$5"
scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$scripts/linux/fusion-guest.sh"
configure_fusion_guest "$1" "$2" "$3"
[[ -d "$fixture/public" && -f "$fixture/server-cert.pem" && -f "$fixture/server-key.pem" && -f "$restore" ]]
mkdir -p -- "$6"
artifacts="$(cd "$6" && pwd)"
guest_tmp="$(ssh "${ssh_options[@]}" "$guest" 'mktemp -d /var/tmp/playhouse-fusion-update.XXXXXX')"
[[ "$guest_tmp" =~ ^/var/tmp/playhouse-fusion-update\.[A-Za-z0-9]+$ ]]

finish() {
  local status=$?
  trap - EXIT
  for relative in server.log wayland.log data/playhouse/Updates/package-install.log data/playhouse/Updates/last-install.json; do
    scp -q "${ssh_options[@]}" "$guest:$guest_tmp/$relative" "$artifacts/${relative##*/}" 2>/dev/null || true
  done
  ssh "${ssh_options[@]}" "$guest" "rm -rf -- $guest_tmp" || true
  exit "$status"
}
trap finish EXIT
scp -q "${ssh_options[@]}" "$restore" "$guest:$guest_tmp/prior.deb"
scp -q "${ssh_options[@]}" "$fixture/server-cert.pem" "$fixture/server-key.pem" \
  "$scripts/linux/accessible-window.py" "$scripts/linux/task-operation-lock.py" "$guest:$guest_tmp/"
scp -q "${ssh_options[@]}" "$scripts/linux/serve-update-fixtures.py" "$guest:$guest_tmp/serve-packages.py"
scp -p -q "${ssh_options[@]}" "$scripts/fixtures/claude-code-fixture.py" "$guest:$guest_tmp/claude"
scp -q "${ssh_options[@]}" "$scripts/fixtures/claude_fixture_handlers.py" "$guest:$guest_tmp/"
scp -q -r "${ssh_options[@]}" "$fixture/public" "$guest:$guest_tmp/public"
ssh "${ssh_options[@]}" "$guest" bash -s -- "$guest_tmp" \
  <"$scripts/linux/test-update-installation.sh" 2>&1 | tee "$artifacts/fusion.log"
