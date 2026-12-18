#!/usr/bin/env bash
set -euo pipefail
umask 077
desktop=()
if [[ "$1" == desktop-* ]]; then
  [[ "$(id -un)" == home ]] || exit 2
  mkdir -p "$HOME/playhouse-desktop-runner"
  cd "$HOME/playhouse-desktop-runner"
  [[ "$(pwd -P)" == /home/home/playhouse-desktop-runner ]] || exit 2
  session="$(loginctl show-seat seat0 -p ActiveSession --value)"
  [[ -n "$session" && "$(loginctl show-session "$session" -p Name --value)" == home &&
     "$(loginctl show-session "$session" -p Type --value)" == x11 &&
     "$(loginctl show-session "$session" -p LockedHint --value)" == no ]] ||
    { echo "Need an unlocked home X11 desktop on seat0." >&2; exit 1; }
  display="$(loginctl show-session "$session" -p Display --value)"
  [[ "$display" =~ ^:[0-9]+$ && -r ~/.Xauthority && -w /dev/dri/renderD128 ]] ||
    { echo "Missing X11 display, authority or render node." >&2; exit 1; }
  desktop=(--userns=keep-id:uid=1000,gid=1000 --user 0:0 --device /dev/dri/renderD128
    -v /tmp/.X11-unix:/tmp/.X11-unix:ro -v "$HOME/playhouse-desktop-runner/run/auth:/desktop-auth:ro"
    -e DISPLAY="$display" -e XAUTHORITY=/desktop-auth -e PLAYHOUSE_DESKTOP=1)
else
  cd "$HOME/playhouse-runner"
  [[ "$(id -un)" == playhouse-test && "$(pwd -P)" == /home/playhouse-test/playhouse-runner ]] || exit 2
fi
root="$PWD"
mkdir -p state

podman=(podman --root "$root/engine/storage" --runroot "$root/runroot")
image=localhost/playhouse-runner
container=playhouse-test-run

exec 9>state/lock
if [[ "${1:-}" == status ]]; then
  flock -n 9 || { echo "Playhouse runner is busy."; exit 0; }
else
  flock -w 3600 9 || { echo "Playhouse runner is busy." >&2; exit 75; }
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
  core|bridge|ui|screens|atoms|desktop-ui|desktop-screens|desktop-perf) mode="${action#desktop-}" ;;
  *) exit 2 ;;
esac
cleanup
trap 'status=$?; cleanup || { echo "Runner cleanup failed." >&2; if (( status == 0 )); then status=1; fi; }; exit "$status"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# One lock covers upload, build, test, artifact streaming and cleanup.
: > state/snapshot
delete_directory "$root/slot/src"
mkdir -m 755 slot/src
(umask 022; timeout 5m tar -xzf - -C slot/src)
image_key="$(sha256sum slot/src/scripts/linux/Dockerfile | cut -d' ' -f1)"
lock_key="$(sha256sum slot/src/scripts/linux/Package.resolved | cut -d' ' -f1)"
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
  if [[ "$action" == desktop-* ]]; then
    echo 'RUN apt-get update && apt-get install -y --no-install-recommends mesa-utils libgl1-mesa-dri && rm -rf /var/lib/apt/lists/*' >> engine/context/Dockerfile
  fi
  timeout -k 30s 30m "${podman[@]}" build --layers=false --force-rm \
    -t "$image" engine/context >&2
  printf '%s\n' "$image_key" > state/image-key
fi
if [[ -d slot/build ]]; then
  if [[ ! -f slot/build/.compiled ]]; then
    echo "Removing incomplete Swift compiler output." >&2
    delete_directory "$root/slot/build/out"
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
if [[ "$action" == desktop-* ]]; then
  limit=7200
  touch run/auth
  xauth nlist "$display" | sed 's/^..../ffff/' | xauth -f run/auth nmerge -
  [[ -s run/auth ]] || { echo "No display cookie." >&2; exit 1; }
  # keep-id maps container root to the first subordinate uid and ubuntu to home.
  "${podman[@]}" unshare chown 1:1 slot/build run/artifacts
fi
result=0
"${podman[@]}" run --rm --memory=5g --memory-swap=5g --pull=never --init --timeout "$limit" "${desktop[@]}" --name "$container" \
  -v "$root/slot/src:/src:ro" -v "$root/slot/build:/build" \
  -v "$root/run/artifacts:$destination" \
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
            -Xswiftc -driver-batch-size-limit -Xswiftc 8 "$@" || return $?
          touch /build/.compiled
          ;;
        *) command swift "$@" ;;
      esac
    }
    export -f swift
    exec bash /src/scripts/linux/test-in-container.sh "$@"
  ' runner /build "$mode" "$@" >&2 || result=$?
"${podman[@]}" unshare tar -C run/artifacts -cf - .
exit "$result"
