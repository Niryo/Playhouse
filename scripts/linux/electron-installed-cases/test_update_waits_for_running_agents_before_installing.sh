# case-contract: test_update_waits_for_running_agents_before_installing | While an agent is running a turn and a message typed in another task is unsent, installing a downloaded release once agents are idle doesn't start the installer: it reports one running agent and one message being written, the update is saved as waiting with Restart to update and a tooltip giving both reasons, and the installed app stays the old version. A task's unsent description that was never typed in the composer doesn't hold it. When the turn finishes the half-written message still holds the install across an app restart. Once it is cleared, Playhouse installs the release by itself without another request, the turn's answer is kept once, and the installed app and its command-line tool are the new version.
#
# The Electron package's counterpart of installed-cases/: the update bar shows the wait, whose text
# gives the reasons, beside Restart Now. The installer the daemon starts by itself is the package
# administrator authorization (pkexec), which the window starts from its session.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"
reattach="$work/provider-fixtures/claude-fixture-reattach"
export PLAYHOUSE_E2E_CLAUDE_EXECUTABLE="$reattach"

printf 'Wait 1/4: a running Claude turn and a typed message in another task\n'
# Repositories live beside the fixture repository, so the window asks nothing before a task opens.
"$cli" settings set-parent "$work" >/dev/null
working="$("$cli" task create --title 'Update waits for agents' --prompt 'Fixture task description.' --root "$work/repository" --provider claude | result_field id)"
drafted="$("$cli" task create --title 'Update waits for drafts' --prompt 'Unsent description.' --root "$work/repository" | result_field id)"
drafted_card="task-card-$drafted"
select_offer 0.1.11
RESTART_DAEMON_ON_RELAUNCH=1 relaunch_desktop PLAYHOUSE_E2E_CLAUDE_EXECUTABLE="$reattach"
poll 30 ui_text_is update-action 'Update to 0.1.11'
"$cli" conversation send "$working" --message 'Keep working while an update waits.' >"$work/waiting-send.jsonl" &
sender=$!
poll 20 test -e "$reattach.reattach-ready" || { cat "$work/waiting-send.jsonl" >&2; exit 1; }
poll 15 bash -c '(( $("$1" conversation runtime | python3 -c "import json,sys; print(len([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"].get(\"activeThreadIDs\") or []))") > 0 ))' _ "$cli"
# The other task's description was never typed in a composer, so only typed text holds the install.
[[ "$(update_field phase)" == available ]]
type_in_composer "$drafted_card" 'Half-written message'
poll 10 bash -c '[[ "$("$1" task get "$2" | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"][\"savedPrompt\"])")" == "Half-written message" ]]' _ "$cli" "$drafted"

printf 'Wait 2/4: installing waits for the agent and the message\n'
ui_activate update-action
poll 90 expect_phase waiting
poll 15 expect_waiting_reason 'Waiting for active conversations and unsent drafts'
ui_has update-restart-now
capture_state waiting-for-agent-and-draft update-waiting
sleep 3
assert_status 's["phase"]=="waiting" and s["activeTurns"]==1 and s["unsentDrafts"]==1 and s.get("lastInstall") is None'
installed_versions_are 0.1.10
test -s "$updates/packages/0.1.11.deb"
[[ "$(dpkg-deb -f "$updates/packages/0.1.11.deb" Version)" == 0.1.11 ]]
if installer_is_authorizing; then printf 'Authorization started while the agent was working.\n' >&2; exit 1; fi

printf 'Wait 3/4: the finished turn no longer holds it, the half-written message still does\n'
touch "$reattach.reattach-release"
wait "$sender"
python3 -c 'import json,sys; assert [json.loads(l) for l in open(sys.argv[1]) if l.strip()][-1]["ok"]' "$work/waiting-send.jsonl"
poll 20 bash -c '[[ "$("$1" update status | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"].get(\"activeTurns\"))")" == 0 ]]' _ "$cli"
sleep 3
assert_status 's["phase"]=="waiting" and s["unsentDrafts"]==1'
installed_versions_are 0.1.10
if installer_is_authorizing; then printf 'Authorization started while a message was being written.\n' >&2; exit 1; fi
poll 15 expect_waiting_reason 'Waiting for unsent drafts'
capture_state waiting-for-draft update-waiting

relaunch_desktop PLAYHOUSE_E2E_CLAUDE_EXECUTABLE="$reattach"
poll 15 expect_waiting_reason 'Waiting for unsent drafts'
assert_status 's["phase"]=="waiting" and s["unsentDrafts"]==1'
printf 'Wait 4/4: clearing the message lets the daemon install by itself\n'
before_app="$first_app"
type_in_composer "$drafted_card" ''
[[ "$(task_field "$drafted" hasUnsentDraft)" == False ]]
poll 90 has_record installed
adopt_reopened_desktop "$before_app" 60
installed_versions_are 0.1.11
grep -q '"update.install_when_idle"' "$(diagnostics_file)"
[[ "$(history_count "$working" 'After restart.')" == 1 ]]
poll 15 ui_text_is update-notice 'Playhouse 0.1.11 was installed.'
capture_state installed-after-agent update-notice
assert_status 's["phase"]!="waiting" and s.get("activeTurns") is None'
printf 'Electron Linux installed 1/1: test_update_waits_for_running_agents_before_installing passed.\n'
