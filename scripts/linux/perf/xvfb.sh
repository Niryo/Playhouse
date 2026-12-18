#!/usr/bin/env bash
set -euo pipefail
Xvfb "$DISPLAY" -screen 0 1920x1200x24 >/dev/null 2>&1 &
display_pid=$!
wm_pid=
cleanup() {
  # A failed seed can leave its daemon and fixture provider running before the driver starts.
  pkill -u "$(id -u)" -f "$PERF_SESSION/" 2>/dev/null || true
  if [[ -n "$wm_pid" ]]; then kill "$wm_pid" 2>/dev/null || true; fi
  kill "$display_pid" 2>/dev/null || true
  wait "$display_pid" 2>/dev/null || true
  if [[ -n "$wm_pid" ]]; then wait "$wm_pid" 2>/dev/null || true; fi
}
trap cleanup EXIT
sleep 1
openbox >/dev/null 2>&1 &
wm_pid=$!
sleep 0.5
# profile.sh replaces this address when it reopens the completed run's fixture.
printf 'export DBUS_SESSION_BUS_ADDRESS=%q\n' "$DBUS_SESSION_BUS_ADDRESS" >> "$PERF_SESSION/env"
bash /src/scripts/linux/perf/measure.sh "$@"
