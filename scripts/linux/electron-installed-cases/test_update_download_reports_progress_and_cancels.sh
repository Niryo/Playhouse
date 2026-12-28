# case-contract: test_update_download_reports_progress_and_cancels | Downloading a checked release from a feed served over HTTP reports its progress while it runs, rising to the whole archive, and a second download meanwhile is refused as busy. Canceling stops it, keeps the release offered without a failure, and leaves nothing staged or half-downloaded; canceling with no download running is refused. A check when the feed is gone is reported as unreachable and shown as a failed update that keeps the release offered. Retrying once the feed is back downloads and stages the release with progress rising to the whole archive, and a half-written message then holds the restart: it waits to restart into the staged release while the installed app stays the old version.
#
# The Electron package's counterpart of installed-cases/. Linux serves the signed feed over HTTPS on
# 127.0.0.1 (a local certificate the container trusts), and a download stages the signed .deb with
# its manifest in the data folder's Updates/packages, with the installed version's for a rollback.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"

printf 'Download 1/4: the window finds 0.1.11 on the served feed\n'
select_offer 0.1.11
ui_activate update-check-now
poll 20 ui_text_is update-action 'Update to 0.1.11'
expect_cli_error no_download update cancel

printf 'Download 2/4: progress rises while it runs; a second download is busy; canceling keeps the offer\n'
touch "$work/slow-downloads"
ui_activate update-action
poll 15 expect_phase downloading
progress_started() {
  local progress
  progress="$(update_field progress)" || return
  python3 -c 'import sys; sys.exit(not 0 < float(sys.argv[1]) < 1)' "$progress"
}
poll 20 progress_started
visible_progress() {
  ui_text update-progress | python3 -c 'import re,sys; sys.exit(re.search(r"\b[1-9][0-9]?%",sys.stdin.read()) is None)'
}
poll 20 visible_progress
ui_has update-cancel-download
capture_state downloading update-progress
expect_cli_error update_busy update download
ui_activate update-cancel-download
poll 20 expect_phase available
assert_status 's.get("error") is None and s["available"]["version"]=="0.1.11" and s.get("progress") is None'
poll 15 ui_text_is update-action 'Update to 0.1.11'
nothing_staged 0.1.11
ui_absent update-error
capture_state canceled update-action
expect_cli_error no_download update cancel

printf 'Download 3/4: a check with the feed gone is unreachable and shown as a failed update\n'
rm -f -- "$latest"
ui_activate update-check-now
poll 20 expect_phase failed
error="$(update_field error)"
[[ -n "$error" && "$error" != None ]]
assert_status 's["available"]["version"]=="0.1.11"'
poll 15 ui_text_is update-error "$error"
expect_cli_error update_unreachable update check
poll 15 ui_text_is update-retry 'Update failed'
ui_help_contains update-retry 'Click to try again.'
ui_absent update-action
capture_state feed-gone update-retry

printf 'Download 4/4: retrying downloads the release; a half-written message holds the restart\n'
select_offer 0.1.11
rm -f -- "$work/slow-downloads"
"$cli" task draft "$task" --text 'Half-written message' >/dev/null
[[ "$(task_field "$task" hasUnsentDraft)" == True ]]
download_started="$(wc -l <"$work/server.log")"
ui_activate update-retry
poll 15 bash -c '[[ "$("$1" update status | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"][\"phase\"])")" =~ ^(downloading|waiting)$ ]]' _ "$cli"
poll 90 expect_phase waiting
poll 15 expect_waiting_reason 'Waiting for unsent drafts'
ui_has update-restart-now
assert_status 's["unsentDrafts"]==1 and s.get("error") is None and s.get("lastInstall") is None and s["available"]["version"]=="0.1.11"'
# The download fetched the whole archive: the server sent it in full, and the staged copy is the
# signed size (download verification refuses anything else).
tail -n +"$((download_started + 1))" "$work/server.log" | grep -q 'GET /releases/download/v0.1.11/playhouse-electron_0.1.11_'"$architecture"'.deb HTTP/1.1" 200'
test -s "$updates/packages/0.1.11.deb"
test -s "$updates/packages/0.1.11.json"
[[ "$(dpkg-deb -f "$updates/packages/0.1.11.deb" Version)" == 0.1.11 ]]
cmp -s "$updates/packages/0.1.11.deb" "$work/public/releases/download/v0.1.11/playhouse-electron_0.1.11_${architecture}.deb"
installed_versions_are 0.1.10
capture_state waiting-for-draft update-waiting
expect_cli_error no_download update cancel
printf 'Electron Linux installed 1/1: test_update_download_reports_progress_and_cancels passed.\n'
