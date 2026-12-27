# case-contract: test_update_notice_keeps_notes_from_older_installer | An update started by a version that didn't keep the release it was installing still shows its notes: when the new version reports its launch before the installer has recorded a result, it keeps the offered release, so after its launch check finds nothing newer and clears the offer and the installer then records the install, the Updated notice carries the release's notes and What's new shows them.
#
# The Electron package's counterpart of installed-cases/.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"

printf 'Older installer 1/3: the CLI checks, downloads and installs 0.1.11\n'
select_offer 0.1.11
[[ "$("$cli" update check | result_field phase)" == available ]]
offered="$(status_json)"
[[ "$("$cli" update download | result_field phase)" == ready ]]
before_app="$first_app"
[[ "$("$cli" update install | result_field started)" == True ]]
poll 90 has_record installed
held_record="$(record_json)"
adopt_reopened_desktop "$before_app"
installed_versions_are 0.1.11
# The reopened version's launch settled the install: nothing is recorded as installing any more.
install_settled() {
  python3 -c 'import json,sys; state=json.load(open(sys.argv[1])); sys.exit(not ("installing" not in state and state.get("installingSince") is None))' "$updates/state.json"
}
poll 30 install_settled || { cat "$updates/state.json" >&2; exit 1; }

printf 'Older installer 2/3: a launch before the installer recorded anything, by a version without "installing"\n'
kill "$first_app"
poll 15 bash -c '! kill -0 "$1" 2>/dev/null' _ "$first_app"
"$cli" daemon shutdown >/dev/null
rm -- "$updates/last-install.json"
# The window the installer reopened already reported its launch; recreate the state an older
# installer leaves while it is still running: installing since now, the offer still the release
# it installs, and no "installing" release.
python3 - "$updates/state.json" "$offered" <<'PY'
import json,sys
from datetime import datetime,timezone
state=json.load(open(sys.argv[1]))
assert "installing" not in state and state.get("installingSince") is None,state
state["installingSince"]=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
state["available"]=json.loads(sys.argv[2])["available"]
assert state["available"]["version"]=="0.1.11",state
json.dump(state,open(sys.argv[1],"w"))
PY
before_app="$first_app"
"$app" --remote-debugging-port="$port" >>"$work/electron.log" 2>&1 &
first_app=$!
poll 30 new_desktop "$before_app"
test "$(desktop_pid)" = "$first_app"
poll 30 card_shows "$task" "$title"
launch_cleared() {
  status_json | python3 -c 'import json,sys; s=json.load(sys.stdin); sys.exit(not (s.get("lastCheckedAt") and s.get("available") is None))'
}
poll 30 launch_cleared
ui_absent update-notice 2
# The launch kept the offered release as the one being installed, for its notes.
python3 -c 'import json,sys; state=json.load(open(sys.argv[1])); assert state["installing"]["version"]=="0.1.11",state' "$updates/state.json"

printf 'Older installer 3/3: once the installer records the install, the notice carries the notes\n'
printf '%s' "$held_record" | python3 -c 'import json,sys; r=json.load(sys.stdin); r.pop("notes",None); json.dump(r,open(sys.argv[1],"w"))' "$updates/last-install.json"
poll 30 ui_text_is update-notice 'Playhouse 0.1.11 was installed.'
[[ "$(launched_install_field notes | tr -d '\n')" == "$notes" ]]
ui_activate update-notice
test "$(ui_text update-release-notes-body)" = "$notes"
capture_state older-installer-notes update-release-notes-body
ui_activate update-close-notes
ui_absent update-notice
printf 'Electron Linux installed 1/1: test_update_notice_keeps_notes_from_older_installer passed.\n'
