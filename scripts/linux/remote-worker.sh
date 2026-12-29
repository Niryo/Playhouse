#!/usr/bin/env bash
set -euo pipefail
umask 077
seat=()
if [[ "$1" == home-* ]]; then
  [[ "$(id -un)" == home ]]
  mkdir -p "$HOME/playhouse-seat-runner"
  cd "$HOME/playhouse-seat-runner"
  [[ "$(pwd -P)" == /home/home/playhouse-seat-runner ]]
  exec 9<"$3/lock"
else
cd "$HOME/playhouse-runner"
[[ "$(id -un)" == playhouse-test && "$(pwd -P)" == /home/playhouse-test/playhouse-runner ]] || exit 2
mkdir -p state
exec 9>state/lock
fi
root="$PWD"
mkdir -p state

podman=(podman --root "$root/engine/storage" --runroot "$root/runroot")
image=localhost/playhouse-runner
container=playhouse-test-run

if [[ "${1:-}" == status ]]; then
  flock -n 9 || { echo "Playhouse runner is busy."; exit 0; }
elif [[ "${1:-}" == clean ]]; then
  flock -w 3600 9 || { echo "Playhouse runner is busy." >&2; exit 75; }
else
  # Queue for up to an hour, but leave the queue once the host is gone: it sends nothing
  # until this worker holds the lock, so readable stdin while waiting means end of file.
  waited=0
  until flock -w 10 9; do
    if read -r -t 0; then echo "The host disconnected while queued." >&2; exit 75; fi
    (( (waited += 10) < 3600 )) || { echo "Playhouse runner is busy." >&2; exit 75; }
  done
fi

delete_directory() {
  "${podman[@]}" unshare python3 - "$1" <<'PY'
import pathlib, shutil, sys

directory = pathlib.Path(sys.argv[1])
if directory.exists():
    shutil.rmtree(directory)
PY
}

cleanup() {
  if "${podman[@]}" container exists "$container"; then
    "${podman[@]}" rm -fv "$container" >/dev/null || return
  else
    local status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
  if [[ -d "$root/run" ]]; then
    "${podman[@]}" unshare python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$root/run"
  fi
}

mkdir -p slot engine/context runroot
action="${1:-}"
shift
revision="${1:-}"
shift
case "$action" in
  status)
    "${podman[@]}" unshare du -sh engine slot runroot state
    if [[ -d run ]]; then "${podman[@]}" unshare du -sh run; fi
    "${podman[@]}" ps -a
    "${podman[@]}" images
    exit
    ;;
  clean)
    cleanup
    exit
    ;;
  home-perf|home-ui|home-screens)
    shift
    mode="${action#home-}"
    session=$(loginctl show-seat seat0 -p ActiveSession --value)
    [[ -n "$session" ]]
    for property in Name=home Type=x11 Active=yes LockedHint=no Display=:0; do
      loginctl show-session "$session" | grep -Fx "$property" >&2
    done
    monitors=$(DISPLAY=:0 xrandr --listmonitors | sed -n 's/^Monitors: *//p') || monitors=0
    if [[ "${monitors:-0}" == 0 ]]; then
      echo 'No monitor is connected to the home seat (all outputs disconnected); turn on the screen or use the virtual-screen modes (ui, screens).' >&2
      exit 1
    fi
    DISPLAY=:0 glxinfo -B | grep 'Accelerated: yes' >&2
    seat=(--device=/dev/dri/renderD128 --device=/dev/dri/card0 -v /tmp/.X11-unix/X0:/tmp/.X11-unix/X0:ro
          -v "$root/run/auth:/seat-auth:ro" -e XAUTHORITY=/seat-auth -e DISPLAY=:0)
    if [[ "$mode" == perf ]]; then
      seat+=(-e PERF_NATIVE=1 -e PERF_NATIVE_GL=1)
    else
      seat+=(-e PLAYHOUSE_CONTAINER_SEAT=1)
    fi
    ;;
  installed|electron-installed|update|electron-update|core|bridge|electron|ui|screens|atoms|perf) mode="$action" ;;
  *) exit 2 ;;
esac
cleanup
# A worker that ends on its own stops its disconnect watch first (set up below).
trap 'status=$?; if [[ -n "${disconnect_watch:-}" ]]; then kill -STOP "$disconnect_watch" 2>/dev/null || true; pkill -KILL -P "$disconnect_watch" -x cat 2>/dev/null || true; kill -KILL "$disconnect_watch" 2>/dev/null || true; fi; cleanup || { echo "Runner cleanup failed." >&2; if (( status == 0 )); then status=1; fi; }; exit "$status"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# One lock covers upload, build, test, artifact streaming and cleanup.
: > state/snapshot
snapshot="$root/run/source.tar.gz"
mkdir -p run
if [[ "$action" == home-* ]]; then
  # Keep the inhibitor on a private DBus connection until the worker exits.
  mkfifo run/guard-ready
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus" python3 -c '
import os, time, sys
from gi.repository import Gio, GLib
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
bus.call_sync("org.freedesktop.ScreenSaver", "/org/freedesktop/ScreenSaver",
              "org.freedesktop.ScreenSaver", "Inhibit",
              GLib.Variant("(ss)", ("Playhouse", "Reserved X11 benchmark")),
              GLib.VariantType.new("(u)"), Gio.DBusCallFlags.NONE, 5000, None)
print("ready", flush=True)
while os.getppid() == int(sys.argv[1]):
    time.sleep(1)
' "$$" 9>&- >run/guard-ready &
  IDLE_GUARD_PID=$!
  read -r -t 10 ready <run/guard-ready
  [[ "$ready" == ready ]]
  xauth nlist :0 | sed 's/^..../ffff/' | xauth -f run/auth nmerge -
  test -s run/auth
fi
# Signal readiness only after taking the shared lock. Keep one private
# delta basis per account across runs, outside the disposable run directory.
mkdir -p -m 700 state/upload
printf '%s/state/upload\n' "${root##*/}"
if [[ "$mode" == electron || "$mode" == electron-* ]]; then
  # The Electron dependency bundles kept from earlier runs, by content digest, so the host
  # uploads one only when it changed (scripts/linux/electron-bundle.sh).
  mkdir -p state/electron
  cached=()
  for kept in state/electron/*/.complete; do
    [[ -e "$kept" ]] && cached+=("$(basename "$(dirname "$kept")")")
  done
  echo "electron-cached ${cached[*]}"
fi
echo "Receiving the Playhouse source snapshot." >&2
read -r -t 1800 expected || {
  status=$?
  echo "Playhouse runner could not receive the source snapshot (upload interrupted or timed out, exit $status)." >&2
  exit "$status"
}
[[ "$expected" =~ ^[0-9a-f]{64}$ ]]
if [[ "$mode" == electron || "$mode" == electron-* ]]; then
  read -r -t 60 deps_digest app_digest || { echo 'Missing the Electron bundle digests.' >&2; exit 1; }
  [[ "$deps_digest" =~ ^[0-9a-f]{64}$ && "$app_digest" =~ ^[0-9a-f]{64}$ ]]
fi
# The host keeps stdin open until this worker exits. A killed or timed-out host leaves the
# SSH session (and this worker) running, so stdin ending early means nobody waits for the
# results: stop the container and the worker instead of building and testing for up to the
# container timeout while holding the shared lock and memory.
worker_pid=$$
(
  cat >/dev/null
  logger -t playhouse-runner "The host disconnected from the $action run; stopping it." || true
  "${podman[@]}" rm -f -t 5 "$container" >/dev/null 2>&1 || true
  kill -TERM "$worker_pid" 2>/dev/null || true
  pkill -TERM -P "$worker_pid" -x podman 2>/dev/null || true
  pkill -TERM -P "$worker_pid" -x timeout 2>/dev/null || true
) 9>&- <&0 >/dev/null 2>&1 &  # Without <&0, bash gives a background job /dev/null.
disconnect_watch=$!
disown "$disconnect_watch"  # The EXIT trap kills it; bash need not report that in the log.
flock -w 150 state/upload/upload.lock cp state/upload/source.tar.gz "$snapshot"
snapshot_hash="$(sha256sum "$snapshot" | cut -d' ' -f1)"
[[ "$snapshot_hash" == "$expected" ]] || { echo 'Snapshot checksum mismatch' >&2; exit 1; }
electron_mounts=()
if [[ "$mode" == electron || "$mode" == electron-* ]]; then
  deps_directory="$root/state/electron/$deps_digest"
  if [[ ! -e "$deps_directory/.complete" ]]; then
    echo "Unpacking the uploaded Electron dependencies." >&2
    # The host uploads the archive in chunks (scripts/test-linux-remote.sh).
    flock -w 150 state/upload/upload.lock cat state/upload/electron-deps-"$deps_digest"/part-* > run/electron-deps.tar.gz
    [[ "$(sha256sum run/electron-deps.tar.gz | cut -d' ' -f1)" == "$deps_digest" ]] || {
      echo 'Electron dependencies checksum mismatch; the next run uploads them again.' >&2
      flock -w 150 state/upload/upload.lock rm -rf "state/upload/electron-deps-$deps_digest"
      exit 1
    }
    rm -rf "$deps_directory" "$deps_directory.partial"
    mkdir -p "$deps_directory.partial"
    # Readable by the container's test user, which the rootless container maps to another ID.
    (umask 022; timeout 10m tar --no-same-owner -xzf run/electron-deps.tar.gz -C "$deps_directory.partial")
    chmod -R go+rX "$deps_directory.partial"
    rm run/electron-deps.tar.gz
    touch "$deps_directory.partial/.complete"
    mv "$deps_directory.partial" "$deps_directory"
  fi
  touch "$deps_directory"
  # Drop uploaded chunks once unpacked, and any left from an interrupted upload of another bundle.
  flock -w 150 state/upload/upload.lock find state/upload -maxdepth 1 -name 'electron-deps-*' -exec rm -rf {} +
  # Keep the two most recently used dependency bundles.
  ls -dt state/electron/*/ 2>/dev/null | tail -n +3 | while read -r stale; do rm -rf "$stale"; done
  flock -w 150 state/upload/upload.lock cp state/upload/electron-app.tar.gz run/electron-app.tar.gz
  [[ "$(sha256sum run/electron-app.tar.gz | cut -d' ' -f1)" == "$app_digest" ]] ||
    { echo 'Electron app checksum mismatch' >&2; exit 1; }
  mkdir -m 755 run/electron-app
  (umask 022; tar --no-same-owner -xzf run/electron-app.tar.gz -C run/electron-app)
  chmod -R go+rX run/electron-app
  rm run/electron-app.tar.gz
  electron_mounts=(-v "$deps_directory:/electron-deps:ro" -v "$root/run/electron-app:/electron-app:ro")
fi
delete_directory "$root/slot/src"
mkdir -m 755 slot/src
(umask 022; timeout 5m tar -xzf "$snapshot" -C slot/src)
image_key="$(sha256sum slot/src/scripts/linux/Dockerfile | cut -d' ' -f1)"
lock_key="$(sha256sum slot/src/scripts/linux/Package.resolved | cut -d' ' -f1)"
rm "$snapshot"
build_key="$image_key-$lock_key"
if [[ -d slot/build ]] && {
  [[ "$build_key" != "$(cat state/build-key 2>/dev/null || true)" ]] ||
  (( $("${podman[@]}" unshare du -sk slot/build | cut -f1) > 12582912 ))
}; then
  echo "Replacing the Swift build cache." >&2
  delete_directory "$root/slot/build"
fi
if (( $(df -Pk "$root" | awk 'END {print $4}') < 15728640 )); then
  echo "Playhouse runner requires at least 15 GiB free before starting." >&2
  exit 1
fi
if [[ "$image_key" != "$(cat state/image-key 2>/dev/null || true)" ]] ||
   ! "${podman[@]}" image exists "$image"; then
  : > state/image-key
  if "${podman[@]}" image exists "$image"; then
    "${podman[@]}" image rm -f "$image" >&2
  fi
  sed '1s@^FROM swift:@FROM docker.io/library/swift:@' \
    slot/src/scripts/linux/Dockerfile > engine/context/Dockerfile
  if [[ "$action" == home-* ]]; then
    echo 'RUN apt-get update && apt-get install -y mesa-utils libgl1-mesa-dri libgtk-4-bin gir1.2-gtk-4.0' >> engine/context/Dockerfile
  fi
  timeout -k 30s 30m "${podman[@]}" build --layers=false --force-rm \
    -t "$image" engine/context >&2
  printf '%s\n' "$image_key" > state/image-key
fi
if [[ -d slot/build ]]; then
  if [[ ! -f slot/build/.compiled ]]; then
    echo "Removing incomplete Swift compiler output." >&2
    delete_directory "$root/slot/build/out"
    delete_directory "$root/slot/build/perf-scratch"
    delete_directory "$root/slot/build/x86_64-unknown-linux-gnu"
    "${podman[@]}" unshare bash -c 'rm -f slot/build/build.db slot/build/build.db-*'
  fi
  echo "Reusing the Swift build cache." >&2
else
  echo "Starting with an empty Swift build cache." >&2
fi
mkdir -p slot/build run/artifacts
"${podman[@]}" unshare chmod 755 slot/build run/artifacts
printf '%s\n' "$build_key" > state/build-key
destination=/ui-results
if [[ "$mode" == atoms ]]; then destination=/atom-results; fi
limit=2700
if [[ "$mode" == perf ]]; then limit=10800; fi
result=0
if [[ "$action" == home-* ]]; then
  kill -0 "$IDLE_GUARD_PID"
  [[ "$(loginctl show-seat seat0 -p ActiveSession --value)" == "$session" ]]
fi
# A full PlayhouseCore compile peaks at about 6.1 GB, so 5 GB gets it killed; the
# runner has 7.5 GB, which leaves room only while its desktop session stays light.
if [[ "$mode" == *installed ]]; then
  selected=("$@")
  set --
  mkdir run/fixtures
  seat+=(-v "$root/run/fixtures:/fixtures")
fi
"${podman[@]}" run "${seat[@]}" --rm --memory=7g --memory-swap=7g --pull=never --init --timeout "$limit" --name "$container" \
  -v "$root/slot/src:/src:ro" -v "$root/slot/build:/build" "${electron_mounts[@]}" \
  -v "$root/run/artifacts:$destination" \
  -e "PLAYHOUSE_PERF_REVISION=$revision" -e "PLAYHOUSE_PERF_SNAPSHOT=$snapshot_hash" \
  -e PLAYHOUSE_SOURCE_CHECKOUT=/src \
  -e PLAYHOUSE_SOURCE_WORKTREE=/src -e PLAYHOUSE_SOURCE_PRIMARY_WORKTREE=/src \
  -w /src/Playhouse "$image" bash -c '
    swift() {
      case "$1" in
        build|test)
          local subcommand="$1"
          shift
          rm -f /build/.compiled
          # SwiftBuild can launch many frontends even at --jobs 1.
          command swift "$subcommand" --build-system native -debug-info-format none --jobs 1 \
            -Xswiftc -driver-batch-size-limit -Xswiftc 3 "$@" || return $?
          touch /build/.compiled
          ;;
        *) command swift "$@" ;;
      esac
    }
    export -f swift
    case "$2" in installed|electron-installed|update|electron-update) exec bash /src/scripts/linux/remote-package.sh "$@" ;; esac
    exec bash /src/scripts/linux/test-in-container.sh "$@"
  ' runner /build "$mode" "$@" >&2 || result=$?
if [[ "$mode" == *installed && "$result" == 0 ]]; then
  registry="$(cat run/artifacts/registry)"
  [[ -n "$registry" ]]
  mapfile -t cases <<< "$registry"
  if (( ${#selected[@]} )); then cases=("${selected[@]}"); fi
  index=0
  for id in "${cases[@]}"; do
    [[ "$id" =~ ^test_[a-zA-Z0-9_]+$ ]]
    echo "Linux installed $((++index))/${#cases[@]}: $id" >&2
    mkdir "run/artifacts/$id"
    "${podman[@]}" run --rm --memory=7g --pull=never --init --timeout 600 --name "$container" \
      -v "$root/slot/src:/src:ro" -v "$root/run/fixtures:/fixtures:ro" \
      -v "$root/run/artifacts/$id:/ui-results" \
      "${electron_mounts[@]}" "$image" bash /src/scripts/linux/remote-package.sh /build "$mode" "$id" >&2 || { result=$?; break; }
  done
fi
"${podman[@]}" unshare tar -C run/artifacts -cf - .
exit "$result"
