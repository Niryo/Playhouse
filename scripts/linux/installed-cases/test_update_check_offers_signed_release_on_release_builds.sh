# case-contract: test_update_check_offers_signed_release_on_release_builds | A development build reports the development phase and refuses to check, download or install, and its Check for Updates menu item is disabled, so it never updates itself. A stable build checks the signed release feed: before a check it is up to date with no offer; a check offers the newer release with its version, release date and notes, shown as a compact Update button at the trailing end of the window's title bar whose tooltip names them, which a fresh read still reports, and finds it through the release's asset list (GitHub's latest-release API) when the feed link fails; the window's check at every launch reaches the feed even within a day, and with the feed gone fails quietly, keeping the offer and the Update button with no error, while the hourly automatic check does not reach the feed again within a day, and a manual check from the app menu then reports the failure; a newer release published within the day is missed by the hourly check but offered at the next launch, where the Update button names it. Update checks can't be turned off: Settings has no daily-check toggle. A newer release built for another architecture or needing a newer macOS is not offered. An app in a folder it can't write to says to move Playhouse to Applications, refuses to check, and doesn't offer even a release it already found, so no update button shows.
#
# Linux counterparts: a development build is any Playhouse not run from the installed package
# (here a copy of /usr/lib/playhouse); its window has no update controls at
# all, where macOS disables its menu item. The title-bar Update button is the window's update bar,
# whose Check for Updates button stands in for the app menu's item. "A newer macOS" is a newer
# Ubuntu release. The package installs through APT into /usr/lib/playhouse, never by the app
# writing its own folder, so there is no misplaced copy to refuse (UpdateManager.isMisplaced).
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"
notes='Local Playhouse signed-update fixture.'

printf 'Check 1/7: a development build never updates itself\n'
development="$work/development-build"
mkdir -p "$work/development-data"
cp -a /usr/lib/playhouse "$development"
development_environment=(
  XDG_DATA_HOME="$work/development-data"
  PLAYHOUSE_BRIDGE_SERVICE_NAME="$PLAYHOUSE_BRIDGE_SERVICE_NAME.development"
  PLAYHOUSE_BRIDGE_SOCKET_PATH="$work/socket/development.sock"
)
development_cli() { env "${development_environment[@]}" "$development/playhouse-cli" "$@"; }
[[ "$(development_cli update status | result_field phase)" == development ]]
development_cli update status | python3 -c 'import json,sys; r=[json.loads(l) for l in sys.stdin if l.strip()][-1]["result"]; assert r.get("available") is None,r'
for command in check download install; do
  if output="$(development_cli update "$command")"; then exit 1; fi
  python3 -c 'import json,sys; assert json.loads(sys.argv[1])["error"]["code"]=="development_build",sys.argv[1]' "$output"
done
# One GTK application runs per desktop session, so the installed window steps aside meanwhile.
kill "$first_app"
poll 15 bash -c '! kill -0 "$1" 2>/dev/null' _ "$first_app"
env "${development_environment[@]}" "$development/playhouse" >"$work/development.log" 2>&1 &
development_app=$!
# The window has drawn its content (its sidebar's Kanban heading) before the update bar is judged.
python3 "$work/accessible-window.py" "$development_app" --id 'name:Kanban sidebar' --read-visible >/dev/null || {
  python3 "$work/accessible-window.py" "$development_app" --all --id '*' | python3 -c 'import json,sys; print([e["id"] for e in json.load(sys.stdin)][:80])' >&2
  exit 1
}
mkdir -p "$work/screenshots"
python3 "$work/accessible-window.py" "$development_app" --capture "$work/screenshots/development-build.png"
python3 "$work/accessible-window.py" "$development_app" --id 'update-*' --all | python3 -c 'import json,sys; found=json.load(sys.stdin); assert found==[],found'
kill "$development_app"
poll 15 bash -c '! kill -0 "$1" 2>/dev/null' _ "$development_app"
development_cli daemon shutdown >/dev/null
"$app" >>"$work/wayland.log" 2>&1 &
first_app=$!
poll 20 bash -c '[[ "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[\"processID\"])" "$1")" == "$2" ]]' _ "$updates/desktop.json" "$first_app"
test "$(ui_text "$task_id")" = "$title"

printf 'Check 2/7: the stable build is up to date before a check finds anything to offer\n'
# The baseline's check found only a release for a newer Ubuntu, which isn't offered.
assert_status 's["phase"]=="upToDate" and s.get("available") is None and s.get("error") is None'
assert_status 's["channel"]=="stable" and s["currentVersion"]=="0.1.10"'

printf 'Check 3/7: the launch check finds 0.1.11 through the release list when the feed link fails\n'
mkdir -p "$work/public/api/releases"
cat >"$work/public/api/releases/latest.json" <<'JSON'
{"assets":[{"name":"playhouse-linux-release.json","browser_download_url":"https://127.0.0.1:18443/releases/download/v0.1.11/playhouse-linux-release.json"}]}
JSON
rm -f -- "$latest"
relaunch_desktop
poll 30 ui_text_is update-action 'Update to 0.1.11'
offer="$(ui_describe update-action)"
# The widest visible window of the app, as X=.. Y=.. WIDTH=.. HEIGHT=.. words.
main_window_geometry() {
  for window in $(xdotool search --onlyvisible --pid "$first_app"); do
    xdotool getwindowgeometry --shell "$window" | grep -E '^(X|Y|WIDTH|HEIGHT)=' | tr '\n' ' '
    echo
  done | python3 -c 'import sys; print(max((l for l in sys.stdin if "WIDTH=" in l), key=lambda l: int(l.split("WIDTH=")[1].split()[0])).strip())'
}
python3 - "$offer" "$(ui_describe update-check-now)" "$notes" "$(main_window_geometry)" <<'PY'
import json,sys
offer,check=json.loads(sys.argv[1]),json.loads(sys.argv[2]); notes=sys.argv[3]
window={k:int(v) for k,v in (word.split("=",1) for word in sys.argv[4].split())}
assert offer["enabled"] and offer["name"]=="Update to 0.1.11",offer
assert "Playhouse 0.1.11" in offer["help"] and "published" in offer["help"] and notes in offer["help"],offer
# The bar's compact buttons end at the window's trailing edge, at its top: the offer, then Check for Updates.
ox,oy,ow,oh=offer["bounds"]; cx,cy,cw,ch=check["bounds"]
right=window["X"]+window["WIDTH"]
assert cx+cw>right-60 and 0<=cx-(ox+ow)<24 and abs(cy-oy)<6,(offer["bounds"],check["bounds"],window)
assert abs(oy-window["Y"])<60 and oh<=40,(offer["bounds"],window)
PY
assert_status 's["phase"]=="available" and s["available"]["version"]=="0.1.11" and s["available"]["notes"].strip()=="Local Playhouse signed-update fixture."'
assert_status 's.get("lastCheckedAt") and s["available"].get("publishedAt")'
capture_state "$first_app" offer-from-release-list update-action
sleep 1
ui_help_contains update-action "$notes"
launch_checked="$(update_field lastCheckedAt)"

printf 'Check 4/7: a launch within the day reaches the feed again and fails quietly with the feed gone\n'
rm -f -- "$work/public/api/releases/latest.json" "$latest"
sleep 1
relaunch_desktop
poll 30 bash -c '[[ "$("$1" update status | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"].get(\"lastCheckedAt\"))")" != "$2" ]]' _ "$cli" "$launch_checked"
assert_status 's["phase"]=="available" and s.get("error") is None and s["available"]["version"]=="0.1.11"'
ui_text_is update-action 'Update to 0.1.11'
ui_absent update-error
capture_state "$first_app" quiet-launch-failure update-action
quiet_checked="$(update_field lastCheckedAt)"
"$cli" update check --automatic true >/dev/null
[[ "$(update_field lastCheckedAt)" == "$quiet_checked" ]]

printf 'Check 5/7: a manual check reports the failure, and checks cannot be turned off\n'
ui_activate update-check-now
poll 20 expect_phase failed
error="$(update_field error)"
[[ -n "$error" && "$error" != None ]]
poll 15 ui_text_is update-error "$error"
assert_status '"autoCheck" not in s and s["available"]["version"]=="0.1.11"'
ui_absent update-auto-check-toggle
capture_state "$first_app" manual-check-failed update-error

printf 'Check 6/7: a release published within the day waits for the next launch\n'
select_offer 0.1.12
missed="$("$cli" update check --automatic true)"
python3 -c 'import json,sys; r=[json.loads(l) for l in sys.argv[1].splitlines() if l.strip()][-1]["result"]; assert r["available"]["version"]=="0.1.11",r' "$missed"
relaunch_desktop
poll 30 ui_text_is update-action 'Update to 0.1.12'
assert_status 's["phase"]=="available" and s["available"]["version"]=="0.1.12" and s.get("error") is None'
ui_help_contains update-action 'Playhouse 0.1.12'
capture_state "$first_app" newer-at-launch update-action

printf 'Check 7/7: releases for another architecture or a newer Ubuntu are not offered\n'
cp "$work/public/other-architecture-linux-release.json" "$latest"
ui_activate update-check-now
poll 20 expect_phase upToDate
assert_status 's.get("available") is None and s.get("error") is None'
ui_absent update-action
test "$(ui_text update-check-now)" = 'Check for Updates'
capture_state "$first_app" other-architecture update-check-now
cp "$work/public/incompatible-linux-release.json" "$latest"
[[ "$("$cli" update check | result_field phase)" == upToDate ]]
assert_status 's.get("available") is None'
ui_absent update-action
printf 'Linux installed 1/1: test_update_check_offers_signed_release_on_release_builds passed.\n'
