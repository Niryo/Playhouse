#!/usr/bin/env bash
# Run from a terminal on the administrator-provisioned dedicated desktop.
set -euo pipefail
umask 077
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
source "$here/options.sh"
mode="${1:?Usage: native.sh perf|ui|screens OUTPUT [options]}"
output="${2:?Expected a fresh output directory}"
shift 2
case "$mode" in
  perf) perf_options "$@" ;;
  ui) (( $# > 0 )) && [[ "$1" == --case ]] || exit 2 ;;
  screens) (( $# == 0 )) || exit 2 ;;
  *) exit 2 ;;
esac
source "$here/../verify-test-seat.sh"
playhouse_verify_seat
[[ -n "${XDG_RUNTIME_DIR:-}" && -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]
if [[ "$mode" != perf ]]; then sizes=none runs=0 soak=0 idle=0 only=; fi
mkdir -- "$output"
output="$(cd "$output" && pwd -P)"
exec 9>"$HOME/playhouse-runner/state/lock"
flock -w 3600 9 || { echo 'Playhouse runner is busy.' >&2; exit 75; }
playhouse_verify_seat
export XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}"
unset LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER GDK_SCALE GDK_DPI_SCALE GTK_THEME GSK_RENDERER
{
  echo 'Profile: native X11, host GTK, GSK GL'
  date -u
  uname -smr
  cat /etc/os-release
  lscpu
  loginctl show-session "$XDG_SESSION_ID" -p Type -p Desktop -p Seat -p Display
  printf 'Fixtures: %s\nRuns: %s\nSoak minutes: %s\nIdle seconds: %s\nScenarios: %s\n' "$sizes" "$runs" "$soak" "$idle" "${only:-all}"
  xrandr --verbose
  xdpyinfo | awk '/dimensions:/ {print}'
  pkg-config --modversion gtk4
  gtk4-query-settings | awk '/gtk-theme-name|gtk-application-prefer-dark-theme|gtk-xft-dpi/'
  swift --version
  glxinfo -B
} > "$output/conditions.txt" 2>&1
grep -Eq 'Accelerated: yes' "$output/conditions.txt"
if grep -Ei 'OpenGL renderer string:.*(llvmpipe|softpipe|swrast)' "$output/conditions.txt"; then exit 1; fi
render_node=
for node in /dev/dri/renderD*; do
  if [[ -r "$node" && -w "$node" ]]; then render_node="$node"; break; fi
done
[[ -n "$render_node" ]] || { echo 'No accessible render node.' >&2; exit 1; }
printf 'Accessible render node: %s\n' "$render_node" >> "$output/conditions.txt"
python3 "$here/x11-compositor.py" >> "$output/conditions.txt"
if [[ "$mode" == perf || "$mode" == screens ]]; then
  read -r width height < <(xdpyinfo | awk '/dimensions:/ {split($2, size, "x"); print size[1], size[2]}')
  if (( width < 1920 || height < 1200 )); then
    echo 'Use an X11 screen of at least 1920×1200 for screen fixtures and benchmarks.' >&2
    exit 1
  fi
  GDK_BACKEND=x11 /usr/bin/python3 "$here/monitor.py" >> "$output/conditions.txt"
fi

work="$(mktemp -d /tmp/phnative.XXXXXX)"
unit=
cleanup() {
  if [[ -n "$unit" ]]; then systemctl --user stop "$unit" 2>/dev/null || true; fi
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
mkdir "$work/src"
# Build and measure the same captured inputs, without changing the source checkout.
cd "$repo"
if [[ -n "${PLAYHOUSE_NATIVE_SNAPSHOT:-}" ]]; then
  printf 'Base revision: %s\n' "$PLAYHOUSE_PERF_REVISION" >> "$output/conditions.txt"
  snapshot="$PLAYHOUSE_NATIVE_SNAPSHOT"
else
  printf 'Base revision: %s\n' "$(git rev-parse HEAD)" >> "$output/conditions.txt"
  snapshot="$work/source.tar.gz"
  bash "$repo/scripts/linux/source-snapshot.sh" "$snapshot"
fi
printf 'Source archive SHA256: %s\n' "$(sha256sum "$snapshot" | cut -d' ' -f1)" >> "$output/conditions.txt"
tar -xf "$snapshot" -C "$work/src"
cd "$work/src/Playhouse"
cp ../scripts/linux/Package.resolved Package.resolved
export PLAYHOUSE_SOURCE_CHECKOUT="$work/src"
export PLAYHOUSE_SOURCE_WORKTREE="$repo" PLAYHOUSE_SOURCE_PRIMARY_WORKTREE="$repo"
# A user service inherits the manager's environment. Pass the graphical and
# build inputs explicitly so saved bridge/provider or rendering overrides stay out.
service_env=(env -i "HOME=$HOME" "USER=$(id -un)" "PATH=$PATH" "DISPLAY=$DISPLAY"
  "XAUTHORITY=$XAUTHORITY" "XDG_SESSION_ID=$XDG_SESSION_ID")
if [[ "$mode" != perf ]]; then
  if [[ "$mode" == screens ]]; then
    case_id="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["case"])' ../scripts/screen-snapshots/fixtures.json)"
    set -- --case "$case_id"
  fi
  unit="playhouse-ui-${work##*.}.service"
  systemd-run --user --wait --pipe --collect --unit="$unit" \
    --working-directory="$PWD" --property=RuntimeMaxSec=7200 --property=TimeoutStopSec=15 \
    "${service_env[@]}" PLAYHOUSE_DESKTOP=1 "PLAYHOUSE_SOURCE_CHECKOUT=$work/src" \
    "PLAYHOUSE_SOURCE_WORKTREE=$repo" "PLAYHOUSE_SOURCE_PRIMARY_WORKTREE=$repo" \
    "PLAYHOUSE_LINUX_UI_RESULTS=$output" "PLAYHOUSE_LINUX_UI_TEMP=$work" \
    bash ../scripts/linux/test-visible.sh "$work/build" "$@" 2>&1 | tee "$output/ui.log"
  unit=
  if [[ "$mode" == screens ]]; then python3 ../scripts/screen-snapshots/screens.py compare "$output"; fi
  exit
fi
timeout -k 30s 90m bash ../scripts/linux/perf/build.sh "$work/bin" "$work/build" 2>&1 | tee "$output/build.log"
sha256sum "$work/bin"/{playhouse,playhouse-cli,playhouse-daemon} >> "$output/conditions.txt"
here="$work/src/scripts/linux/perf"
result=0
for size in ${sizes//,/ }; do
  playhouse_verify_seat
  dir="$work/$size"
  status=0
  # systemd owns the whole fixture process tree, including the detached bridge.
  unit="playhouse-perf-${work##*.}-$size.service"
  systemd-run --user --wait --pipe --collect --unit="$unit" \
    --property=RuntimeMaxSec=5400 --property=TimeoutStopSec=15 \
    "${service_env[@]}" bash -ec '
      here="$1"; shift
      SIZE="$1" DISPLAY_NUMBER=0 PERF_NATIVE=1 PERF_ROOT="$2" PERF_BIN="$2/bin" bash "$here/prepare.sh"
      size="$1"; source "$2/$size/env"; shift 2
      source "$here/../verify-test-seat.sh"; playhouse_verify_seat
      export PERF_NATIVE_GL=1
      exec dbus-run-session -- bash "$here/measure.sh" "$size" "$@"
    ' fixture "$here" "$size" "$work" "$runs" "$soak" "$idle" "$only" \
    2>&1 | tee "$output/linux-$size.log" || status=$?
  unit=
  for file in "$dir"/{perf.log,app.log,fixture.json,error-*.png}; do
    if [[ -f "$file" ]]; then cp "$file" "$output/linux-$size-${file##*/}"; fi
  done
  if [[ -f "$dir/result.json" ]]; then cp "$dir/result.json" "$output/linux-$size.json"
  elif (( status == 0 )); then status=1
  fi
  if (( status )); then result=$status; fi
done
python3 "$here/report.py" "$output"
exit "$result"
