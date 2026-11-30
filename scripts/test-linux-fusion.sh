#!/usr/bin/env bash
# Verify the installed desktop, CLI, and daemon in a dedicated Fusion guest.
set -euo pipefail

if (( $# != 4 )); then
  printf 'Usage: %s <ubuntu.vmx> <ssh-user> <ssh-key> <playhouse.deb>\n' "$0" >&2
  exit 2
fi
package="$4"
scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$scripts/linux/fusion-guest.sh"
configure_fusion_guest "$1" "$2" "$3"
[[ -f "$package" ]]
guest_tmp="$(ssh "${ssh_options[@]}" "$guest" 'mktemp -d /tmp/playhouse-fusion-test.XXXXXX')"
[[ "$guest_tmp" =~ ^/tmp/playhouse-fusion-test\.[A-Za-z0-9]+$ ]]
trap 'ssh "${ssh_options[@]}" "$guest" "rm -rf -- $guest_tmp"' EXIT
scp "${ssh_options[@]}" "$package" "$guest:$guest_tmp/package.deb"
ssh "${ssh_options[@]}" "$guest" bash -s -- "$guest_tmp" <<'GUEST'
set -euo pipefail
work="$1"
test "$(uname -m)" = aarch64
test "$(systemd-detect-virt --vm)" = vmware
test "$(dpkg-deb -f "$work/package.deb" Package)" = playhouse
test "$(dpkg-deb -f "$work/package.deb" Architecture)" = arm64

has_wayland=false
while IFS= read -r session; do
  if [[ "$(loginctl show-session "$session" -p Type --value)" == wayland &&
        "$(loginctl show-session "$session" -p Active --value)" == yes ]]; then
    has_wayland=true
  fi
done < <(loginctl list-sessions --no-legend | awk -v user="$USER" '$3 == user { print $1 }')
if [[ "$has_wayland" != true ]]; then
  printf 'Start an active Ubuntu Wayland desktop session as %s.\n' "$USER" >&2
  exit 1
fi
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export XDG_DATA_HOME="$work/data"
export PLAYHOUSE_BRIDGE_SERVICE_NAME="com.playhouse.app.fusion.${work##*.}"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
WAYLAND_DISPLAY="$(systemctl --user show-environment | sed -n 's/^WAYLAND_DISPLAY=//p')"
export WAYLAND_DISPLAY
test -n "$WAYLAND_DISPLAY"
test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
export GDK_BACKEND=wayland GTK_A11Y=atspi

if pgrep -u "$(id -u)" -x playhouse >/dev/null; then
  printf 'Close Playhouse in the dedicated verification guest before installing.\n' >&2
  exit 1
fi
version="$(dpkg-deb -f "$work/package.deb" Version)"
sudo -n apt-get install -y --reinstall --no-install-recommends "$work/package.deb"
test "$(dpkg-query -W -f='${Version}' playhouse)" = "$version"
dpkg-query -W -f='Installed Playhouse ${Version} (${Architecture})\n' playhouse
for executable in playhouse playhouse-cli playhouse-daemon; do
  test "$(readlink -f "/usr/bin/$executable")" = "/usr/lib/playhouse/$executable"
done
test -x /usr/lib/playhouse/playhouse-package-installer
test -r /usr/share/polkit-1/actions/com.playhouse.app.update.policy
systemctl --user daemon-reload
for unit in playhouse-scheduler.service playhouse-scheduler.timer; do
  test "$(systemctl --user show "$unit" --property=FragmentPath --value)" = "/usr/lib/systemd/user/$unit"
done
if systemctl --user is-enabled --quiet playhouse-scheduler.timer ||
   systemctl --user is-active --quiet playhouse-scheduler.timer; then
  printf 'The dedicated verification user already has an enabled or running Playhouse timer.\n' >&2
  exit 1
fi
json_field() {
  python3 -c 'import json, sys; data = json.load(sys.stdin); assert data["ok"]; print(data["result"][sys.argv[1]])' "$1"
}
test "$(/usr/bin/playhouse-cli version | json_field version)" = "$version"
test "$(/usr/bin/playhouse-daemon --version | python3 -c 'import json, sys; print(json.load(sys.stdin)["version"])')" = "$version"
repo="$work/repository"
git init -q -b main "$repo"
git -C "$repo" -c user.name=Playhouse -c user.email=fixture@example.invalid commit -qm 'Fixture baseline' --allow-empty
title="Fusion Wayland persistence ${work##*.}"
app=
task=
timer_config_dir="$XDG_RUNTIME_DIR/systemd/user/playhouse-scheduler.service.d"
timer_config="$timer_config_dir/90-fusion-test-${work##*.}.conf"
timer_configured=false
alternate_used=false
alternate_cli() {
  XDG_DATA_HOME="$work/alternate data" PLAYHOUSE_BRIDGE_SERVICE_NAME="$PLAYHOUSE_BRIDGE_SERVICE_NAME.alternate" \
    /usr/bin/playhouse-cli "$@"
}
cleanup() {
  if [[ "$alternate_used" == true ]]; then alternate_cli daemon shutdown >/dev/null || true; fi
  if [[ "$timer_configured" == true ]]; then
    systemctl --user disable --now playhouse-scheduler.timer >/dev/null 2>&1 || true
    unlink "$timer_config" || true
    rmdir "$timer_config_dir" 2>/dev/null || true
    systemctl --user daemon-reload || true
  fi
  if [[ -n "$app" ]]; then kill "$app" 2>/dev/null || true; wait "$app" 2>/dev/null || true; fi
  /usr/bin/playhouse-cli daemon shutdown >/dev/null || true
  cat "$work/wayland.log" 2>/dev/null || true
}
trap cleanup EXIT
first_daemon="$(/usr/bin/playhouse-cli status | json_field processID)"
task="$(/usr/bin/playhouse-cli task create --title "$title" --prompt 'Fusion package smoke test' --root "$repo" | json_field id)"
[[ "$task" =~ ^[0-9A-Fa-f-]{36}$ ]]

cat > "$work/check-window.py" <<'PY'
import sys
import time
import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib

pid, task_id, title = int(sys.argv[1]), sys.argv[2].upper(), sys.argv[3]
Atspi.init()
while True:
    try:
        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(index)
            if app.get_process_id() != pid:
                continue
            for child_index in range(app.get_child_count()):
                window = app.get_child_at_index(child_index)
                state = window.get_state_set()
                if window.get_name() == "Playhouse" and state.contains(Atspi.StateType.SHOWING):
                    pending = [window]
                    while pending:
                        node = pending.pop()
                        identifier = node.get_accessible_id()
                        if identifier == f"task-card-{task_id}" and node.get_name() == title:
                            print("The installed Playhouse window shows the persisted task on Wayland.")
                            sys.exit(0)
                        pending.extend(node.get_child_at_index(i) for i in range(node.get_child_count()))
    except GLib.Error:
        pass
    time.sleep(0.2)
PY

launch_and_verify() {
  /usr/bin/playhouse >>"$work/wayland.log" 2>&1 &
  app=$!
  timeout 20s python3 "$work/check-window.py" "$app" "$task" "$title"
}
launch_and_verify
kill "$app"
wait "$app" || true
app=
/usr/bin/playhouse-cli daemon shutdown >/dev/null
second_daemon="$(/usr/bin/playhouse-cli status | json_field processID)"
test "$first_daemon" != "$second_daemon"
test "$(/usr/bin/playhouse-cli task get "$task" | json_field title)" = "$title"
launch_and_verify

poll() {
  local deadline=$((SECONDS + $1))
  shift
  while ! "$@"; do
    if (( SECONDS >= deadline )); then
      printf 'Timed out waiting for %s.\n' "$*" >&2
      return 1
    fi
    sleep 1
  done
}
enabled_timer() {
  systemctl --user is-enabled --quiet playhouse-scheduler.timer &&
    systemctl --user is-active --quiet playhouse-scheduler.timer
}
disabled_timer() {
  ! systemctl --user is-enabled --quiet playhouse-scheduler.timer &&
    ! systemctl --user is-active --quiet playhouse-scheduler.timer
}
timer_fired() {
  local current
  current="$(systemctl --user show playhouse-scheduler.service --property=ExecMainStartTimestampMonotonic --value)"
  [[ "$current" =~ ^[0-9]+$ && "$current" -gt "$last_tick" ]] &&
    [[ "$(systemctl --user show playhouse-scheduler.service --property=Result --value)" == success ]] &&
    [[ "$(systemctl --user show playhouse-scheduler.service --property=ExecMainCode --value)" == 1 ]] &&
    [[ "$(systemctl --user show playhouse-scheduler.service --property=ExecMainStatus --value)" == 0 ]]
}

mkdir -p "$timer_config_dir"
test ! -e "$timer_config"
timer_configured=true
printf '[Service]\nEnvironment=XDG_DATA_HOME=%s PLAYHOUSE_BRIDGE_SERVICE_NAME=%s\n' \
  "$XDG_DATA_HOME" "$PLAYHOUSE_BRIDGE_SERVICE_NAME" >"$timer_config"
systemctl --user daemon-reload
last_tick="$(systemctl --user show playhouse-scheduler.service --property=ExecMainStartTimestampMonotonic --value)"
[[ "$last_tick" =~ ^[0-9]+$ ]]
future="$(date -u -d '+5 minutes' '+%Y-%m-%dT%H:%M:%SZ')"
kill "$app"
wait "$app" || true
app=
alternate_used=true
alternate="$(alternate_cli task create --title 'Alternate scheduler store' --prompt 'Do not change the desktop timer' --root "$repo" | json_field id)"
alternate_cli schedule set "$alternate" --prompt 'Stay in the alternate store' --once "$future" >/dev/null
disabled_timer
/usr/bin/playhouse-cli schedule set "$task" --prompt 'Verify background scheduling' --once "$future" >/dev/null
poll 15 enabled_timer
printf 'The installed CLI enabled its systemd timer with the desktop closed.\n'
alternate_cli schedule clear "$alternate" >/dev/null
enabled_timer
printf 'An alternate XDG store changed neither state of the installed timer.\n'
poll 85 timer_fired
printf 'The installed timer ran schedule tick while the Playhouse window was closed.\n'
launch_and_verify
/usr/bin/playhouse-cli schedule clear "$task" >/dev/null
poll 15 disabled_timer
printf 'Removing the last schedule disabled the installed timer.\n'
GUEST
