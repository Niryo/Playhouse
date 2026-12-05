# Helpers the installed-package cases share. scripts/linux/test-update-installation.sh sources a
# case after its baseline (Playhouse 0.1.10 installed and open on one task, its first check finding
# only an incompatible release); a case sources this file first. It is not a case itself: the
# contract checker reads only test_*.sh here.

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
# Runs the CLI expecting it to fail with an error code.
expect_cli_error() {
  local code="$1" output
  shift
  if output="$("$cli" "$@")"; then printf 'Expected %s from %s: %s\n' "$code" "$*" "$output" >&2; return 1; fi
  python3 -c 'import json,sys; e=json.loads(sys.argv[2])["error"]; assert e["code"]==sys.argv[1],e' "$code" "$output"
}
# One control's accessible description (id, name, value, help, text, bounds, enabled), or null.
ui_describe() { python3 "$work/accessible-window.py" "$first_app" --id "$1"; }
ui_text() { python3 "$work/accessible-window.py" "$first_app" --id "$1" --read-visible; }
ui_activate() { python3 "$work/accessible-window.py" "$first_app" --id "$1" --activate; }
ui_absent() { python3 "$work/accessible-window.py" "$first_app" --id "$1" --wait-absent; }
ui_has() { [[ "$(ui_describe "$1")" != null ]]; }
ui_help_contains() {
  ui_describe "$1" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d and sys.argv[1] in (d["help"] or ""),d' "$2"
}
ui_text_is() { [[ "$(ui_text "$1" 2>/dev/null)" == "$2" ]]; }
# Clicks a control at its centre, as a person does (accessibility activation can't focus a field).
ui_click() {
  local bounds
  bounds="$(ui_describe "$1" | python3 -c 'import json,sys; d=json.load(sys.stdin); x,y,w,h=d["bounds"]; print(x+w//2, y+h//2)')"
  # shellcheck disable=SC2086
  xdotool mousemove --sync $bounds click 1
}
# Replaces the text of a text control by typing, as `replaceText(in:with:)` does in the GTK suite.
ui_replace_text() {
  ui_click "$1"
  xdotool key --clearmodifiers ctrl+a
  if [[ -z "$2" ]]; then xdotool key --clearmodifiers BackSpace; else xdotool type --clearmodifiers --delay 12 "$2"; fi
}
task_field() { "$cli" task get "$1" | result_field "$2"; }

# Quits the window and opens the installed app again with extra environment (NAME=value ...),
# updating first_app to the new window once it has published itself.
relaunch_desktop() {
  local old="$first_app"
  kill "$old"
  poll 15 bash -c '! kill -0 "$1" 2>/dev/null' _ "$old"
  # A daemon keeps the provider clients it made first; with provider fixtures, start a new one.
  if [[ -n "${RESTART_DAEMON_ON_RELAUNCH:-}" ]]; then "$cli" daemon shutdown >/dev/null; fi
  env "$@" "$app" >>"$work/wayland.log" 2>&1 &
  first_app=$!
  poll 20 new_desktop "$old"
  test "$(desktop_pid)" = "$first_app"
  test "$(ui_text "$task_id")" = "$title"
}
# The window that the installer reopened becomes the one the case drives.
adopt_reopened_desktop() {
  poll "${2:-30}" new_desktop "$1"
  first_app="$(desktop_pid)"
  test "$(ui_text "$task_id")" = "$title"
}
installed_versions_are() {
  [[ "$(installed_version)" == "$1" ]]
  [[ "$("$cli" version | result_field version)" == "$1" ]]
  [[ "$(/usr/bin/playhouse-daemon --version | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')" == "$1" ]]
  grep -q "\"version\" *: *\"$1\"" /usr/lib/playhouse/release.json
}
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

# The process ({"pid", "startTime"}) of the newest live agent manifest of a kind (claude, codex)
# that this case's daemon wrote, or null; as LinuxUISupportRestart's agentManifest.
agent_process() {
  python3 - "$XDG_DATA_HOME/playhouse" "$1" "$PLAYHOUSE_BRIDGE_SERVICE_NAME" <<'PY'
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
# Opens a task's conversation from the board, replaces its composer's text by typing and goes back.
# $1 is the task's card identifier (task-card-<ID>); as openTask, it clicks the card's title.
type_in_composer() {
  local title_id="task-title-${1#task-card-}"
  if ui_has "$title_id"; then ui_click "$title_id"; else ui_click "$1"; fi
  poll 40 ui_has task-view-title || {
    mkdir -p "$work/screenshots"; python3 "$work/accessible-window.py" "$first_app" --capture "$work/screenshots/open-task-failed.png"
    ui_describe "$title_id" >&2; ui_describe "$1" >&2; xdotool getmouselocation >&2; exit 1
  }
  poll 15 ui_has message-composer
  ui_replace_text message-composer "$2"
  ui_click back-to-board-button
  poll 15 ui_has "$1"
}

# The daemon's diagnostics log (PlayhouseDiagnostics.logURL: Foundation's library folder on Linux).
diagnostics_file() {
  find "$HOME" "$XDG_DATA_HOME" "$TMPDIR" -name Diagnostics.jsonl -type f 2>/dev/null | head -n 1 | grep .
}
