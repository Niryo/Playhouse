#!/usr/bin/env bash
# Samples the GTK app's main thread while the performance driver repeats one scenario, to find
# what makes it slow. Needs a session run.sh seeded (it keeps /tmp/phperf/<size> in the dev
# container until the next run). lldb attaches from a sidecar container that shares the dev
# container's PID namespace, because ptrace inside the container is blocked.
#
# usage: scripts/linux/perf/profile.sh <size> <scenario> [--runs 10] [--seconds 30] [--out <dir>]
#   <scenario> is a driver --only name (open_conversation, settings, chat, card_menu, idle, …).
set -euo pipefail
source "$(dirname "$0")/../dev/common.sh"
size="$1" scenario="$2"; shift 2
runs=10 seconds=30 out="$dev_state/profile-$size-$scenario"
while (($#)); do
  case "$1" in
    --runs) runs="$2"; shift 2 ;;
    --seconds) seconds="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done
mkdir -p "$out"
# The display, D-Bus and window manager run.sh started for the session end with its run.
docker exec "$dev_container" setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env bash -c "
  source /tmp/phperf/$size/env
  if ! pgrep -f \"Xvfb \$DISPLAY \" >/dev/null; then
    (setsid Xvfb \$DISPLAY -screen 0 1920x1200x24 >/dev/null 2>&1 &); sleep 1
    address=\$(dbus-daemon --session --fork --print-address=1)
    sed -i \"s|^export DBUS_SESSION_BUS_ADDRESS=.*|export DBUS_SESSION_BUS_ADDRESS=\$address|\" /tmp/phperf/$size/env
    (setsid openbox >/dev/null 2>&1 &); sleep 0.5
  fi"
docker exec "$dev_container" setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env bash -c "
  source /tmp/phperf/$size/env
  python3 /src/scripts/linux/perf/driver.py \$PERF_SESSION/fixture.json \$PERF_SESSION/profile-result.json \
    --runs $runs --soak-minutes 0 --idle-seconds 10 --only cold_start_skip,$scenario" > "$out/driver.log" 2>&1 &
driver=$!
pid=""
for _ in $(seq 1 120); do
  pid=$(docker exec "$dev_container" pgrep -f "^/tmp/phperf/$size/bin/playhouse\$" || true)
  [[ -n "$pid" ]] && break
  sleep 1
done
[[ -n "$pid" ]] || { printf 'The app never started; see %s/driver.log\n' "$out" >&2; exit 1; }
# Past its launch, so the samples are the scenario's.
sleep 8
# The stacks go through the cache volume: a bind mount of a macOS temporary directory would
# land in the Docker VM's own /tmp.
docker run --rm --cap-add SYS_PTRACE --pid "container:$dev_container" -v "$dev_volume:/build" -v "$dev_root:/src:ro" \
  "$dev_image" bash -c \
  "LD_LIBRARY_PATH=/usr/lib/swift/linux:/usr/lib/swift/host/compiler:/usr/lib/swift/host PYTHONPATH=\$(lldb -P) python3 /src/scripts/linux/perf/sample-main-thread.py $pid --seconds $seconds --out /build/perf-stacks.folded" 2>&1 \
  | tee "$out/hotspots.txt"
docker cp "$dev_container:/build/perf-stacks.folded" "$out/stacks.folded"
wait "$driver" || true
printf 'Profile: %s\n' "$out" >&2
