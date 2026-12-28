#!/usr/bin/env bash
set -euo pipefail
architecture="$(dpkg --print-architecture)"
work="$1"
[[ "$work" =~ ^/var/tmp/playhouse-fusion-update\.[A-Za-z0-9]+$ ]]
platform="${2:-fusion}"
test_case="${3:-}"
[[ "$(uname -m)" == aarch64 || "${PLAYHOUSE_AMD64_FIXTURE:-}:$(uname -m)" == 1:x86_64 && -f /run/.containerenv ]]
case "$platform" in
  fusion) [[ "$(systemd-detect-virt --vm)" == vmware ]] ;;
  docker) [[ -f /.dockerenv || -f /run/.containerenv ]] ;;
  *) exit 2 ;;
esac
if pgrep -u "$(id -u)" -x playhouse >/dev/null; then
  printf 'Close Playhouse in the dedicated verification guest before installing.\n' >&2
  exit 1
fi
app=/usr/bin/playhouse
cli=/usr/bin/playhouse-cli
updates="$work/data/playhouse/Updates"
ca="/usr/local/share/ca-certificates/playhouse-fixture-${work##*.}.crt"
rule="/etc/polkit-1/rules.d/50-playhouse-fixture-${work##*.}.rules"
export XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config"
export TMPDIR="$work/temporary"
mkdir -p "$TMPDIR"
export PLAYHOUSE_BRIDGE_SERVICE_NAME="com.playhouse.app.update.${work##*.}"
export PATH="$work:$PATH"
export GTK_A11Y=atspi GSK_RENDERER=cairo
if [[ "$platform" == fusion ]]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
  WAYLAND_DISPLAY="$(systemctl --user show-environment | sed -n 's/^WAYLAND_DISPLAY=//p')"
  export WAYLAND_DISPLAY GDK_BACKEND=wayland
  test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
  loginctl list-sessions --no-legend | awk -v user="$USER" '$3 == user { print $1 }' |
    while read -r session; do
      if [[ "$(loginctl show-session "$session" -p Active --value)" == yes ]] &&
         [[ "$(loginctl show-session "$session" -p Type --value)" == wayland ]]; then
        touch "$work/active-wayland"
      fi
    done
  test -f "$work/active-wayland"
else
  export GDK_BACKEND=x11
  export XDG_RUNTIME_DIR="$work/runtime"
  mkdir -m 700 "$XDG_RUNTIME_DIR"
fi
mkdir -m 700 "$work/socket"
export PLAYHOUSE_BRIDGE_SOCKET_PATH="$work/socket/playhouse.sock"

installed_version() { dpkg-query -W -f='${Version}' playhouse; }
result_field() {
  python3 -c 'import json,sys; data=[json.loads(line) for line in sys.stdin if line.strip()][-1]; assert data["ok"],data; print(data["result"][sys.argv[1]])' "$1"
}
record_field() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$updates/last-install.json" "$1"
}
desktop_pid() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["processID"])' "$updates/desktop.json"
}
poll() {
  local seconds="$1"
  shift
  local deadline=$((SECONDS + seconds))
  while ! "$@"; do
    (( SECONDS < deadline )) || { printf 'Timed out waiting for %s\n' "$*" >&2; return 1; }
    sleep 0.4
  done
}
select_offer() { cp "$work/public/releases/download/v$1/playhouse-linux-release.json" "$latest"; }
capture_state() {
  [[ "$platform" == docker ]] || return 0
  local pid="$1" name="$2" identifier="$3"
  mkdir -p "$work/screenshots"
  python3 "$work/accessible-window.py" "$pid" --capture "$work/screenshots/$name.png"
  python3 "$work/accessible-window.py" "$pid" --id "$identifier" --capture "$work/screenshots/$name-detail.png"
}
expect_phase() { [[ "$("$cli" update status | result_field phase)" == "$1" ]]; }
expect_waiting_reason() {
  [[ "$(python3 "$work/accessible-window.py" "$first_app" --id update-waiting --read-visible)" == "$1" ]]
}
has_record() { [[ -s "$updates/last-install.json" ]] && [[ "$(record_field status)" == "$1" ]]; }
new_desktop() { [[ -s "$updates/desktop.json" ]] && [[ "$(desktop_pid)" != "$1" ]]; }
cleanup() {
  local status=$?
  trap - EXIT
  set +e
  if [[ -n "${lock_holder:-}" ]]; then
    exec 7>&-
    wait "$lock_holder" || true
  fi
  if [[ -n "${stopped_desktop:-}" ]]; then kill -CONT "$stopped_desktop" 2>/dev/null || true; fi
  if [[ -s "$updates/desktop.json" ]]; then
    pid="$(desktop_pid)"
    if [[ "$(readlink -f "/proc/$pid/exe")" == /usr/lib/playhouse/playhouse ]]; then
      kill "$pid"
    fi
  fi
  if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; fi
  rm -f -- "$work/claude.agent-hold"
  "$cli" daemon shutdown >/dev/null 2>&1 || true
  sudo -n rm -f -- "$rule" || status=1
  if [[ "${ca_installed:-}" == yes ]]; then
    sudo -n rm -f -- "$ca" || status=1
    sudo -n update-ca-certificates >/dev/null 2>&1 || status=1
  fi
  if [[ "${fixture_install_attempted:-}" == yes ]]; then
    sudo -n apt-get install --yes --allow-downgrades --reinstall --no-install-recommends "$previous_package" || status=1
  fi
  exit "$status"
}
# This policy only substitutes the administrator's approval on the dedicated
# disposable guest. pkexec and the complete signed apt transaction still run.
python3 - "$(id -un)" "$work/package-authorization.rules" <<'POLKIT'
import json
from pathlib import Path
import sys

Path(sys.argv[2]).write_text("""
polkit.addRule(function(action, subject) {
    if (action.id === 'com.playhouse.app.update' && subject.user === %s &&
        action.lookup('program') === '/usr/lib/playhouse/playhouse-package-installer') {
        polkit.spawn(['/usr/bin/sleep', '4']);
        return polkit.Result.YES;
    }
});
""" % json.dumps(sys.argv[1]))
POLKIT
previous_package="$work/prior.deb"
[[ "$(dpkg-deb -f "$previous_package" Package)" == playhouse ]]
[[ "$(dpkg-deb -f "$previous_package" Architecture)" == "$architecture" ]]
[[ "$(dpkg-deb -f "$previous_package" Version)" == "$(installed_version)" ]]
trap cleanup EXIT
sudo -n install -m 644 "$work/package-authorization.rules" "$rule"
sudo -n install -m 644 "$work/server-cert.pem" "$ca"
ca_installed=yes
sudo -n update-ca-certificates >/dev/null
python3 "$work/serve-packages.py" >"$work/server.log" 2>&1 &
server=$!
latest="$work/public/releases/latest/download/playhouse-linux-release.json"
mkdir -p "$(dirname "$latest")"
cp "$work/public/incompatible-linux-release.json" "$latest"
poll 15 python3 -c 'from urllib.request import urlopen; urlopen("https://127.0.0.1:18443/releases/latest/download/playhouse-linux-release.json", timeout=3).close()'

printf 'Linux updater 1/4: install fixture baseline and open the task\n'
fixture_install_attempted=yes
sudo -n apt-get install --yes --reinstall --allow-downgrades --no-install-recommends \
  "$work/public/releases/download/v0.1.10/playhouse_0.1.10_${architecture}.deb"
[[ "$(installed_version)" == 0.1.10 ]]
git init -q -b main "$work/repository"
git -C "$work/repository" -c user.name=Playhouse -c user.email=fixture@example.invalid \
  commit --allow-empty -qm 'Update fixture baseline'
title='Wayland updater task persists'
task="$("$cli" task create --title "$title" --prompt 'Wayland update' --root "$work/repository" | result_field id)"
task_id="task-card-$(printf '%s' "$task" | tr '[:lower:]' '[:upper:]')"
old_daemon="$("$cli" status | result_field processID)"
"$app" >"$work/wayland.log" 2>&1 &
first_app=$!
test "$(python3 "$work/accessible-window.py" "$first_app" --id "$task_id" --read-visible)" = "$title"
poll 10 test -s "$updates/desktop.json"
[[ "$("$cli" update check | result_field phase)" == upToDate ]]
test "$(python3 "$work/accessible-window.py" "$first_app" --id update-check-now --read-visible)" = 'Check for Updates'

if [[ -n "$test_case" ]]; then
  [[ "$test_case" =~ ^test_[a-zA-Z0-9_]+$ ]]
  cases_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/installed-cases" && pwd)"
  printf 'Linux installed 1/1: %s\n' "$test_case"
  source "$cases_directory/$test_case.sh"
  exit 0
fi

mkdir -p "$work/public/api/releases"
cat >"$work/public/api/releases/latest.json" <<'JSON'
{"assets":[{"name":"playhouse-linux-release.json","browser_download_url":"https://127.0.0.1:18443/releases/download/v0.1.11/playhouse-linux-release.json"}]}
JSON
rm -- "$latest"
python3 "$work/accessible-window.py" "$first_app" --id update-check-now --activate
test "$(python3 "$work/accessible-window.py" "$first_app" --id update-action --read-visible)" = 'Update to 0.1.11'
select_offer 0.1.11
capture_state "$first_app" offer update-action

touch "$work/slow-downloads"
python3 "$work/accessible-window.py" "$first_app" --id update-action --activate
poll 15 expect_phase downloading
progress_started() {
  local progress
  progress="$("$cli" update status | result_field progress)" || return
  python3 -c 'import sys; sys.exit(not 0 < float(sys.argv[1]) < 1)' "$progress"
}
poll 20 progress_started
visible_progress() {
  python3 "$work/accessible-window.py" "$first_app" --id update-progress --read-visible |
    python3 -c 'import re,sys; sys.exit(re.search(r"\b[1-9][0-9]?%",sys.stdin.read()) is None)'
}
poll 20 visible_progress
capture_state "$first_app" downloading update-progress
if "$cli" update download >"$work/busy.json"; then exit 1; fi
python3 -c 'import json,sys; assert json.load(sys.stdin)["error"]["code"] == "update_busy"' <"$work/busy.json"
python3 "$work/accessible-window.py" "$first_app" --id update-cancel-download --activate
poll 20 expect_phase available
test ! -e "$updates/packages/0.1.11.deb"
rm -- "$work/slow-downloads"

plugin="$XDG_DATA_HOME/playhouse/plugins/update-activity"
mkdir -p "$plugin"
cat >"$plugin/plugin.json" <<'JSON'
{"id":"update-activity","name":"Update Activity","icon":"puzzlepiece.extension","placement":"composerActions","presentation":"headless","events":["agent.finished"]}
JSON
printf '%s\n' 'Playhouse.service.on("agent.finished", function (event) { return Playhouse.setState("finished", { runID: event.runID, status: event.status }); });' >"$plugin/index.js"
touch "$work/claude.agent-hold"
agent_run="$("$cli" agent run --plugin update-activity --prompt 'Hold this plugin run through update authorization.' | result_field runID)"
poll 15 test -s "$work/claude.agent-runs"

"$cli" task draft "$task" --text 'Hold update while text is still being written.' >/dev/null

printf 'Linux updater 2/4: wait for draft and detached plugin, then authorize\n'
python3 "$work/accessible-window.py" "$first_app" --id update-action --activate
poll 45 expect_phase waiting
poll 15 expect_waiting_reason 'Waiting for running plugin agents and unsent drafts'
capture_state "$first_app" wait-for-draft update-waiting
[[ "$(installed_version)" == 0.1.10 ]]
[[ "$("$cli" update status | result_field unsentDrafts)" == 1 ]]
"$cli" task draft "$task" --text '' >/dev/null
installer_is_authorizing() {
  pgrep -U "$(id -u)" -f '^/usr/bin/pkexec --disable-internal-agent /usr/lib/playhouse/playhouse-package-installer ' >/dev/null
}
poll 15 expect_waiting_reason 'Waiting for running plugin agents'
capture_state "$first_app" wait-for-plugin update-waiting
for (( check=0; check<8; check++ )); do
  if installer_is_authorizing; then
    printf '%s\n' 'Authorization launched while a plugin agent was running.' >&2
    exit 1
  fi
  expect_phase waiting
  sleep 0.4
done
status="$("$cli" update status)"
[[ "$(result_field unsentDrafts <<<"$status")" == 0 ]]
[[ "$(result_field activePluginRuns <<<"$status")" == 1 ]]
[[ "$(installed_version)" == 0.1.10 && "$(desktop_pid)" == "$first_app" ]]
[[ "$("$cli" status | result_field processID)" == "$old_daemon" ]]
agent_is_running() {
  "$cli" agent runs | python3 -c '
import json, sys
sys.exit(not any(run["runID"] == sys.argv[1] and run["running"]
                 for run in json.load(sys.stdin)["result"]["runs"]))
' "$agent_run"
}
agent_is_running
"$cli" task draft "$task" --text 'Hold the retry until the plugin has finished.' >/dev/null
rm -- "$work/claude.agent-hold"
agent_has_finished() {
  "$cli" plugin state --id update-activity | python3 -c '
import json, sys
sys.exit(json.load(sys.stdin)["result"]["state"].get("finished") !=
         {"runID": sys.argv[1], "status": "done"})
' "$agent_run"
}
poll 15 agent_has_finished
[[ "$("$cli" update status | result_field unsentDrafts)" == 1 ]]
"$cli" task draft "$task" --text '' >/dev/null
poll 20 pgrep -U "$(id -u)" -f '^/usr/bin/pkexec --disable-internal-agent /usr/lib/playhouse/playhouse-package-installer '
"$cli" task draft "$task" --text 'Started writing while authorization was pending.' >/dev/null
poll 25 expect_phase waiting
[[ "$(installed_version)" == 0.1.10 ]]
test "$(desktop_pid)" = "$first_app"
[[ "$("$cli" update status | result_field unsentDrafts)" == 1 ]]
mkfifo "$work/release-spawn-lock"
python3 "$work/task-operation-lock.py" "$PLAYHOUSE_BRIDGE_SOCKET_PATH.spawn.lock" \
  <"$work/release-spawn-lock" >"$work/spawn-lock.log" &
lock_holder=$!
exec 7>"$work/release-spawn-lock"
poll 5 grep -qx locked "$work/spawn-lock.log"
"$cli" task draft "$task" --text '' >/dev/null
poll 25 has_record failed
[[ "$(installed_version)" == 0.1.10 ]]
test "$(desktop_pid)" = "$first_app"
exec 7>&-
wait "$lock_holder"
lock_holder=
poll 15 expect_phase ready
"$cli" task draft "$task" --text 'Accepted after a timed-out restart.' >/dev/null
[[ "$("$cli" task get "$task" | result_field hasUnsentDraft)" == True ]]
python3 "$work/accessible-window.py" "$first_app" --id update-install --activate
poll 20 expect_phase waiting
"$cli" task draft "$task" --text '' >/dev/null
poll 20 pgrep -U "$(id -u)" -f '^/usr/bin/pkexec --disable-internal-agent /usr/lib/playhouse/playhouse-package-installer '
stopped_desktop="$first_app"
kill -STOP "$stopped_desktop"
poll 25 has_record failed
[[ "$(record_field message)" == 'Playhouse did not quit before the restart deadline.' ]]
[[ "$(installed_version)" == 0.1.10 ]]
poll 15 new_desktop "$first_app"
stopped_desktop=
first_app="$(desktop_pid)"
test "$(python3 "$work/accessible-window.py" "$first_app" --id "$task_id" --read-visible)" = "$title"
poll 15 expect_phase ready

"$cli" task draft "$task" --text 'Hold the healthy restart until the test clears the draft.' >/dev/null
python3 "$work/accessible-window.py" "$first_app" --id update-install --activate
poll 20 expect_phase waiting
"$cli" task draft "$task" --text '' >/dev/null
poll 20 pgrep -U "$(id -u)" -f '^/usr/bin/pkexec --disable-internal-agent /usr/lib/playhouse/playhouse-package-installer '
stopped_desktop="$first_app"
kill -STOP "$stopped_desktop"
work_is_refused() {
  "$cli" task get "$task" >"$work/restart-admission.json" || true
  python3 -c 'import json,sys; sys.exit(json.load(sys.stdin).get("error",{}).get("code") != "update_busy")' <"$work/restart-admission.json"
}
poll 14 work_is_refused
if "$cli" task draft "$task" --text 'Draft attempted during the idle restart.' >"$work/blocked-draft.json"; then exit 1; fi
python3 -c 'import json,sys; assert json.load(sys.stdin)["error"]["code"] == "update_busy"' <"$work/blocked-draft.json"
kill -CONT "$stopped_desktop"
stopped_desktop=
poll 90 has_record installed
[[ "$(installed_version)" == 0.1.11 ]]
poll 12 new_desktop "$first_app"
after_update="$(desktop_pid)"
[[ "$("$cli" status | result_field processID)" != "$old_daemon" ]]
[[ "$("$cli" task get "$task" | result_field hasUnsentDraft)" == False ]]
[[ "$("$cli" version | result_field version)" == 0.1.11 ]]
[[ "$(/usr/bin/playhouse-daemon --version | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')" == 0.1.11 ]]
test "$(python3 "$work/accessible-window.py" "$after_update" --id "$task_id" --read-visible)" = "$title"
test "$(python3 "$work/accessible-window.py" "$after_update" --id update-notice --read-visible)" = 'Playhouse 0.1.11 was installed.'
capture_state "$after_update" installed update-notice
python3 "$work/accessible-window.py" "$after_update" --id update-notice --activate
test "$(python3 "$work/accessible-window.py" "$after_update" --id update-release-notes-body --read-visible)" = 'Local Playhouse signed-update fixture.'
capture_state "$after_update" release-notes update-release-notes-body
python3 "$work/accessible-window.py" "$after_update" --id update-close-notes --activate
python3 "$work/accessible-window.py" "$after_update" --id update-notice --wait-absent

printf 'Linux updater 3/4: verify signed candidate that cannot launch and roll back\n'
select_offer 0.1.12
[[ "$("$cli" update check | result_field phase)" == available ]]
python3 "$work/accessible-window.py" "$after_update" --id update-check-now --activate
test "$(python3 "$work/accessible-window.py" "$after_update" --id update-action --read-visible)" = 'Update to 0.1.12'
python3 "$work/accessible-window.py" "$after_update" --id update-action --activate
poll 100 has_record rolledBack
[[ "$(installed_version)" == 0.1.11 ]]
[[ "$("$cli" version | result_field version)" == 0.1.11 ]]
poll 12 new_desktop "$after_update"
after_rollback="$(desktop_pid)"
test "$(python3 "$work/accessible-window.py" "$after_rollback" --id "$task_id" --read-visible)" = "$title"
test "$(python3 "$work/accessible-window.py" "$after_rollback" --id update-notice --read-visible)" = "Update didn't install"
capture_state "$after_rollback" rollback update-notice
test ! -e "$updates/packages/0.1.12.deb"
[[ "$("$cli" update status | result_field phase)" == available ]]
python3 "$work/accessible-window.py" "$after_rollback" --id update-notice --activate
python3 "$work/accessible-window.py" "$after_rollback" --id update-notice --wait-absent
test "$(python3 "$work/accessible-window.py" "$after_rollback" --id update-action --read-visible)" = 'Update to 0.1.12'
test "$("$cli" task get "$task" | result_field title)" = "$title"
printf 'Linux updater 4/4: task persisted and previous package restored\n'
