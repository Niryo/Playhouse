# case-contract: test_update_installs_over_its_own_app_and_daemon | The installed app's own command-line tool accepts its bundle with verify-bundle and refuses a copy changed after signing. Updating the app a request comes from, with no test target, stops that app's own bridge daemon on its private service and installs over it, so the app, its command-line tool and the next daemon on that service report the new version; a daemon another service started from the old bundle reports that it was replaced on disk and is retired by the next request, which starts one from the new bundle (the visible suite's sandboxed runner can't start a daemon itself, so only the headless suite starts one on another service). With the app's window running, the installer asks it to quit, the app quits by itself rather than being stopped, and the installer reopens the new version in the same data folder and bridge service, where it says it was updated and its What's new shows the release's notes, although its launch check found nothing newer and cleared the offer before the installer recorded the result; the headless suite runs no window, so nothing is reopened, and it makes that launch check from the command line before reading the notice.
#
# The Electron package's counterpart of installed-cases/: the installed package directory
# (/usr/lib/playhouse-electron) is the app's bundle, and `update verify-bundle` checks an
# installation against the files its Debian package installed. The installer is the package
# administrator authorization: it asks the window to quit (SIGTERM, and it records a failure for a
# window that doesn't quit), stops the window's own daemon and reopens the new version on the
# window's data folder and bridge service. The package's own service is fixed
# (/usr/bin/playhouse-electron-cli); the second daemon runs the package's CLI on another one.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"
source "$(dirname "${BASH_SOURCE[0]}")/restart-now.sh"

printf 'Own app 1/4: the installed command-line tool verifies its own installation\n'
"$cli" update verify-bundle --bundle "$lib" --version 0.1.10 >"$work/verified.jsonl"
python3 -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1]) if l.strip()][-1]["result"]; assert r["version"]=="0.1.10" and r["bundleIdentifier"],r' "$work/verified.jsonl"
cp -a "$lib" "$work/altered-installation"
printf changed >"$work/altered-installation/added-after-signing.txt"
expect_cli_error update_rejected update verify-bundle --bundle "$work/altered-installation"
expect_cli_error update_rejected update verify-bundle --bundle "$lib" --version 0.1.11

printf 'Own app 2/4: a second daemon on another service runs the same old package\n'
mkdir -m 700 "$work/socket"
other=(XDG_DATA_HOME="$xdg_data" PLAYHOUSE_DATA_DIRECTORY="$data"
  PLAYHOUSE_BRIDGE_SERVICE_NAME="$service.other" PLAYHOUSE_BRIDGE_SOCKET_PATH="$work/socket/other.sock")
other_cli() { env "${other[@]}" "$bin/playhouse-cli" "$@"; }
old_other="$(other_cli status | result_field processID)"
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
capture_state own-app-offer update-action

printf 'Own app 3/4: updating quits the window, replaces the package and reopens it as 0.1.11\n'
before_app="$first_app"
ui_activate update-action
poll 120 has_record installed
installed_versions_are 0.1.11
if grep -q 'did not quit' "$updates/last-install.json" "$updates/package-install.log" 2>/dev/null; then exit 1; fi
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$daemon_before"
# The installer stopped the app's own daemon by asking it (macOS reads its installer log).
daemon_log | grep -qF "playhouse-daemon[$daemon_before]: shutdown requested"
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$before_app"
adopt_reopened_desktop "$before_app" 60
reopened_on_same_profile
poll 30 ui_text_is update-notice 'Playhouse 0.1.11 was installed.'
# The reopened window's launch check found nothing newer and cleared the offer before the
# installer recorded the result; the notice still opens the release's notes.
assert_status 's.get("available") is None and s["lastInstall"]["status"]=="installed"'
capture_state own-app-reopened update-notice
ui_activate update-notice
test "$(ui_text update-release-notes-body)" = "$notes"
capture_state own-app-release-notes update-release-notes-body
ui_activate update-close-notes
after="$("$cli" daemon info)"
[[ "$(result_field appVersion <<<"$after")" == 0.1.11 && "$(result_field replacedOnDisk <<<"$after")" == False ]]
[[ "$(result_field processID <<<"$after")" != "$daemon_before" ]]

printf 'Own app 4/4: the old daemon on the other service reports it was replaced and is retired\n'
stale="$(other_cli daemon info)"
[[ "$(result_field processID <<<"$stale")" == "$old_other" ]]
[[ "$(result_field appVersion <<<"$stale")" == 0.1.10 && "$(result_field replacedOnDisk <<<"$stale")" == True ]]
exec 9>&-
wait "$other_holder"
new_other="$(other_cli status | result_field processID)"
[[ "$new_other" != "$old_other" ]]
poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$old_other"
[[ "$(other_cli daemon info | result_field appVersion)" == 0.1.11 ]]
other_cli daemon shutdown >/dev/null
printf 'Electron Linux installed 1/1: test_update_installs_over_its_own_app_and_daemon passed.\n'
