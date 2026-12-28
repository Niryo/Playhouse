#!/usr/bin/env bash
# The installed playhouse-electron package updating itself in a disposable arm64 container
# (scripts/test-linux-electron-update-docker.sh): the Electron window's update button offers,
# downloads and installs a signed release through the package installer, which quits the window,
# installs with APT and reopens the new version on the same data; a release whose app cannot
# start is rolled back to the version that was installed. The GTK app's installed cases
# (installed-cases/, test-update-installation.sh) cover the same daemon paths with the native window.
# With a case ID it runs that installed case instead (electron-installed-cases/<id>.sh), after
# the baseline the GTK cases start from: 0.1.10 open on one task, its check finding only a
# release for a newer Ubuntu.
set -euo pipefail
architecture="$(dpkg --print-architecture)"
work="$1"
test_case="${2:-}"
[[ "$work" =~ ^/var/tmp/playhouse-electron-update\.[A-Za-z0-9]+$ ]]
[[ "$(uname -m)" == aarch64 && -f /.dockerenv || "${PLAYHOUSE_AMD64_FIXTURE:-}:$(uname -m)" == 1:x86_64 && -f /run/.containerenv ]]
app=/usr/bin/playhouse-electron
cli=/usr/bin/playhouse-electron-cli
port=9333
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" TMPDIR="$work/temporary"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$TMPDIR"
export XDG_RUNTIME_DIR="$work/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR"
# The package's fixed bridge service (/usr/bin/playhouse-electron-cli) and the socket the window
# and the CLI derive from it (electron/profile.mjs bridgeSocket); the daemon logs beside it.
service=com.playhouse.app.worktree.we1ec700000000001.bridge
socket="$XDG_RUNTIME_DIR/playhouse/$(printf '%s' "$service" | sha256sum | cut -c1-32).sock"
# The packaged app's profile (electron/profile.mjs): its data folder, and the bridge service the CLI shares with it.
profile="$XDG_CONFIG_HOME/Playhouse Electron"
updates="$profile/playhouse/Updates"
ca="/usr/local/share/ca-certificates/playhouse-electron-fixture-${work##*.}.crt"
rule="/etc/polkit-1/rules.d/50-playhouse-electron-fixture-${work##*.}.rules"
latest="$work/public/releases/latest/download/playhouse-electron-linux-release.json"
mkdir -p "$work/screenshots" "$(dirname "$latest")"

installed_version() { dpkg-query -W -f='${Version}' playhouse-electron; }
result_field() {
  python3 -c 'import json,sys; data=[json.loads(line) for line in sys.stdin if line.strip()][-1]; assert data["ok"],data; print(data["result"][sys.argv[1]])' "$1"
}
record_field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$updates/last-install.json" "$1"; }
desktop_pid() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["processID"])' "$updates/desktop.json"; }
poll() {
  local seconds="$1"
  shift
  local deadline=$((SECONDS + seconds))
  while ! "$@"; do
    (( SECONDS < deadline )) || { printf 'Timed out waiting for %s\n' "$*" >&2; return 1; }
    sleep 0.4
  done
}
window() { node "$work/electron-window.mjs" "$port" "$@"; }
# A failed read's error goes to window.log, kept with the results, so a missing element and a
# broken connection can be told apart.
read_is() { [[ "$(window read "$1" 2>>"$work/window.log")" == "$2" ]]; }
card_shows() { [[ "$(window read "task-card-$1" 2>>"$work/window.log")" == *"$2"* ]]; }
expect_phase() { [[ "$("$cli" update status | result_field phase)" == "$1" ]]; }
has_record() { [[ -s "$updates/last-install.json" ]] && [[ "$(record_field status)" == "$1" ]]; }
# The installed Electron app, recorded for the installer, other than the process given.
new_desktop() {
  [[ -s "$updates/desktop.json" ]] || return 1
  local pid
  pid="$(desktop_pid)"
  [[ "$pid" != "$1" && "$(readlink -f "/proc/$pid/exe")" == /usr/lib/playhouse-electron/playhouse-electron ]]
}
select_offer() { cp "$work/public/releases/download/v$1/playhouse-electron-linux-release.json" "$latest"; }
cleanup() {
  local status=$?
  trap - EXIT
  set +e
  if (( status != 0 )); then
    window capture "$work/screenshots/failure.png" 2>>"$work/window.log"
    ps -eo pid,ppid,pgid,sid,stat,lstart,args >"$work/processes-failure.log" 2>&1
  fi
  if [[ -s "$updates/desktop.json" ]]; then
    pid="$(desktop_pid)"
    if [[ "$(readlink -f "/proc/$pid/exe")" == /usr/lib/playhouse-electron/playhouse-electron ]]; then kill "$pid"; fi
  fi
  if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; fi
  if [[ -n "$test_case" ]] && declare -F case_cleanup >/dev/null; then case_cleanup; fi
  "$cli" daemon shutdown >/dev/null 2>&1 || true
  sudo -n rm -f -- "$rule" "$ca"
  sudo -n update-ca-certificates >/dev/null 2>&1
  exit "$status"
}
trap cleanup EXIT
# The disposable container's stand-in for the administrator's approval; pkexec and the complete
# signed APT transaction still run.
# The installed cases' approval takes four seconds, as the GTK cases' rule does.
python3 - "$(id -un)" "$work/package-authorization.rules" "${test_case:+yes}" <<'POLKIT'
import json
from pathlib import Path
import sys

delay = "        polkit.spawn(['/usr/bin/sleep', '4']);\n" if sys.argv[3] else ""
Path(sys.argv[2]).write_text("""
polkit.addRule(function(action, subject) {
    if (action.id === 'com.playhouse.electron.update' && subject.user === %s &&
        action.lookup('program') === '/usr/lib/playhouse-electron/resources/bin/playhouse-package-installer') {
%s        return polkit.Result.YES;
    }
});
""" % (json.dumps(sys.argv[1]), delay))
POLKIT
sudo -n install -m 644 "$work/package-authorization.rules" "$rule"
sudo -n install -m 644 "$work/server-cert.pem" "$ca"
sudo -n update-ca-certificates >/dev/null
if [[ -n "$test_case" ]]; then cp "$work/public/incompatible-linux-release.json" "$latest"; else select_offer 0.1.10; fi
python3 "$work/serve-packages.py" >"$work/server.log" 2>&1 &
server=$!
poll 15 python3 -c 'from urllib.request import urlopen; urlopen("https://127.0.0.1:18443/releases/latest/download/playhouse-electron-linux-release.json", timeout=3).close()'

if [[ -n "$test_case" ]]; then
  [[ "$test_case" =~ ^test_[a-zA-Z0-9_]+$ ]]
  # A failed step names its line, as the case's output otherwise ends without saying which.
  set -E
  # The provider fixtures' Claude Code is on the PATH, as a person's is (test-electron-update-in-container.sh).
  export PATH="$work:$PATH"
  trap 'printf "Failed at %s:%s: %s\n" "${BASH_SOURCE[0]##*/}" "$LINENO" "$BASH_COMMAND" >&2' ERR
  printf 'Electron Linux installed baseline: 0.1.10 open on one task, nothing compatible offered\n'
  [[ "$(installed_version)" == 0.1.10 ]]
  git init -q -b main "$work/repository"
  git -C "$work/repository" -c user.name=Playhouse -c user.email=fixture@example.invalid commit --allow-empty -qm 'Update fixture baseline'
  title='Electron updater task persists'
  # A release with no Suggestions from folder asks for one over the board, which isn't what these cases check.
  "$cli" settings set-parent "$work" >/dev/null
  task="$("$cli" task create --title "$title" --prompt 'Electron update' --root "$work/repository" | result_field id)"
  "$app" --remote-debugging-port="$port" >"$work/electron.log" 2>&1 &
  first_app=$!
  poll 30 new_desktop 0
  [[ "$(desktop_pid)" == "$first_app" ]]
  poll 30 card_shows "$task" "$title"
  [[ "$("$cli" update check | result_field phase)" == upToDate ]]
  poll 20 read_is update-check-now 'Check for Updates'
  cases_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/electron-installed-cases" && pwd)"
  printf 'Electron Linux installed 1/1: %s\n' "$test_case"
  source "$cases_directory/$test_case.sh"
  exit 0
fi

printf 'Electron Linux updater 1/4: the installed 0.1.10 package is a release that opens on its own data\n'
[[ "$(installed_version)" == 0.1.10 ]]
[[ "$("$cli" version | result_field channel)" == stable ]]
[[ "$("$cli" version | result_field version)" == 0.1.10 ]]
[[ "$("$cli" version | result_field bundlePath)" == /usr/lib/playhouse-electron ]]
"$cli" update verify-bundle --bundle /usr/lib/playhouse-electron --version 0.1.10 >/dev/null
git init -q -b main "$work/repository"
git -C "$work/repository" -c user.name=Playhouse -c user.email=fixture@example.invalid commit --allow-empty -qm 'Update fixture baseline'
title='Electron updater task persists'
# A release with no Suggestions from folder asks for one over the board, which isn't what these cases check.
"$cli" settings set-parent "$work" >/dev/null
task="$("$cli" task create --title "$title" --prompt 'Electron update' --root "$work/repository" | result_field id)"
launch_start=$(date +%s%3N)
"$app" --remote-debugging-port="$port" >"$work/electron.log" 2>&1 &
first_app=$!
poll 30 new_desktop 0
# The window registers its own main process, the one the installer quits and reopens.
[[ "$(desktop_pid)" == "$first_app" ]]
poll 30 card_shows "$task" "$title"
echo "Launch to visible persisted card (including driver connection): $(( $(date +%s%3N) - launch_start )) ms"
poll 20 expect_phase upToDate
first_desktop="$(desktop_pid)"

printf 'Electron Linux updater 2/4: the window offers the signed 0.1.11 and downloads it\n'
select_offer 0.1.11
# The window checks itself, as the native installed case does (update-check-now); a check the
# CLI makes updates the daemon, but the window rereads it only on its own checks.
window click update-check-now
poll 20 read_is update-action 'Update to 0.1.11'
[[ "$("$cli" update status | result_field phase)" == available ]]
window capture "$work/screenshots/electron-linux-offer.png"
window capture "$work/screenshots/electron-linux-offer-detail.png" update-action

printf 'Electron Linux updater 3/4: Update installs through APT and reopens 0.1.11 on the same data\n'
window click update-action
poll 90 has_record installed
[[ "$(record_field fromVersion)" == 0.1.10 && "$(record_field toVersion)" == 0.1.11 ]]
[[ "$(installed_version)" == 0.1.11 ]]
poll 15 bash -c '! kill -0 "$1" 2>/dev/null' _ "$first_desktop"
poll 30 new_desktop "$first_desktop"
second_desktop="$(desktop_pid)"
[[ "$("$cli" version | result_field version)" == 0.1.11 ]]
"$cli" update verify-bundle --bundle /usr/lib/playhouse-electron --version 0.1.11 >/dev/null
"$cli" task get "$task" | python3 -c 'import json,sys; assert json.loads(sys.stdin.read())["result"]["title"] == sys.argv[1]' "$title"
poll 20 expect_phase upToDate
grep -q 'Playhouse 0.1.11 was installed.' "$updates/last-install.json"
poll 30 card_shows "$task" "$title"
window capture "$work/screenshots/electron-linux-reopened.png"
window click update-notice
poll 20 read_is update-release-notes-body 'Local Playhouse signed-update fixture.'
window capture "$work/screenshots/electron-linux-notes.png"
window click update-close-notes

printf 'Electron Linux updater 4/4: a 0.1.12 whose app cannot start is rolled back to 0.1.11\n'
rm -f -- "$updates/last-install.json"
select_offer 0.1.12
[[ "$("$cli" update check | result_field phase)" == available ]]
[[ "$("$cli" update download | result_field phase)" == ready ]]
"$cli" update install >/dev/null
poll 90 has_record rolledBack
[[ "$(installed_version)" == 0.1.11 ]]
[[ "$(record_field toVersion)" == 0.1.12 ]]
poll 30 new_desktop "$second_desktop"
[[ "$("$cli" version | result_field version)" == 0.1.11 ]]
"$cli" update verify-bundle --bundle /usr/lib/playhouse-electron --version 0.1.11 >/dev/null
"$cli" task get "$task" | python3 -c 'import json,sys; assert json.loads(sys.stdin.read())["result"]["title"] == sys.argv[1]' "$title"
poll 30 card_shows "$task" "$title"
poll 20 read_is update-notice "Update didn't install"
window capture "$work/screenshots/electron-linux-rolled-back.png"
printf 'Electron Linux updater: 4/4 steps passed\n'
