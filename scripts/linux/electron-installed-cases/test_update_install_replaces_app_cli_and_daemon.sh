# case-contract: test_update_install_replaces_app_cli_and_daemon | Downloading a checked release reports progress and stages it beside the installed app, ready to restart. Installing swaps the whole bundle in place, so the app, its command-line tool and its bridge daemon are the new version; the running daemon is stopped and the next request starts a new one; the staged and previous copies are cleaned up; the app is told it was updated, with the release notes, until the notice is opened, which saves it as seen, or a day has passed; the offer is gone, and checking the same feed again reports it up to date.
#
# The Electron package's counterpart of installed-cases/: it stages the signed .deb (and the
# installed version's, for a rollback) in Updates/packages and installs it through APT, which
# replaces every file of the package in /usr/lib/playhouse-electron.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"

printf 'Install 1/4: the CLI checks and downloads 0.1.11 with progress up to the whole archive\n'
select_offer 0.1.11
[[ "$("$cli" update check | result_field phase)" == available ]]
"$cli" update download >"$work/download.jsonl"
python3 - "$work/download.jsonl" <<'PY'
import json,sys
lines=[json.loads(line) for line in open(sys.argv[1]) if line.strip()]
progress=[line["payload"]["progress"] for line in lines if line.get("type")=="update_progress"]
assert progress and progress[-1]==1 and progress==sorted(progress) and 0<progress[0]<1,progress
assert lines[-1]["ok"] and lines[-1]["result"]["phase"]=="ready",lines[-1]
PY
test -s "$updates/packages/0.1.11.deb"
test -s "$updates/packages/0.1.11.json"
test -s "$updates/packages/0.1.10.deb"
test -s "$updates/packages/0.1.10.json"
installed_versions_are 0.1.10
# The window opens with the release already downloaded, as the macOS case launches the app after it.
relaunch_desktop
poll 15 ui_has update-install
test "$(ui_text update-install)" = 'Restart When Idle'
test "$(ui_text update-restart-now)" = 'Restart Now'
ui_help_contains update-restart-now 'running agents keep working'
capture_state ready update-install

printf 'Install 2/4: installing replaces the app, CLI and daemon and restarts the daemon\n'
daemon_before="$("$cli" status | result_field processID)"
before_app="$first_app"
ui_activate update-install
poll 90 has_record installed
adopt_reopened_desktop "$before_app"
installed_versions_are 0.1.11
daemon_after="$("$cli" status | result_field processID)"
[[ "$daemon_after" != "$daemon_before" ]]
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$daemon_before"
# The installer writes its record after relaunch. The desktop's next update.launched
# consumes that record, discards the spent archives and publishes the notice.
poll 30 ui_text_is update-notice 'Playhouse 0.1.11 was installed.'
nothing_staged 0.1.11
nothing_staged 0.1.10
ui_absent update-action
capture_state installed update-notice
assert_status 's["currentVersion"]=="0.1.11" and s["phase"]=="upToDate" and s["lastInstall"]["acknowledged"] is False'
[[ "$(launched_install_field notes | tr -d '\n')" == "$notes" ]]
ui_help_contains update-notice 'Show the release notes.'

printf 'Install 3/4: opening the notice shows the notes and saves it as seen\n'
ui_activate update-notice
test "$(ui_text update-release-notes-body)" = "$notes"
capture_state release-notes update-release-notes-body
ui_activate update-close-notes
ui_absent update-release-notes-body
ui_absent update-notice
poll 10 bash -c '[[ "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[\"acknowledged\"])" "$1")" == True ]]' _ "$updates/last-install.json"
[[ "$(launched_install_field status)" == None ]]
ui_absent update-action
ui_activate update-check-now
poll 20 expect_phase upToDate
assert_status 's.get("available") is None and s.get("error") is None and s["currentVersion"]=="0.1.11"'
test "$(ui_text update-check-now)" = 'Check for Updates'
capture_state up-to-date update-check-now

printf 'Install 4/4: an unopened notice from more than a day ago is not shown\n'
python3 - "$updates/last-install.json" <<'PY'
import json,sys
record=json.load(open(sys.argv[1]))
record["acknowledged"]=False
record["finishedAt"]="2026-01-01T00:00:00Z"
json.dump(record,open(sys.argv[1],"w"))
PY
relaunch_desktop
assert_status 's.get("lastInstall") is not None'
sleep 3
ui_absent update-notice
[[ "$(launched_install_field status)" == None ]]
capture_state no-old-notice update-check-now
printf 'Electron Linux installed 1/1: test_update_install_replaces_app_cli_and_daemon passed.\n'
