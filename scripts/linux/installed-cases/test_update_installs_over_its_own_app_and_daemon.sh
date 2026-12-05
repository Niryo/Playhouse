# case-contract: test_update_installs_over_its_own_app_and_daemon | The installed app's own command-line tool accepts its bundle with verify-bundle and refuses a copy changed after signing. Updating the app a request comes from, with no test target, stops that app's own bridge daemon on its private service and installs over it, so the app, its command-line tool and the next daemon on that service report the new version; a daemon another service started from the old bundle reports that it was replaced on disk and is retired by the next request, which starts one from the new bundle (the visible suite's sandboxed runner can't start a daemon itself, so only the headless suite starts one on another service). With the app's window running, the installer asks it to quit, the app quits by itself rather than being stopped, and the installer reopens the new version in the same data folder and bridge service, where it says it was updated and its What's new shows the release's notes, although its launch check found nothing newer and cleared the offer before the installer recorded the result; the headless suite runs no window, so nothing is reopened, and it makes that launch check from the command line before reading the notice.
#
# Linux counterparts: the installed package directory (/usr/lib/playhouse) is the app's bundle, and
# `update verify-bundle` checks an installation against the files its Debian package installed. The
# installer is the package administrator authorization: it asks the window to quit (SIGTERM, and it
# records a failure for a window that doesn't quit), stops the window's own daemon and reopens the
# new version with the window's data folder and bridge service.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"
source "$(dirname "${BASH_SOURCE[0]}")/restart-now.sh"
notes='Local Playhouse signed-update fixture.'

printf 'Own app 1/4: the installed command-line tool verifies its own installation\n'
"$cli" update verify-bundle --bundle /usr/lib/playhouse --version 0.1.10 >"$work/verified.jsonl"
python3 -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1]) if l.strip()][-1]["result"]; assert r["version"]=="0.1.10" and r["bundleIdentifier"],r' "$work/verified.jsonl"
cp -a /usr/lib/playhouse "$work/altered-installation"
printf changed >"$work/altered-installation/added-after-signing.txt"
expect_cli_error update_rejected update verify-bundle --bundle "$work/altered-installation"
expect_cli_error update_rejected update verify-bundle --bundle /usr/lib/playhouse --version 0.1.11

printf 'Own app 2/4: a second daemon on another service runs the same old package\n'
other=(PLAYHOUSE_BRIDGE_SERVICE_NAME="$PLAYHOUSE_BRIDGE_SERVICE_NAME.other" PLAYHOUSE_BRIDGE_SOCKET_PATH="$work/socket/other.sock")
old_other="$(env "${other[@]}" "$cli" status | result_field processID)"
# A client stays connected to it, so it doesn't leave when idle while the update runs.
mkfifo "$work/hold-other"
python3 "$socket_tool" hold "$work/socket/other.sock" <"$work/hold-other" >"$work/hold-other.log" &
other_holder=$!
exec 9>"$work/hold-other"
poll 5 grep -qx connected "$work/hold-other.log"
select_offer 0.1.11
ui_activate update-check-now
poll 20 ui_text_is update-action 'Update to 0.1.11'
before="$("$cli" daemon info)"
[[ "$(result_field appVersion <<<"$before")" == 0.1.10 && "$(result_field replacedOnDisk <<<"$before")" == False ]]
daemon_before="$(result_field processID <<<"$before")"
capture_state "$first_app" own-app-offer update-action

printf 'Own app 3/4: updating quits the window, replaces the package and reopens it as 0.1.11\n'
before_app="$first_app"
ui_activate update-action
poll 120 has_record installed
installed_versions_are 0.1.11
if grep -q 'did not quit' "$updates/last-install.json" "$updates/package-install.log" 2>/dev/null; then exit 1; fi
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$daemon_before"
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$before_app"
adopt_reopened_desktop "$before_app" 60
desktop_environment="$(process_environment "$first_app")"
grep -qx "PLAYHOUSE_BRIDGE_SERVICE_NAME=$PLAYHOUSE_BRIDGE_SERVICE_NAME" <<<"$desktop_environment"
grep -qx "XDG_DATA_HOME=$XDG_DATA_HOME" <<<"$desktop_environment"
[[ "$(readlink -f "/proc/$first_app/exe")" == /usr/lib/playhouse/playhouse ]]
poll 30 ui_text_is update-notice 'Playhouse 0.1.11 was installed.'
# The reopened window's launch check found nothing newer and cleared the offer before the
# installer recorded the result; the notice still opens the release's notes.
assert_status 's.get("available") is None and s["lastInstall"]["status"]=="installed"'
capture_state "$first_app" own-app-reopened update-notice
ui_activate update-notice
test "$(ui_text update-release-notes-body)" = "$notes"
capture_state "$first_app" own-app-release-notes update-release-notes-body
ui_activate update-close-notes
after="$("$cli" daemon info)"
[[ "$(result_field appVersion <<<"$after")" == 0.1.11 && "$(result_field replacedOnDisk <<<"$after")" == False ]]
[[ "$(result_field processID <<<"$after")" != "$daemon_before" ]]

printf 'Own app 4/4: the old daemon on the other service reports it was replaced and is retired\n'
stale="$(env "${other[@]}" "$cli" daemon info)"
[[ "$(result_field processID <<<"$stale")" == "$old_other" ]]
[[ "$(result_field appVersion <<<"$stale")" == 0.1.10 && "$(result_field replacedOnDisk <<<"$stale")" == True ]]
exec 9>&-
wait "$other_holder"
new_other="$(env "${other[@]}" "$cli" status | result_field processID)"
[[ "$new_other" != "$old_other" ]]
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$old_other"
[[ "$(env "${other[@]}" "$cli" daemon info | result_field appVersion)" == 0.1.11 ]]
env "${other[@]}" "$cli" daemon shutdown >/dev/null
printf 'Linux installed 1/1: test_update_installs_over_its_own_app_and_daemon passed.\n'
