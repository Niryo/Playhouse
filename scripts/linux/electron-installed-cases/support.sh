# Helpers the Electron installed-package cases share: the counterparts of installed-cases/support.sh
# for the playhouse-electron package, whose window is driven over its debugging port
# (electron-window.mjs) where the GTK cases use accessibility. scripts/linux/test-electron-update-
# installation.sh sources a case after its baseline (0.1.10 installed and open on one task, its first
# check finding only a release for a newer Ubuntu); a case sources this file first. It is not a case.
#
# From the runner: work, app, cli, port, profile, updates, latest, service, socket, first_app, task,
# title, and poll, result_field, record_field, desktop_pid, installed_version, new_desktop,
# select_offer, window, read_is, card_shows, expect_phase, has_record.

lib=/usr/lib/playhouse-electron
bin="$lib/resources/bin"
# The package's data folder (PLAYHOUSE_DATA_DIRECTORY) and its XDG_DATA_HOME (electron/profile.mjs).
data="$profile/playhouse"
xdg_data="$profile"
task_id="task-card-$task"
notes='Local Playhouse signed-update fixture.'

# A field of the update status, as Python prints it (None when absent).
update_field() {
  "$cli" update status | python3 -c 'import json,sys; d=[json.loads(l) for l in sys.stdin if l.strip()][-1]; assert d["ok"],d; print(d["result"].get(sys.argv[1]))' "$1"
}
status_json() { "$cli" update status | python3 -c 'import json,sys; print(json.dumps([json.loads(l) for l in sys.stdin if l.strip()][-1]["result"]))'; }
# Asserts a Python expression over the update status bound to `s`.
assert_status() {
  status_json | python3 -c '
import json,sys
s=json.load(sys.stdin)
assert eval(sys.argv[1]),(sys.argv[1],s)' "$1"
}
# Runs a CLI expecting it to fail with an error code: expect_cli_error CODE [--with EXECUTABLE] ARGS...
expect_cli_error() {
  local code="$1" output executable="$cli"
  shift
  if [[ "$1" == --with ]]; then executable="$2"; shift 2; fi
  if output="$("$executable" "$@")"; then printf 'Expected %s from %s: %s\n' "$code" "$*" "$output" >&2; return 1; fi
  python3 -c 'import json,sys; e=[json.loads(l) for l in sys.argv[2].splitlines() if l.strip()][-1]["error"]; assert e["code"]==sys.argv[1],e' "$code" "$output"
}
task_field() { "$cli" task get "$1" | result_field "$2"; }

# The window, by data-testid (electron-window.mjs); a failed read's error goes to window.log.
ui_describe() { window describe "$1" 2>>"$work/window.log"; }
ui_text() { window read "$1" 2>>"$work/window.log"; }
ui_activate() { window click "$@" 2>>"$work/window.log"; }
ui_absent() { window absent "$1" "${2:-10}" 2>>"$work/window.log"; }
ui_has() { local found; found="$(ui_describe "$1")" && [[ -n "$found" && "$found" != null ]]; }
ui_text_is() { [[ "$(ui_text "$1")" == "$2" ]]; }
# The control's tooltip (its title attribute, the atoms' help) contains the text.
ui_help_contains() {
  ui_describe "$1" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d and sys.argv[1] in (d["help"] or ""),d' "$2"
}
expect_waiting_reason() { ui_text_is update-waiting "$1"; }
# The window, and the element that shows the state, as screenshots.
capture_state() {
  local name="$1" identifier="$2"
  window capture "$work/screenshots/$name.png" 2>>"$work/window.log"
  window capture "$work/screenshots/$name-detail.png" "$identifier" 2>>"$work/window.log"
}

# Quits the window and opens the installed app again with extra environment (NAME=value ...),
# updating first_app to the new window once it has published itself.
relaunch_desktop() {
  local old="$first_app"
  kill "$old"
  poll 15 bash -c '! kill -0 "$1" 2>/dev/null' _ "$old"
  # A daemon keeps the provider clients it made first; with provider fixtures, start a new one.
  if [[ -n "${RESTART_DAEMON_ON_RELAUNCH:-}" ]]; then "$cli" daemon shutdown >/dev/null; fi
  env "$@" "$app" --remote-debugging-port="$port" >>"$work/electron.log" 2>&1 &
  first_app=$!
  poll 30 new_desktop "$old"
  test "$(desktop_pid)" = "$first_app"
  poll 30 card_shows "$task" "$title"
}
# The window that the installer reopened becomes the one the case drives.
adopt_reopened_desktop() {
  poll "${2:-30}" new_desktop "$1"
  first_app="$(desktop_pid)"
  poll 30 card_shows "$task" "$title"
}
installed_versions_are() {
  [[ "$(installed_version)" == "$1" ]]
  [[ "$("$cli" version | result_field version)" == "$1" ]]
  [[ "$("$bin/playhouse-daemon" --version | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')" == "$1" ]]
  grep -q "\"version\" *: *\"$1\"" "$lib/release.json"
}
# The installed app, command-line tool and daemon, by content.
installed_hash() { sha256sum "$lib/playhouse-electron" "$bin/playhouse-cli" "$bin/playhouse-daemon"; }
# Nothing staged for a version: neither its signed manifest nor its archive, nor a half-written one.
nothing_staged() {
  test ! -e "$updates/packages/$1.deb" && test ! -e "$updates/packages/$1.json"
  [[ -z "$(find "$updates/packages" -maxdepth 1 -name '*-*-*-*-*.deb' -print -quit 2>/dev/null)" ]]
}
record_json() { cat "$updates/last-install.json"; }
launched_install_field() {
  "$cli" update launched | python3 -c '
import json,sys
record=[json.loads(l) for l in sys.stdin if l.strip()][-1]["result"].get("lastInstall")
print(None if record is None else record.get(sys.argv[1]))' "$1"
}
installer_is_authorizing() {
  pgrep -U "$(id -u)" -f "^/usr/bin/pkexec --disable-internal-agent $bin/playhouse-package-installer " >/dev/null
}
# The processes of the container, for a failure's diagnosis.
record_processes() { ps -eo pid,ppid,pgid,sid,stat,lstart,args >"$work/processes-$1.log" 2>&1 || true; }
# The installer reopened the installed app on the same data folder and bridge service. Chromium
# writes its process title over the environment block of every Electron process, so the GTK case's
# reading of the window's environment has no Electron counterpart; the window proves both instead:
# it registered itself (update.launched) with the daemon of this data folder, which wrote its process
# to Updates/desktop.json, and it shows this data folder's task (adopt_reopened_desktop checks both),
# and the daemon on the package's fixed service is the new version.
reopened_on_same_profile() {
  [[ "$(readlink -f "/proc/$first_app/exe")" == "$lib/playhouse-electron" ]]
  [[ "$(desktop_pid)" == "$first_app" ]]
  card_shows "$task" "$title"
  [[ "$("$cli" daemon info | result_field appVersion)" == "$(installed_version)" ]]
}

# The process ({"pid", "startTime"}) of the newest live agent manifest of a kind (claude, codex)
# that the package's daemon wrote, or null; as LinuxUISupportRestart's agentManifest.
agent_process() {
  python3 - "$xdg_data/playhouse" "$1" "$service" <<'PY'
import json,os,sys
from pathlib import Path
data,kind,service=Path(sys.argv[1]),sys.argv[2],sys.argv[3]
def alive(process):
    try:
        pid,start=int(process["pid"]),int(process["startTime"])
        line=Path(f"/proc/{pid}/stat").read_text()
    except Exception:
        return False
    fields=line[line.rindex(")")+1:].split()
    hertz=os.sysconf("SC_CLK_TCK")
    ticks=int(fields[19])
    return fields[0]!="Z" and (ticks//hertz)*1_000_000+(ticks%hertz)*1_000_000//hertz==start
paths={"codex":sorted((data/"codex-runs").glob("[!.]*.json")),
       "claude":[folder/"run.json" for folder in sorted((data/"provider-runs").glob("*"))]}[kind]
manifests=[]
for path in paths:
    try: manifests.append(json.loads(path.read_text()))
    except Exception: pass
manifests=[m for m in manifests if m.get("serviceName")==service]
manifests.sort(key=lambda m:(alive(m.get("process") or {}),m.get("createdAt") or 0))
print(json.dumps(manifests[-1].get("process") if manifests else None,sort_keys=True))
PY
}
agent_alive() {
  python3 -c '
import json,os,sys
from pathlib import Path
process=json.loads(sys.argv[1]); pid,start=int(process["pid"]),int(process["startTime"])
line=Path(f"/proc/{pid}/stat").read_text(); fields=line[line.rindex(")")+1:].split(); hertz=os.sysconf("SC_CLK_TCK"); ticks=int(fields[19])
sys.exit(not (fields[0]!="Z" and (ticks//hertz)*1_000_000+(ticks%hertz)*1_000_000//hertz==start))' "$1"
}
history_count() {
  "$cli" conversation history "$1" | python3 -c '
import json,sys
messages=[json.loads(l) for l in sys.stdin if l.strip()][-1]["result"]["messages"]
print("\n".join(m.get("text") or "" for m in messages).count(sys.argv[1]))' "$2"
}
active_turns() {
  "$cli" conversation runtime | python3 -c 'import json,sys; print(len([json.loads(l) for l in sys.stdin if l.strip()][-1]["result"].get("activeThreadIDs") or []))'
}
# Opens a task's conversation from the board (its card, near the title, as openTask clicks it),
# replaces its composer's text by typing and goes back.
type_in_composer() {
  ui_activate "$1" 16 12
  poll 40 ui_has task-view-title || { window capture "$work/screenshots/open-task-failed.png" 2>>"$work/window.log"; return 1; }
  poll 15 ui_has message-composer
  window type message-composer "$2" 2>>"$work/window.log"
  ui_activate back-to-board-button
  poll 15 ui_has "$1"
}

# The daemon's diagnostics log (PlayhouseDiagnostics.logURL: Foundation's library folder on Linux).
diagnostics_file() {
  find "$profile" "$HOME" "$TMPDIR" -name Diagnostics.jsonl -type f 2>/dev/null | head -n 1 | grep .
}
