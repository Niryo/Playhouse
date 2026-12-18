#!/usr/bin/env bash
# The Linux performance harness: builds this worktree's optimized GTK snapshot in its dev
# container (the RELEASE=1 build), seeds an isolated session at each fixture size, drives the
# app through the scenarios with XTest and times them from the app's own frame log. See
# docs/linux-performance.md for the scenarios, the budgets and the recorded baseline.
#
# usage: scripts/linux/perf/run.sh [--sizes small,large] [--runs 5] [--soak-minutes 10]
#                                  [--idle-seconds 30] [--only scenario,...] [--out <dir>]
# Results: <out>/linux-<size>.json per size, <out>/results.json and <out>/results.md.
set -euo pipefail
source "$(dirname "$0")/../dev/common.sh"
here="$(cd "$(dirname "$0")" && pwd)"

sizes=small,large runs=5 soak=10 idle=30 only="" out=""
while (($#)); do
  case "$1" in
    --sizes) sizes="$2"; shift 2 ;;
    --runs) runs="$2"; shift 2 ;;
    --soak-minutes) soak="$2"; shift 2 ;;
    --idle-seconds) idle="$2"; shift 2 ;;
    --only) only="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done
out="${out:-$dev_state/perf-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out"

dev_ensure_container
dev_check_disk
printf 'Building the optimized GTK snapshot…\n' >&2
docker exec "${dev_source_env[@]}" -e RELEASE=1 "$dev_container" bash -c "$dev_build_snapshot_script"'
  rm -rf /tmp/phperf-bin; mkdir -p /tmp/phperf-bin; cp -a "$app/." /tmp/phperf-bin/; dev_unlock'

display=80
for size in ${sizes//,/ }; do
  display=$((display + 1))
  printf 'Seeding the %s fixture…\n' "$size" >&2
  # The session: the snapshot, isolated data, the UI fixtures, and a display of its own with a
  # window manager, as scripts/linux/dev/sandbox.sh starts. GTK's caret blink is off: it paints
  # a frame every half second in a focused text field, which no scenario is about.
  docker exec -e SIZE="$size" -e DISPLAY_NUMBER="$display" "$dev_container" bash /src/scripts/linux/perf/prepare.sh
  status=0
  docker exec -i "$dev_container" setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env \
    bash -ec 'source "/tmp/phperf/$1/env"; exec dbus-run-session -- bash -s -- "$@"' \
    bash "$size" "$runs" "$soak" "$idle" "$only" <<'SESSION' | tee "$out/linux-$size.log" || status=$?
set -euo pipefail
size="$1" runs="$2" soak="$3" idle="$4" only="$5"
Xvfb "$DISPLAY" -screen 0 1920x1200x24 >/dev/null 2>&1 &
display_pid=$!
wm_pid=
cleanup() {
  # A failed seed can leave its daemon and fixture provider running before the driver starts.
  pkill -u ubuntu -f "$PERF_SESSION/" 2>/dev/null || true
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
SESSION
  docker cp "$dev_container:/tmp/phperf/$size/result.json" "$out/linux-$size.json" || {
    if ((status == 0)); then status=1; fi
  }
  docker cp "$dev_container:/tmp/phperf/$size/perf.log" "$out/linux-$size-perf.log" 2>/dev/null || true
  docker cp "$dev_container:/tmp/phperf/$size/app.log" "$out/linux-$size-app.log" 2>/dev/null || true
  if ((status != 0)); then exit "$status"; fi
done
python3 "$here/report.py" "$out"
printf 'Results: %s\n' "$out" >&2
