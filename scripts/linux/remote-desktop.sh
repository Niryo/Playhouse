#!/usr/bin/env bash
# Receives a trusted snapshot. Never uses another user's display or credentials.
set -euo pipefail
umask 077
[[ "$(id -un)" == playhouse-test ]] || exit 2
mode="$1"
export PLAYHOUSE_PERF_REVISION="$2"
shift 2
while read -r session _; do
  [[ "$(loginctl show-session "$session" -p User --value)" == "$(id -u)" &&
     "$(loginctl show-session "$session" -p Active --value)" == yes &&
     "$(loginctl show-session "$session" -p Type --value)" == x11 ]] || continue
  export XDG_SESSION_ID="$session"
  export DISPLAY="$(loginctl show-session "$session" -p Display --value)"
  break
done < <(loginctl list-sessions --no-legend)
[[ -n "${DISPLAY:-}" && -n "${XDG_SESSION_ID:-}" ]] || {
  echo 'No active X11 graphical seat for playhouse-test.' >&2
  exit 1
}
export XDG_RUNTIME_DIR="$(loginctl show-user "$(id -u)" -p RuntimePath --value)"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
work="$(mktemp -d /tmp/phseat.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
export PLAYHOUSE_NATIVE_SNAPSHOT="$work/source.tar.gz"
timeout 5m cat > "$PLAYHOUSE_NATIVE_SNAPSHOT"
tar -xzf "$PLAYHOUSE_NATIVE_SNAPSHOT" -C "$work" scripts
status=0
bash "$work/scripts/linux/perf/native.sh" "$mode" "$work/artifacts" "$@" >&2 || status=$?
if [[ -d "$work/artifacts" ]]; then tar -C "$work/artifacts" -cf - .; fi
exit "$status"
