# Restart Now while a provider turn runs, shared by the Electron Claude and Codex restart-now cases
# (installed-cases/restart-now.sh for the GTK app, assertRestartNowKeepsTurnRunning in the macOS
# suite). Not a case itself.
socket_tool="$(cd "$(dirname "${BASH_SOURCE[0]}")/../installed-cases" && pwd)/bridge-socket.py"
daemon_log() { cat "$socket.log" 2>/dev/null || true; }
log_count() { daemon_log | grep -c -F -- "$1" || true; }

# While a daemon stops it refuses new requests as exiting rather than dropping them, gives up its
# socket before it exits, and the CLI and the window send their requests again to the next one.
assert_daemon_exit_refuses_and_hands_over() {
  local provider="$1" agent="$2" daemon checked_before window_refusals requested released holder stopper next
  daemon="$("$cli" daemon info | result_field processID)"
  checked_before="$(update_field lastCheckedAt)"
  window_refusals="$(log_count 'refused update.check: exiting')"
  # An open connection keeps the stopping daemon draining for its full two seconds.
  mkfifo "$work/hold-$provider"
  python3 "$socket_tool" hold "$socket" <"$work/hold-$provider" >"$work/hold-$provider.log" &
  holder=$!
  exec 8>"$work/hold-$provider"
  poll 5 grep -qx connected "$work/hold-$provider.log"
  requested="$(log_count 'shutdown requested')"
  released="$(log_count 'released the socket, exiting')"
  "$cli" daemon shutdown >"$work/stopper-$provider.jsonl" &
  stopper=$!
  poll 20 bash -c '(( $(grep -c -F "shutdown requested" "$1.log") > $2 ))' _ "$socket" "$requested"
  # The window's own request reaches the stopping daemon too.
  ui_activate update-check-now
  refused() {
    python3 "$socket_tool" request "$socket" daemon.info |
      python3 -c 'import json,sys; v=json.load(sys.stdin); sys.exit(not (v and v["ok"] is False and v["error"]["code"]=="daemon_exiting"))'
  }
  poll 2 refused
  (( $(log_count 'refused daemon.info: exiting') >= 1 ))
  next="$("$cli" status | result_field processID)"
  exec 8>&-
  wait "$holder"
  [[ "$next" != "$daemon" ]]
  poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$daemon"
  (( $(log_count 'released the socket, exiting') == released + 1 ))
  daemon_log | python3 -c '
import sys
log=sys.stdin.read()
assert log.rfind("listening at") > log.rfind("released the socket, exiting") >= 0, "The next daemon started before the stopping one exited."'
  wait "$stopper"
  python3 -c 'import json,sys; assert [json.loads(l) for l in open(sys.argv[1]) if l.strip()][-1]["ok"]' "$work/stopper-$provider.jsonl"
  (( $(log_count 'refused update.check: exiting') > window_refusals ))
  poll 30 bash -c '[[ "$("$1" update status | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"].get(\"lastCheckedAt\"))")" != "$2" ]]' _ "$cli" "$checked_before"
  poll 10 expect_phase upToDate
  ui_absent update-error
  test "$(ui_text update-check-now)" = 'Check for Updates'
  capture_state "$provider-check-answered-by-next-daemon" update-check-now
  [[ "$(agent_process "$provider")" == "$agent" ]]
  agent_alive "$agent"
}

assert_restart_now_keeps_turn_running() {
  local provider="$1" reattach="$work/provider-fixtures/$1-fixture-reattach" working before_app agent daemon_before sender_status
  local variable=PLAYHOUSE_E2E_CLAUDE_EXECUTABLE
  if [[ "$provider" == codex ]]; then variable=PLAYHOUSE_E2E_CODEX_EXECUTABLE; fi
  export "$variable=$reattach"
  printf 'Restart now 1/5 (%s): a turn runs on the installed 0.1.10 daemon\n' "$provider"
  working="$("$cli" task create --title "Restart now with $provider" --prompt 'Fixture task description.' --root "$work/repository" --provider "$provider" | result_field id)"
  select_offer 0.1.11
  RESTART_DAEMON_ON_RELAUNCH=1 relaunch_desktop "$variable=$reattach"
  poll 30 ui_text_is update-action 'Update to 0.1.11'
  "$cli" conversation send "$working" --message 'Keep working through the update.' >"$work/restart-send.jsonl" &
  sender=$!
  poll 20 test -e "$reattach.reattach-ready" || { cat "$work/restart-send.jsonl" >&2; exit 1; }
  poll 15 bash -c '(( $("$1" conversation runtime | python3 -c "import json,sys; print(len([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"].get(\"activeThreadIDs\") or []))") > 0 ))' _ "$cli"
  agent="$(agent_process "$provider")"
  [[ "$agent" != null ]]
  [[ "$("$cli" daemon info | result_field appVersion)" == 0.1.10 ]]
  daemon_before="$("$cli" daemon info | result_field processID)"
  record_processes "$provider-before-update"

  printf 'Restart now 2/5 (%s): the update waits for the agent; Restart Now installs at once\n' "$provider"
  ui_activate update-action
  poll 90 expect_phase waiting
  poll 15 expect_waiting_reason 'Waiting for active conversations'
  ui_help_contains update-restart-now 'running agents keep working'
  capture_state "$provider-waiting-for-agent" update-restart-now
  before_app="$first_app"
  ui_activate update-restart-now
  poll 20 bash -c '[[ "$("$1" update status 2>/dev/null | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"][\"phase\"])" 2>/dev/null)" == installing ]]' _ "$cli"
  expect_cli_error update_busy update install
  poll 90 has_record installed
  record_processes "$provider-after-update"
  installed_versions_are 0.1.11
  # The app quit when the installer asked (the installer records a failure for one that doesn't).
  if grep -q 'did not quit' "$updates/package-install.log" "$updates/last-install.json" 2>/dev/null; then exit 1; fi
  poll 25 bash -c '! kill -0 "$1" 2>/dev/null' _ "$daemon_before"
  # The installer stopped the daemon running the turn by asking it (macOS reads its installer log).
  daemon_log | grep -qF "playhouse-daemon[$daemon_before]: shutdown requested"
  sender_status=0
  wait "$sender" || sender_status=$?
  (( sender_status == 69 ))
  python3 -c 'import json,sys; assert [json.loads(l) for l in open(sys.argv[1]) if l.strip()][-1]["error"]["code"]=="service_unavailable"' "$work/restart-send.jsonl"
  agent_alive "$agent"

  printf 'Restart now 3/5 (%s): the reopened 0.1.11 window and daemon take the same agent back\n' "$provider"
  adopt_reopened_desktop "$before_app" 60
  reopened_on_same_profile
  poll 30 ui_text_is update-notice 'Playhouse 0.1.11 was installed.'
  [[ "$("$cli" daemon info | result_field appVersion)" == 0.1.11 ]]
  same_agent() { [[ "$(agent_process "$provider")" == "$agent" ]]; }
  poll 20 same_agent
  [[ "$(task_field "$working" status)" == 'In Progress' ]]
  capture_state "$provider-reopened-with-agent" update-notice

  printf 'Restart now 4/5 (%s): a stopping daemon refuses requests and hands over\n' "$provider"
  assert_daemon_exit_refuses_and_hands_over "$provider" "$agent"

  printf 'Restart now 5/5 (%s): the turn finishes once after the update\n' "$provider"
  touch "$reattach.reattach-release"
  poll 40 bash -c '[[ "$("$1" task get "$2" | python3 -c "import json,sys; print([json.loads(l) for l in sys.stdin if l.strip()][-1][\"result\"][\"status\"])")" == "Waiting Response" ]]' _ "$cli" "$working"
  "$cli" task get "$working" | python3 -c 'import json,sys; r=[json.loads(l) for l in sys.stdin if l.strip()][-1]["result"]; assert "restarting" not in (r.get("statusMessage") or ""),r'
  [[ "$(history_count "$working" 'After restart.')" == 1 ]]
  capture_state "$provider-turn-finished" "task-card-$working"
}

# Every agent the package's service started, once the case is over (the runner's cleanup).
case_cleanup() {
  python3 - "$xdg_data/playhouse" "$service" <<'PY' || true
import json,os,signal,sys
from pathlib import Path
data,service=Path(sys.argv[1]),sys.argv[2]
for path in [*(data/"codex-runs").glob("[!.]*.json"), *(data/"provider-runs").glob("*/run.json")]:
    try:
        manifest=json.loads(path.read_text())
        if manifest.get("serviceName")==service: os.kill(int(manifest["process"]["pid"]),signal.SIGTERM)
    except Exception:
        pass
PY
}
