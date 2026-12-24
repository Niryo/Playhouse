#!/usr/bin/env bash
set -euo pipefail

# Bash reads a script while it runs it, and the source is mounted live, so an edit to this file
# during a run would have the rest of the run execute from shifted offsets. Run from a copy; the
# copy deletes itself at once and bash keeps reading the open file.
if [[ -z "${PLAYHOUSE_VISIBLE_RUNNING_COPY:-}" ]]; then
  copy="$(mktemp /tmp/playhouse-test-visible.XXXXXX)"
  cp "$0" "$copy"
  PLAYHOUSE_VISIBLE_RUNNING_COPY=1 exec bash "$copy" "$@"
fi
rm -f "$0"
unset PLAYHOUSE_VISIBLE_RUNNING_COPY

source_root="${PLAYHOUSE_SOURCE_CHECKOUT:-/src}"
results="${PLAYHOUSE_LINUX_UI_RESULTS:-/ui-results}"
test_user=ubuntu
if [[ "${PLAYHOUSE_DESKTOP:-}" == 1 ]]; then test_user="$(id -un)"; fi
run_as_test_user() {
  if [[ "${PLAYHOUSE_DESKTOP:-}" == 1 ]]; then
    "$@"
  else
    setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env "$@"
  fi
}

scratch=(--scratch-path "$1" --force-resolved-versions)
shift
if [[ -n "${PLAYHOUSE_LINUX_UI_PREBUILT:-}" ]]; then
  # A development runner may carry cases that are not registered yet.
  registry="$("$PLAYHOUSE_LINUX_UI_PREBUILT/playhouse-linux-ui-runner" --list)"
else
  registry="$(python3 "$source_root/scripts"/check-test-parity.py --list-linux-ui)"
fi
if [[ -z "$registry" ]]; then
  printf 'The Linux UI registry is empty.\n' >&2
  exit 2
fi
mapfile -t registered <<< "$registry"
selected=()
declare -A seen=()
while (( $# )); do
  if [[ "$1" != --case || $# -lt 2 || ! "$2" =~ ^test_[A-Za-z0-9_]+$ ]]; then
    printf 'Use --case followed by a named Linux UI contract.\n' >&2
    exit 2
  fi
  if ! grep -Fxq -- "$2" <<< "$registry" || [[ -n "${seen[$2]:-}" ]]; then
    printf 'Unknown or duplicate Linux UI case: %s\n' "$2" >&2
    exit 2
  fi
  seen["$2"]=1
  selected+=("$2")
  shift 2
done
if (( ${#selected[@]} == 0 )); then
  selected=("${registered[@]}")
fi

# PLAYHOUSE_LINUX_UI_PREBUILT names a directory that already holds the GUI, CLI and daemon
# binaries and the compiled runner (`playhouse-linux-ui-runner`), so a development loop
# can build once and run cases side by side.
if [[ -n "${PLAYHOUSE_LINUX_UI_PREBUILT:-}" ]]; then
  binaries="$PLAYHOUSE_LINUX_UI_PREBUILT"
  runner="$binaries/playhouse-linux-ui-runner"
else
  for product in playhouse playhouse-cli playhouse-daemon; do
    swift build "${scratch[@]}" --product "$product"
  done
  binaries="$(swift build "${scratch[@]}" --show-bin-path)"
  ln -sfn "$PWD/Resources/PluginRuntime" "$binaries/PluginRuntime"
  bash "$source_root/scripts"/linux/stage-desktop-assets.sh "$PWD" \
    "$binaries/Assets" "$binaries/Assets/AppIcon.png"
  runner="${PLAYHOUSE_LINUX_UI_TEMP:-/tmp}/playhouse-linux-ui-runner"
  swiftc LinuxUITests/*.swift -o "$runner"
  # The app, CLI and daemon carry this worktree's test identity (scripts/app-profile.sh).
  source "$source_root/scripts"/app-profile.sh
  playhouse_load_app_profile "$source_root"
  playhouse_write_linux_build_identity "$binaries" "${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.linux"
fi
# Every case's daemon serves the bridge the build identity names, as a macOS test bundle's does.
bridge_service="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["bridgeIdentifier"])' "$binaries/playhouse-identity.json")"

# Every case runs even after one fails, so a single run reports every failure.
passed=0
index=0
failed=()
for case in "${selected[@]}"; do
  index=$((index + 1))
  printf 'Linux UI %s/%s: %s\n' "$index" "${#selected[@]}" "$case"
  case_root="$(mktemp -d "${PLAYHOUSE_LINUX_UI_TEMP:-/tmp}/playhouse-linux-ui.XXXXXX")"
  export PLAYHOUSE_DATA_DIRECTORY="$case_root/data"
  if [[ "$case" == test_worktree_app_profiles_isolate_identity_and_store ]]; then
    # Exercise the GTK app and CLI's identity-derived endpoint in this case.
    unset PLAYHOUSE_BRIDGE_SERVICE_NAME PLAYHOUSE_BRIDGE_SOCKET_PATH
  else
    export PLAYHOUSE_BRIDGE_SERVICE_NAME="$bridge_service"
  fi
  export PLAYHOUSE_MUTE_SOUNDS=1
  export XDG_RUNTIME_DIR="$case_root/runtime"
  export XDG_CONFIG_HOME="$case_root/config"
  export XDG_DATA_HOME="$case_root/share" XDG_CACHE_HOME="$case_root/cache" XDG_STATE_HOME="$case_root/state"
  export GTK_A11Y=atspi
  export GDK_BACKEND=x11
  export GSK_RENDERER=cairo
  # Temporary files the app and its libraries leave behind (GTK's image loader, the daemon's
  # fallback diagnostics) go in the case's folder, which is removed when the case ends.
  export TMPDIR="$case_root/tmp"
  mkdir -m 700 "$XDG_RUNTIME_DIR" "$TMPDIR"
  mkdir -m 700 "$PLAYHOUSE_DATA_DIRECTORY"
  export PLAYHOUSE_E2E_DEFAULTS_SUITE="$PLAYHOUSE_DATA_DIRECTORY/preferences"
  # The staged/unstaged diffs case reads the changes repository with its edits in place, as
  # scripts/test-ui.sh prepares it for macOS; every case has its own fixture root.
  fixture_options=()
  if [[ "$case" == test_task_workspace_changes_group_staged_and_unstaged_diffs ]]; then
    fixture_options=(--workspace-changes)
  fi
  python3 "$source_root/scripts"/prepare-e2e-fixture.py --fixture-root "$case_root/fixtures" "${fixture_options[@]}"
  bash "$source_root/scripts"/install-ui-provider-fixtures.sh "$case_root/fixtures"
  # These cases read their provider fixture from the runner's environment; every other case
  # picks its fixture in Swift, as the macOS suite does.
  if [[ "$case" == test_conversation_transcript_reopens_from_local_store ||
        "$case" == test_schedule_missed_beyond_grace_is_blocked ||
        "$case" == test_schedule_one_time_task_fires_when_due ||
        "$case" == test_settings_status_sounds_toggle_mutes_task_sounds ||
        "$case" == test_turn_events_stream_to_a_watcher_that_did_not_send ]]; then
    providers="$source_root/scripts/fixtures"
    export PLAYHOUSE_E2E_CODEX_EXECUTABLE="$PLAYHOUSE_DATA_DIRECTORY/codex-fixture-local-store"
    export PLAYHOUSE_E2E_CLAUDE_EXECUTABLE="$PLAYHOUSE_DATA_DIRECTORY/claude-fixture-local-store"
    if [[ "$case" == test_turn_events_stream_to_a_watcher_that_did_not_send ]]; then
      export PLAYHOUSE_E2E_CLAUDE_EXECUTABLE="$PLAYHOUSE_DATA_DIRECTORY/claude-fixture-reattach"
    fi
    install -m 755 "$providers/codex-app-server-fixture.py" "$PLAYHOUSE_E2E_CODEX_EXECUTABLE"
    install -m 755 "$providers/claude-code-fixture.py" "$PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"
    cp "$providers"/codex_fixture_*.py "$providers/claude_fixture_handlers.py" "$PLAYHOUSE_DATA_DIRECTORY/"
    printf '%s\n' 'Playhouse test owns this Codex protocol fixture (v1).' >"$PLAYHOUSE_DATA_DIRECTORY/.playhouse-codex-fixture-owner"
    printf '%s\n' 'Playhouse test owns this Claude Code protocol fixture (v1).' >"$PLAYHOUSE_DATA_DIRECTORY/.playhouse-claude-fixture-owner"
  fi
  pattern="${case#test_}"
  mkdir -p "$results/$pattern"
  if [[ "$test_user" == ubuntu ]]; then chown -R ubuntu:ubuntu "$case_root" "$results/$pattern"; fi
  as_user=(run_as_test_user env)
  for variable in PLAYHOUSE_DATA_DIRECTORY PLAYHOUSE_E2E_DEFAULTS_SUITE \
      PLAYHOUSE_E2E_CODEX_EXECUTABLE PLAYHOUSE_E2E_CLAUDE_EXECUTABLE \
      PLAYHOUSE_BRIDGE_SERVICE_NAME XDG_RUNTIME_DIR XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME TMPDIR \
      GTK_A11Y GDK_BACKEND GSK_RENDERER PLAYHOUSE_MUTE_SOUNDS PLAYHOUSE_TRACE PLAYHOUSE_GTK_DUMP PLAYHOUSE_LINUX_UI_PROFILE \
      PLAYHOUSE_SOURCE_CHECKOUT PLAYHOUSE_SOURCE_WORKTREE PLAYHOUSE_SOURCE_PRIMARY_WORKTREE; do
    if [[ "${!variable+x}" == x ]]; then as_user+=("$variable=${!variable}"); fi
  done
  # The private virtual screen: 1920x1200, 24-bit, 96 DPI at scale 1, the size the macOS
  # references are captured at and normalized to. Openbox manages it below; no compositor
  # runs, and the GTK shims draw popups square on it (docs/linux-ui-porting.md).
  display_command=(xvfb-run -a -e "$results/$pattern/xvfb.log" -s '-screen 0 1920x1200x24 -dpi 96' env GDK_SCALE=1)
  if [[ "${PLAYHOUSE_DESKTOP:-}" == 1 ]]; then
    source "$source_root/scripts/linux/verify-test-seat.sh"
    playhouse_verify_seat
  elif [[ "${PLAYHOUSE_CONTAINER_SEAT:-}" == 1 ]]; then
    # The host worker checked logind under the shared lock. Give only the
    # unprivileged test process a private copy of the mounted seat cookie.
    install -o ubuntu -m 600 /seat-auth "$case_root/.Xauthority"
    XAUTHORITY="$case_root/.Xauthority"
  fi
  if [[ "${PLAYHOUSE_DESKTOP:-}" == 1 || "${PLAYHOUSE_CONTAINER_SEAT:-}" == 1 ]]; then
    display_command=(env DISPLAY="$DISPLAY" XAUTHORITY="$XAUTHORITY" GSK_RENDERER=gl PLAYHOUSE_USE_SEAT=1)
  fi
  "${as_user[@]}" "${display_command[@]}" dbus-run-session -- bash -euo pipefail -c '
    manager=
    if [[ "${PLAYHOUSE_USE_SEAT:-}" != 1 ]]; then
      openbox >"$6/openbox.log" 2>&1 &
      manager=$!
    fi
    audio_pid=
    container_audio=false
    cleanup() {
      [[ -n "$manager" ]] && kill "$manager" 2>/dev/null || true
      if [[ -n "$audio_pid" ]]; then kill "$audio_pid" 2>/dev/null || true; fi
      if [[ "$container_audio" == true ]]; then pulseaudio --kill >/dev/null 2>&1 || true; fi
    }
    trap cleanup EXIT
    # Cases that assert played status sounds need a sound server (a null sink) to play to.
    if [[ "$1" == test_settings_status_sounds_toggle_mutes_task_sounds ||
          "$1" == test_waiting_response_task_moves_to_review_manually ||
          "$1" == test_waiting_and_blocked_tasks_move_directly_to_review_and_done ||
          "$1" == test_task_progress_reports_publish_persist_and_clear ||
          "$1" == test_codex_interrupted_turn_blocks_with_reason_and_can_retry ]]; then
      unset PULSE_SERVER
      if [[ "${PLAYHOUSE_DESKTOP:-}" == 1 ]]; then
        # Both libcanberra and the test server use the default socket under
        # this case-specific private XDG_RUNTIME_DIR. Stop only the process we started.
        pulseaudio -n --log-target=stderr --daemonize=no --disable-shm=true --exit-idle-time=-1 \
          --use-pid-file=no --load=module-native-protocol-unix --load=module-null-sink &
        audio_pid=$!
        for attempt in $(seq 1 100); do
          pactl get-default-sink >/dev/null 2>&1 && break
          kill -0 "$audio_pid"
          sleep 0.1
        done
      else
        pulseaudio -n --log-target=stderr --daemonize=yes --disable-shm=true --exit-idle-time=-1 \
          --load=module-native-protocol-unix --load=module-null-sink
        container_audio=true
      fi
      pactl get-default-sink >/dev/null
    fi
    # Openbox can take several seconds to claim the display when two cases start at once.
    # On a host busy with other VMs it has taken longer than 30 seconds. Under that load it has
    # also exited at once, unable to open the display xvfb-run had just reported ready; it is
    # started again then, logging whether the X server answers, so the cause stays on record.
    restarts=0
    deadline=$((SECONDS + 90))
    until wmctrl_ready="$(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null)" && [[ "$wmctrl_ready" == *"window id #"* ]]; do
      [[ -n "$manager" ]] || exit 1
      if (( SECONDS >= deadline )); then
        printf "Openbox did not claim the display within 90 seconds (%s restarts); openbox.log:\n" "$restarts" >&2
        cat "$6/openbox.log" "$6/xvfb.log" >&2 2>/dev/null || true
        exit 1
      fi
      if ! kill -0 "$manager" 2>/dev/null && (( restarts < 3 )); then
        restarts=$((restarts + 1))
        { printf "Openbox exited before claiming %s; restart %s. xdpyinfo: " "$DISPLAY" "$restarts"
          xdpyinfo >/dev/null 2>&1 && echo reachable || echo unreachable; } >>"$6/openbox.log"
        openbox >>"$6/openbox.log" 2>&1 &
        manager=$!
      fi
      sleep 0.05
    done
    if [[ "$1" == test_conversation_artifact_previews && "${PLAYHOUSE_DESKTOP:-}" != 1 ]]; then
      # This Docker harness blocks nested user namespaces. The case renders its own
      # local fixtures inside the Docker boundary, using the browser subprocess.
      export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1
    fi
    case "$1" in
      # Repeatedly reads a long transcript, then checks recall and persistence across relaunches.
      test_standalone_chat_page_anchors_jump_and_recall) limit=2700s ;;
      # These workflows read large accessibility trees repeatedly; the whole-screen case also
      # seeds and captures every screen, modal, menu and element fixture in one session.
      test_debug_highlight_native_atoms_outlines_atoms|\
      test_plugin_renderer_commits_minimal_ops_and_runs_handlers|\
      test_plugin_composer_renders_from_atoms_like_native|\
      test_plugin_skills_page_renders_from_atoms_like_native|\
      test_skills_catalog_lists_repo_global_and_builtin_skills|\
      test_skills_create_update_move_and_delete_on_disk|\
      test_rules_catalog_lists_repo_global_and_managed_rules|\
      test_mcp_catalog_lists_repo_global_and_managed_servers|\
      test_task_todos_float_beside_the_conversation|\
      test_conversation_loads_newest_messages_before_older_history|\
      test_conversation_composer_rejects_blank_and_supports_live_turn_controls|\
      test_whole_screen_appearance) limit=1800s ;;
      *) limit=900s ;;
    esac
    timeout --kill-after=5s "$limit" "$0" "$@"
  ' "$runner" "$case" "$binaries/playhouse" "$binaries/playhouse-cli" "$source_root/scripts"/linux \
    "$case_root/fixtures/suggested-parent/primary" "$results/$pattern" && status=0 || status=$?
  unset PLAYHOUSE_E2E_DEFAULTS_SUITE PLAYHOUSE_E2E_CODEX_EXECUTABLE PLAYHOUSE_E2E_CLAUDE_EXECUTABLE
  if (( status == 0 )); then
    passed=$((passed + 1))
  else
    printf 'Linux UI FAILED (exit %s): %s\n' "$status" "$case"
    failed+=("$case")
  fi
  # The case's daemon shuts down on its own once the case ends and can still be writing into
  # the case's folder for a moment. The shared Codex app-server (listening in codex-runs, with
  # its children) outlives its daemon by design, so a later daemon can reuse it; the case stops
  # it. Anything else still running there after the grace period leaked, and fails the case.
  for attempt in $(seq 1 100); do
    pgrep -u "$test_user" -f "$case_root" >/dev/null || break
    sleep 0.1
  done
  shared=()
  for server in $(pgrep -u "$test_user" -f "app-server .*$case_root/data/codex-runs/" || true); do
    shared+=("$server" $(pgrep -P "$server" || true))
  done
  leaked=""
  for process in $(pgrep -u "$test_user" -f "$case_root" || true); do
    [[ " ${shared[*]-} " == *" $process "* ]] || leaked+="$(ps -o pid=,args= -p "$process" || true)"$'\n'
  done
  pkill -KILL -u "$test_user" -f "$case_root" || true
  if [[ -n "$leaked" ]]; then
    printf 'Linux UI FAILED (leaked processes): %s\n%s' "$case" "$leaked"
    if (( status == 0 )); then
      passed=$((passed - 1))
      failed+=("$case")
    fi
  fi
  # Also stop what carries this case's data directory without naming its folder on the command
  # line (a case that fails mid-turn can leave its daemon or provider fixture writing there),
  # or the removal would end the suite early. Cases running beside it keep their own. The scan
  # runs as the case user: without CAP_SYS_PTRACE, root can't read another user's environment.
  run_as_test_user bash -c '
    for environ in /proc/[0-9]*/environ; do
      [[ "$environ" == "/proc/$$/environ" ]] && continue
      if tr "\0" "\n" 2>/dev/null <"$environ" | grep -Fxq "PLAYHOUSE_DATA_DIRECTORY=$1"; then
        pid="${environ#/proc/}"
        printf "Linux UI stopped a leftover process of %s: %s\n" "$2" "$(tr "\0" " " 2>/dev/null <"/proc/${pid%/environ}/cmdline")"
        kill -KILL "${pid%/environ}" 2>/dev/null || true
      fi
    done' _ "$PLAYHOUSE_DATA_DIRECTORY" "$case" || true
  # A failed case's diagnostics go with its artifacts; the rest of its folder is removed.
  if [[ " ${failed[*]-} " == *" $case "* ]]; then
    cp "$PLAYHOUSE_DATA_DIRECTORY"/Diagnostics.jsonl* "$results/$pattern/" 2>/dev/null || true
  fi
  for attempt in 1 2 3 4 5; do
    rm -rf "$case_root" 2>/dev/null && break
    sleep 1
  done
  rm -rf "$case_root"
done
printf 'Linux UI suite: total=%s, passed=%s, failed=%s, skipped=0\n' "${#selected[@]}" "$passed" "${#failed[@]}"
if (( ${#failed[@]} )); then
  printf 'Failed: %s\n' "${failed[@]}"
  exit 1
fi
