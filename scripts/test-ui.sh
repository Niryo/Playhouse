#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PLAYHOUSE_REPOSITORY_ROOT="${repository_root}"
script_path="${repository_root}/scripts/test-ui.sh"

# Visible UI automation must run in the isolated Tart guest. The VM runner
# supplies this marker only inside its source snapshot on virtual Mac hardware.
# One exception: PLAYHOUSE_LIVE_UI_ON_HOST=1 runs live provider cases (PLAYHOUSE_RUN_LIVE_INTEGRATION=1,
# each named with --case) on this Mac, where the providers are signed in. Set it only when the user
# asked for that: the run takes over the screen, and macOS asks for a password to allow automation.
vm_model="$(sysctl -n hw.model 2>/dev/null || true)"
host_live_run=0
if [[ "${PLAYHOUSE_LIVE_UI_ON_HOST:-0}" == "1" && "${PLAYHOUSE_UI_TART_GUEST:-}" != "1" ]]; then
	if [[ "${PLAYHOUSE_RUN_LIVE_INTEGRATION:-0}" != "1" || " $* " != *" --case "* ]]; then
		printf 'PLAYHOUSE_LIVE_UI_ON_HOST=1 needs PLAYHOUSE_RUN_LIVE_INTEGRATION=1 and at least one --case.\n' >&2
		exit 2
	fi
	# Only the live provider cases (scripts/live-ui-cases.txt) may use the host.
	expects_case=0
	for argument in "$@"; do
		if (( expects_case == 1 )) && ! grep -qE "^(all|codex) ${argument}\$" "${repository_root}/scripts/live-ui-cases.txt"; then
			printf '%s is not a live provider case, so it runs in Tart, not on this Mac.\n' "$argument" >&2
			exit 2
		fi
		expects_case=0
		[[ "$argument" == "--case" ]] && expects_case=1
	done
	host_live_run=1
elif [[ "${PLAYHOUSE_UI_TART_GUEST:-}" != "1" || "$vm_model" != VirtualMac* ]]; then
	if [[ "${1:-}" == "--locked" ]]; then
		shift
		export PLAYHOUSE_UI_TART_HOST_LOCKED=1
	fi
	if [[ "${PLAYHOUSE_RUN_LIVE_INTEGRATION:-0}" == "1" ]]; then
		exec "${repository_root}/scripts/test-ui-tart.sh" --live-provider "${PLAYHOUSE_LIVE_PROVIDER:-claude}" "$@"
	fi
	if [[ "${PLAYHOUSE_RUN_CODEX_INTEGRATION:-0}" == "1" ]]; then
		exec "${repository_root}/scripts/test-ui-tart.sh" --live-provider codex "$@"
	fi
	exec "${repository_root}/scripts/test-ui-tart.sh" "$@"
fi

# A live run on this Mac doesn't hold up the VM's runs, but two of them would share the screen, the
# /tmp fixtures and the provider marker, so they take turns on a lock of their own.
if (( host_live_run == 1 )) && [[ "${1:-}" != "--locked" ]]; then
	exec python3 "${repository_root}/scripts/with-file-lock.py" /tmp/playhouse-live-ui-host.lock bash "${script_path}" --locked "$@"
fi
if [[ "${1:-}" != "--locked" ]]; then
	exec "${repository_root}/scripts/with-e2e-lock.sh" -- bash "${script_path}" --locked "$@"
fi
shift

ui_cases=()
perf_harness=""
while (( $# > 0 )); do
  case "$1" in
    --perf-harness)
      # The macOS reference for the Linux performance harness (scripts/perf/run-macos-tart.sh):
      # <sizes>:<runs>:<soak minutes>:<idle seconds>, run instead of the contract cases.
      perf_harness="${2:?--perf-harness needs <sizes>:<runs>:<soak minutes>:<idle seconds>}"
      shift 2
      ;;
    --case)
      if (( $# < 2 )) || [[ "$2" == --* ]]; then
        printf 'Expected a test case ID after --case.\n' >&2
        exit 2
      fi
      ui_cases+=("$2")
      shift 2
      ;;
    *)
      printf 'Unknown argument: %s\nUsage: %s [--case test_case_id]...\n' "$1" "$0" >&2
      exit 2
      ;;
  esac
done
if [[ -n "${perf_harness}" ]]; then
  if (( ${#ui_cases[@]} > 0 )); then
    printf 'Use --perf-harness without --case.\n' >&2
    exit 2
  fi
  # No contract cases run, so no dashboard tracks them.
  export PLAYHOUSE_UI_DASHBOARD=0
fi

if [[ "${PLAYHOUSE_UI_TESTS_CONFIRMED:-0}" != "1" ]]; then
  bash "${repository_root}/scripts/confirm-ui-tests.sh"
fi

test_output_dir="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-ui.XXXXXX")"
prepare_workspace_changes=0
if (( ${#ui_cases[@]} == 0 )) && [[ -z "${perf_harness}" ]]; then
  prepare_workspace_changes=1
elif (( ${#ui_cases[@]} > 0 )); then
  for ui_case in "${ui_cases[@]}"; do
    if [[ "${ui_case}" == "test_task_workspace_changes_group_staged_and_unstaged_diffs" ]]; then
      prepare_workspace_changes=1
      break
    fi
  done
fi

fixture_root="/tmp/playhouse-ui-test-fixtures"
if (( prepare_workspace_changes == 1 )); then
  python3 "${repository_root}/scripts/prepare-e2e-fixture.py" --fixture-root "${fixture_root}" --workspace-changes
else
  python3 "${repository_root}/scripts/prepare-e2e-fixture.py" --fixture-root "${fixture_root}"
fi
fixture_owner="Playhouse bridge tests own this deterministic fixture (v1)."
if [[ "$(cat "${fixture_root}/.playhouse-bridge-fixture" 2>/dev/null || true)" != "${fixture_owner}" ]]; then
  printf 'Refusing to prepare UI Codex fixtures without the owned fixture root marker.\n' >&2
  exit 1
fi
bash "${repository_root}/scripts/install-ui-provider-fixtures.sh" "${fixture_root}"
python3 "${repository_root}/scripts/check-test-parity.py"
python3 "${repository_root}/scripts/check-polling-loops.py"

contract_path="${repository_root}/Playhouse/BridgeTests/BridgeTestContracts.json"
contract_arguments=("${contract_path}")
if (( ${#ui_cases[@]} > 0 )); then
  contract_arguments+=("${ui_cases[@]}")
fi
expected_count="$(python3 - "${contract_arguments[@]}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as contract_file:
    contracts = json.load(contract_file)
known_cases = [contract["id"] for contract in contracts]
selected_cases = sys.argv[2:]
if len(selected_cases) != len(set(selected_cases)):
    raise SystemExit("Focused UI test case IDs must be unique.")
unknown_cases = sorted(set(selected_cases) - set(known_cases))
if unknown_cases:
    raise SystemExit("Unknown UI test case IDs: " + ", ".join(unknown_cases))
print(len(selected_cases) if selected_cases else len(known_cases))
PY
)"
if (( ${#ui_cases[@]} > 0 )); then
  selected_cases=("${ui_cases[@]}")
else
  selected_cases=()
  while IFS= read -r ui_case; do
    selected_cases+=("${ui_case}")
  done < <(python3 - "${contract_path}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as contract_file:
    for contract in json.load(contract_file):
        print(contract["id"])
PY
)
fi

dashboard_script="${repository_root}/scripts/ui-test-dashboard.py"
dashboard_state="${test_output_dir}/dashboard.json"
dashboard_log="${test_output_dir}/xcodebuild.log"
dashboard_arguments=(init --state-file "${dashboard_state}" --contract "${contract_path}")
if (( ${#ui_cases[@]} > 0 )); then
  for ui_case in "${ui_cases[@]}"; do
    dashboard_arguments+=(--case "${ui_case}")
  done
fi
python3 "${dashboard_script}" "${dashboard_arguments[@]}" >/dev/null

architecture="$(uname -m)"
xcode_version="$(xcodebuild -version | awk '/^Xcode / {print $2}')"
if [[ "${PLAYHOUSE_UI_TART_GUEST:-0}" == "1" ]]; then
  repository_cache_key="tart-vm-$(printf '%s' "${repository_root}" | shasum -a 256 | cut -c 1-12)"
  derived_data_root="${HOME}/PlayhouseUITestRuns/DerivedData"
else
  repository_cache_key="$(printf '%s' "${repository_root}" | shasum -a 256 | cut -c 1-12)"
  derived_data_root="${TMPDIR:-/tmp}"
fi
derived_data_dir="${derived_data_root}/playhouse-ui-derived-data-${xcode_version}-${architecture}-${repository_cache_key}"
if [[ "${PLAYHOUSE_UI_TART_GUEST:-0}" == "1" ]]; then
  # Disk pressure in the guest makes macOS purge app-container caches, and that
  # purge terminates the sandboxed XCTest runner mid-case (RunningBoard
  # CacheDeleteAppContainerCaches). Drop builds for other source trees that
  # nothing has used for a day, and per-case data left behind by failed cases.
  find "${derived_data_root}" -mindepth 1 -maxdepth 1 -type d -name 'playhouse-ui-derived-data-*' \
    ! -path "${derived_data_dir}" -mtime +1 -exec rm -rf -- {} + 2>/dev/null || true
  # The ownership marker is often gone here: the daemon recreates `data/` under
  # a removed case directory when it writes diagnostics after teardown, so the
  # test-owned name prefix and age are the criteria.
  for stale_case_data in /tmp/playhouse-ui-test-data/PlayhouseUITests-*; do
    [[ -d "${stale_case_data}" ]] || continue
    [[ -z "$(find "${stale_case_data}" -maxdepth 0 -mmin -120)" ]] || continue
    rm -rf -- "${stale_case_data}"
  done
fi
source_bundle_identifier="$("${repository_root}/scripts/app-profile.sh" "${repository_root}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["bundleID"])')"
task_pr_seeder="${fixture_root}/seed-task-pr-link"
xcrun swiftc -parse-as-library -swift-version 5 -O \
  "${repository_root}/scripts/task-store-seeding.swift" \
  "${repository_root}/scripts/seed-task-pr-link.swift" \
  -o "${task_pr_seeder}"
task_status_seeder="${fixture_root}/seed-task-status"
xcrun swiftc -parse-as-library -swift-version 5 -O \
  "${repository_root}/scripts/task-store-seeding.swift" \
  "${repository_root}/scripts/seed-task-status.swift" \
  -o "${task_status_seeder}"
legacy_chat_seeder="${fixture_root}/seed-legacy-standalone-chat-task"
xcrun swiftc -parse-as-library -swift-version 5 -O \
  "${repository_root}/scripts/task-store-seeding.swift" \
  "${repository_root}/scripts/seed-legacy-standalone-chat-task.swift" \
  -o "${legacy_chat_seeder}"
# Live UI cases read the selected provider from this marker; the guest
# runner exports PLAYHOUSE_LIVE_PROVIDER alongside PLAYHOUSE_RUN_LIVE_INTEGRATION.
live_ui_marker="/tmp/playhouse-live-ui-integration"
live_ui_provider=""
if [[ "${PLAYHOUSE_RUN_LIVE_INTEGRATION:-0}" == "1" ]]; then
  live_ui_provider="${PLAYHOUSE_LIVE_PROVIDER:-claude}"
elif [[ "${PLAYHOUSE_RUN_CODEX_INTEGRATION:-0}" == "1" ]]; then
  live_ui_provider="codex"
fi
rm -f "${live_ui_marker}"
if [[ -n "${live_ui_provider}" ]]; then
  printf '%s\n' "${live_ui_provider}" > "${live_ui_marker}"
fi
cleanup() {
  if [[ -n "${live_ui_provider}" ]]; then
    rm -f "${live_ui_marker}"
  fi
  printf "Visible UI test artifacts: %s\n" "${test_output_dir}"
}
trap cleanup EXIT

dashboard_inline=0
if [[ "${PLAYHOUSE_UI_DASHBOARD:-1}" != "0" ]]; then
  if command -v osascript >/dev/null 2>&1 && osascript - "${dashboard_script}" "${dashboard_state}" <<'APPLESCRIPT' >/dev/null 2>&1
on run argv
  set dashboardScript to item 1 of argv
  set dashboardState to item 2 of argv
  set dashboardCommand to "python3 " & quoted form of dashboardScript & " watch --state-file " & quoted form of dashboardState
  tell application "Terminal"
    activate
    do script dashboardCommand
  end tell
end run
APPLESCRIPT
  then
    printf 'Live UI test dashboard opened in a separate Terminal window.\n'
  else
    dashboard_inline=1
    printf 'Could not open a separate Terminal dashboard; test progress will be printed in this terminal.\n' >&2
  fi
else
  dashboard_inline=1
fi

base_test_arguments=(
  -project "${repository_root}/Playhouse.xcodeproj"
  -scheme Playhouse
  -destination "platform=macOS,arch=${architecture}"
  -derivedDataPath "${derived_data_dir}"
  -parallel-testing-enabled NO
)
base_test_arguments+=(
  CODE_SIGNING_ALLOWED=YES
  CODE_SIGN_IDENTITY=-
  ARCHS="${architecture}"
  ONLY_ACTIVE_ARCH=YES
)
app_bundle_identifier="${source_bundle_identifier}.e2e.ui"
# The VM's DerivedData is shared by every worktree that runs there, so a run after
# another worktree's recompiles the large app and UI test sources from scratch.
ui_build_timeout_seconds="${PLAYHOUSE_UI_BUILD_TIMEOUT_SECONDS:-1200}"
watchdog_command=(
  perl -e '
    use POSIX ":sys_wait_h";
    $timeout = shift @ARGV;
    $screenshot = shift @ARGV;
    $pid = fork // die "fork failed: $!\n";
    if (!$pid) {
      setpgrp(0, 0);
      exec @ARGV or die "exec failed: $!\n";
    }
    $started = time;
    $next_update = 20;
    while (1) {
      $waited = waitpid($pid, WNOHANG);
      last if $waited == $pid;
      $elapsed = time - $started;
      if ($elapsed >= $next_update) {
        print STDERR "Watchdog: process is still active after ${elapsed}s (limit ${timeout}s).\n";
        $next_update += 20;
      }
      if ($elapsed >= $timeout) {
        system("/usr/sbin/screencapture", "-x", $screenshot);
        kill "TERM", -$pid;
        sleep 1;
        kill "KILL", -$pid;
        waitpid($pid, 0);
        exit 124;
      }
      select undef, undef, undef, 0.25;
    }
    $status = $?;
    exit(($status & 127) ? 128 + ($status & 127) : $status >> 8);
  '
)

# Compile the VM snapshot once before starting the per-case watchdogs. A
# separate xcodebuild session per case is useful for isolation, but charging
# compilation to every case makes the one-minute case limit measure build
# setup instead of UI execution.
build_log="${test_output_dir}/xcodebuild-build-for-testing.log"
build_input_fingerprint="$(python3 - "${repository_root}" <<'PY'
import hashlib
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
inputs = [
    root / "Playhouse",
    root / "Playhouse.xcodeproj" / "project.pbxproj",
    root / "scripts" / "app-profile.sh",
    root / "scripts" / "build-bridge.sh",
    root / "scripts" / "write-scheduler-agent.py",
]
files = []
for item in inputs:
    if item.is_dir():
        files.extend(path for path in item.rglob("*") if path.is_file())
    elif item.is_file():
        files.append(item)
digest = hashlib.sha256()
for path in sorted(files):
    digest.update(str(path.relative_to(root)).encode())
    digest.update(b"\0")
    digest.update(path.read_bytes())
print(digest.hexdigest())
PY
)"
build_stamp="${derived_data_dir}/playhouse-ui-build-input.sha256"
test_runner_product="${derived_data_dir}/Build/Products/Debug/PlayhouseUITests-Runner.app"
compiled_app="${derived_data_dir}/Build/Products/Debug/Playhouse.app"
# The guest is dedicated to the run, so any Playhouse there is a leftover. The user's own Playhouse
# may be open on the host, so a host run only ever stops its own build.
app_process=(-x Playhouse)
runner_process=(-x PlayhouseUITests-Runner)
if (( host_live_run == 1 )); then
  app_process=(-f "^${compiled_app}/Contents/MacOS/Playhouse( |$)")
  runner_process=(-f "^${test_runner_product}/")
fi
compiled_bundle_is_compatible=0
# The bridge daemon and CLI ship flat in Contents/MacOS and read their identity
# from this same Info.plist via `Bundle.main` (no separate XPC bundle anymore),
# so a single compatibility-version check on the app's own Info.plist covers
# all three.
if [[ -f "${compiled_app}/Contents/Info.plist" ]]; then
  if python3 - "${compiled_app}" <<'PY'
import plistlib
import sys
from pathlib import Path

app = Path(sys.argv[1])
try:
    app_info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
except (OSError, plistlib.InvalidFileException):
    raise SystemExit(0)
if app_info.get("PlayhouseStoreCompatibilityVersion") == "2":
    raise SystemExit(1)
raise SystemExit(0)
PY
  then
    compiled_bundle_is_compatible=0
  else
    compiled_bundle_is_compatible=1
  fi
fi
if [[ -d "${test_runner_product}" ]] &&
  [[ "${compiled_bundle_is_compatible}" == "1" ]] &&
  [[ "$(cat "${build_stamp}" 2>/dev/null || true)" == "${build_input_fingerprint}" ]]; then
  printf 'Reusing compiled UI test products; build inputs are unchanged.\n'
else
  printf 'Building UI tests once before per-case execution...\n'
  if [[ -d "${derived_data_dir}" ]] &&
    [[ "${compiled_bundle_is_compatible}" != "1" ]]; then
    printf 'Discarding stale compiled products with incompatible app metadata.\n'
    rm -rf -- "${derived_data_dir}"
  fi
  set +e
  caffeinate -d "${watchdog_command[@]}" "${ui_build_timeout_seconds}" \
    "${test_output_dir}/build-timeout.png" \
    xcodebuild build-for-testing "${base_test_arguments[@]}" \
    "PLAYHOUSE_APP_BUNDLE_IDENTIFIER=${app_bundle_identifier}" 2>&1 | tee "${build_log}"
  build_status="${PIPESTATUS[0]}"
  set -e
  if (( build_status != 0 )); then
    if (( build_status == 124 )); then
      printf 'UI build watchdog expired; the watchdog-owned build process group was terminated.\n' >&2
    fi
    printf 'UI test build-for-testing failed with exit %s; no cases were executed.\n' "${build_status}" >&2
    for ui_case in "${selected_cases[@]}"; do
      python3 "${dashboard_script}" finish --state-file "${dashboard_state}" \
        --exit-status "${build_status}" \
        --case "${ui_case}" >/dev/null 2>&1 || true
    done
    python3 "${dashboard_script}" finish --state-file "${dashboard_state}" \
      --exit-status "${build_status}" >/dev/null 2>&1 || true
    exit "${build_status}"
  fi
  mkdir -p "${derived_data_dir}"
  printf '%s\n' "${build_input_fingerprint}" > "${build_stamp}.tmp"
  mv -f "${build_stamp}.tmp" "${build_stamp}"
fi

# The update cases need apps the sandboxed runner can't make: whatever it writes is
# quarantined, so a copied app won't launch and its tools won't run, and it can't run
# xcrun to compile the release tool. Both are prepared here, outside the sandbox.
for ui_case in "${selected_cases[@]}"; do
  if [[ "${ui_case}" == test_update_* ]]; then
    PLAYHOUSE_RELEASE_TOOL_CACHE="${fixture_root}/release-tool" "${repository_root}/scripts/release-tool.sh" keygen >/dev/null
    python3 "${repository_root}/scripts/make-update-fixture.py" --source-app "${compiled_app}" \
      --stage-apps "${fixture_root}/update-apps" >/dev/null
    break
  fi
done

# One xcodebuild session runs every selected case: starting xcodebuild and the test
# runner costs about ten seconds per session, a quarter of a full run when each case
# had its own. XCTest's execution time allowance ends a stalled case by itself (it
# kills and relaunches the runner, and the remaining cases still run), so the outer
# watchdog only guards the whole session. PLAYHOUSE_UI_BATCH_SIZE splits the session
# when a smaller blast radius is wanted.
ui_test_timeout_seconds="${PLAYHOUSE_UI_TEST_TIMEOUT_SECONDS:-180}"
# XCTest clips a case's own executionTimeAllowance to the maximum, so the maximum is the longest
# allowance a case declares, read from the test sources, for that case to get the time it asks
# for; cases that declare none still get the default. The session watchdog adds each declared
# allowance's excess over twice the default.
ui_test_max_timeout_seconds=$(( ui_test_timeout_seconds * 2 ))
ui_test_extra_timeout_seconds=0
for declared_allowance in $(grep -rhoE 'executionTimeAllowance = [0-9]+' "${repository_root}/Playhouse/PlayhouseUITests" | grep -oE '[0-9]+$' || true); do
  if (( declared_allowance > ui_test_timeout_seconds * 2 )); then
    ui_test_extra_timeout_seconds=$(( ui_test_extra_timeout_seconds + declared_allowance - ui_test_timeout_seconds * 2 ))
  fi
  if (( declared_allowance > ui_test_max_timeout_seconds )); then ui_test_max_timeout_seconds="${declared_allowance}"; fi
done
batch_size="${PLAYHOUSE_UI_BATCH_SIZE:-${#selected_cases[@]}}"
if (( batch_size < 1 )); then batch_size=1; fi
batch_count=$(( (${#selected_cases[@]} + batch_size - 1) / batch_size ))
overall_failed=0
# The UI test runner is App Sandboxed, and the CLI it launches inherits that, so a
# daemon started by the CLI could not bind its socket. Start the bridge daemon
# from this unsandboxed script instead, and keep it alive for the whole run by
# holding one watcher connection (the daemon exits when its last one closes).
bridge_watcher_pid=""
# The daemon keeps the PLAYHOUSE_MUTE_SOUNDS it starts with, so the watcher that
# starts it must carry it for task status sounds to play at volume 0.
export PLAYHOUSE_MUTE_SOUNDS=1
# A daemon left from an earlier build would silently serve this run's requests.
pkill -f "${compiled_app}/Contents/MacOS/playhouse-daemon" 2>/dev/null || true
if [[ -x "${compiled_app}/Contents/MacOS/playhouse-cli" ]]; then
  # Reconnect whenever the watcher ends (a case that kills the daemon ends it too);
  # reconnecting also starts a fresh daemon.
  (
    # The watcher exits non-zero when its daemon dies; under `set -e` that must not end this loop.
    while true; do
      watcher_status=0
      PLAYHOUSE_BRIDGE_SERVICE_NAME="${app_bundle_identifier}.bridge" \
        "${compiled_app}/Contents/MacOS/playhouse-cli" conversation runtime --watch >/dev/null 2>"${test_output_dir}/bridge-watcher.err" || watcher_status=$?
      printf '%s watcher exited rc=%s: %s\n' "$(date +%H:%M:%S)" "${watcher_status}" "$(tail -c 300 "${test_output_dir}/bridge-watcher.err" | tr '\n' ' ')" >> "${test_output_dir}/bridge-watcher.log"
      sleep 1
    done
  ) &
  bridge_watcher_pid=$!
  trap 'pkill -P "${bridge_watcher_pid}" 2>/dev/null || true; kill "${bridge_watcher_pid}" 2>/dev/null || true; cleanup' EXIT
fi
run_started_marker="${test_output_dir}/.run-started"
touch "${run_started_marker}"
if [[ -n "${perf_harness}" ]]; then
  IFS=: read -r perf_sizes perf_runs perf_soak perf_idle <<< "${perf_harness}"
  perf_dir="${fixture_root}/perf"
  rm -rf "${perf_dir}"
  mkdir -p "${perf_dir}"
  cp "${repository_root}/scripts/linux/perf/fixture-layout.json" "${perf_dir}/"
  python3 "${repository_root}/scripts/perf/sample-processes.py" "${perf_dir}/samples.log" "${compiled_app}/Contents/MacOS" &
  perf_sampler_pid=$!
  # On every exit: the sampler stops (the VM stays up for later runs) and the logs reach the host.
  finish_perf() {
    kill "${perf_sampler_pid}" 2>/dev/null || true
    cp -R "${perf_dir}" "${test_output_dir}/perf" 2>/dev/null || true
    printf 'macOS performance reference logs: %s\n' "${test_output_dir}/perf"
  }
  trap 'finish_perf; pkill -P "${bridge_watcher_pid}" 2>/dev/null || true; kill "${bridge_watcher_pid}" 2>/dev/null || true; cleanup' EXIT
  # Each size seeds its board (about 10 minutes for the large one), then runs the scenarios,
  # the idle samples and the soak; the watchdog ends a stuck harness so it can't hold the VM.
  perf_timeout_seconds=$(( 1800 + perf_runs * 600 + perf_soak * 60 + perf_runs * perf_idle * 2 ))
  perf_status=0
  for perf_size in ${perf_sizes//,/ }; do
    printf '\nmacOS performance reference: %s fixture\n' "${perf_size}"
    set +e
    TEST_RUNNER_PLAYHOUSE_PERF_HARNESS=1 TEST_RUNNER_PLAYHOUSE_PERF_SIZE="${perf_size}" TEST_RUNNER_PLAYHOUSE_PERF_RUNS="${perf_runs}" \
      TEST_RUNNER_PLAYHOUSE_PERF_SOAK_MINUTES="${perf_soak}" TEST_RUNNER_PLAYHOUSE_PERF_IDLE_SECONDS="${perf_idle}" \
      caffeinate -d "${watchdog_command[@]}" "${perf_timeout_seconds}" "${test_output_dir}/perf-timeout-${perf_size}.png" \
      xcodebuild test-without-building "${base_test_arguments[@]}" \
      -resultBundlePath "${test_output_dir}/Playhouse-perf-${perf_size}.xcresult" -test-timeouts-enabled NO \
      -only-testing:PlayhouseUITests/PlayhouseUITests/testPerformanceHarness \
      "PLAYHOUSE_APP_BUNDLE_IDENTIFIER=${app_bundle_identifier}" 2>&1 | tail -40
    xcodebuild_status="${PIPESTATUS[0]}"
    set -e
    if (( xcodebuild_status != 0 )); then perf_status=1; fi
    pkill "${app_process[@]}" >/dev/null 2>&1 || true
    pkill "${runner_process[@]}" >/dev/null 2>&1 || true
  done
  exit "${perf_status}"
fi
for (( batch_index=0; batch_index<batch_count; batch_index++ )); do
  first_case=$(( batch_index * batch_size ))
  batch_cases=("${selected_cases[@]:first_case:batch_size}")
  batch_number=$(( batch_index + 1 ))
  batch_tag="$(printf '%02d' "${batch_number}")"
  result_bundle="${test_output_dir}/Playhouse-UI-batch-${batch_tag}.xcresult"
  summary_path="${test_output_dir}/test-summary-batch-${batch_tag}.json"
  dashboard_log="${test_output_dir}/xcodebuild-batch-${batch_tag}.log"
  test_arguments=(
    test-without-building "${base_test_arguments[@]}" -resultBundlePath "${result_bundle}"
    -test-timeouts-enabled YES
    -default-test-execution-time-allowance "${ui_test_timeout_seconds}"
    -maximum-test-execution-time-allowance "${ui_test_max_timeout_seconds}"
  )
  for ui_case in "${batch_cases[@]}"; do
    test_arguments+=("-only-testing:PlayhouseUITests/PlayhouseUITests/${ui_case}")
  done
  test_arguments+=("PLAYHOUSE_APP_BUNDLE_IDENTIFIER=${app_bundle_identifier}")

  printf '\nVisible UI batch %s/%s (%s cases): %s\n' \
    "${batch_number}" "${batch_count}" "${#batch_cases[@]}" "${batch_cases[*]}"
  set +e
  tracker_arguments=(track --state-file "${dashboard_state}" --log-file "${dashboard_log}")
  if (( dashboard_inline == 1 )); then
    tracker_arguments+=(--announce)
  fi
  # Whole-session backstop: twice every case's default allowance, the longer allowances some
  # cases declare, and runner relaunches.
  case_timeout_seconds=$(( ui_test_timeout_seconds * 2 * ${#batch_cases[@]} + ui_test_extra_timeout_seconds + 300 ))
  caffeinate -d "${watchdog_command[@]}" "${case_timeout_seconds}" \
    "${test_output_dir}/timeout-${batch_tag}.png" \
    xcodebuild "${test_arguments[@]}" 2>&1 \
    | python3 "${dashboard_script}" "${tracker_arguments[@]}"
  pipeline_status=("${PIPESTATUS[@]}")
  xcodebuild_status="${pipeline_status[0]}"
  dashboard_tracker_status="${pipeline_status[1]}"
  set -e

  if (( xcodebuild_status == 124 )); then
    printf 'UI case watchdog expired; the watchdog-owned XCTest process group was terminated.\n' >&2
  fi
  # XCTest teardown is skipped when the watchdog terminates xcodebuild. The
  # VM is dedicated to this run, so clean up the app and runner after every
  # case to prevent a timed-out case from contaminating the next one.
  pkill "${app_process[@]}" >/dev/null 2>&1 || true
  pkill "${runner_process[@]}" >/dev/null 2>&1 || true
  if (( host_live_run == 0 )); then
    pkill -x "Diagnostics Reporter" >/dev/null 2>&1 || true
  fi
  for _ in $(seq 1 20); do
    if ! pgrep "${app_process[@]}" >/dev/null 2>&1 &&
      ! pgrep "${runner_process[@]}" >/dev/null 2>&1; then
      break
    fi
    sleep 0.25
  done
  if pgrep "${app_process[@]}" >/dev/null 2>&1; then
    pkill -KILL "${app_process[@]}" >/dev/null 2>&1 || true
  fi
  if pgrep "${runner_process[@]}" >/dev/null 2>&1; then
    pkill -KILL "${runner_process[@]}" >/dev/null 2>&1 || true
  fi
  for _ in $(seq 1 8); do
    if ! pgrep "${app_process[@]}" >/dev/null 2>&1 &&
      ! pgrep "${runner_process[@]}" >/dev/null 2>&1; then
      break
    fi
    sleep 0.25
  done
  if pgrep "${app_process[@]}" >/dev/null 2>&1 ||
    pgrep "${runner_process[@]}" >/dev/null 2>&1; then
    printf 'Could not clean up the prior UI case processes before continuing.\n' >&2
    overall_failed=1
  fi

  summary_read_status=0
  if xcrun xcresulttool get test-results summary --path "${result_bundle}" > "${summary_path}"; then
    :
  else
    summary_read_status=$?
    printf "Could not read UI batch %s summary (xcodebuild exit %s).\n" "${batch_number}" "${xcodebuild_status}" >&2
  fi

  batch_finish_arguments=(finish --state-file "${dashboard_state}" --exit-status "${xcodebuild_status}")
  for ui_case in "${batch_cases[@]}"; do
    batch_finish_arguments+=(--case "${ui_case}")
  done
  if (( summary_read_status == 0 )); then
    batch_finish_arguments+=(--summary "${summary_path}")
  fi
  python3 "${dashboard_script}" "${batch_finish_arguments[@]}" >/dev/null

  if (( dashboard_tracker_status != 0 )); then
    printf 'The live dashboard could not read batch %s output; see %s.\n' "${batch_number}" "${dashboard_log}" >&2
    overall_failed=1
  fi
  if (( summary_read_status != 0 )); then
    overall_failed=1
  else
    batch_validation_status=0
    if python3 - "${summary_path}" "${xcodebuild_status}" "${#batch_cases[@]}" "${batch_number}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as summary_file:
    summary = json.load(summary_file)

result = summary.get("result")
total = summary.get("totalTestCount", 0)
passed = summary.get("passedTests", 0)
failed = summary.get("failedTests", 0)
skipped = summary.get("skippedTests", 0)
xcodebuild_status = int(sys.argv[2])
expected_count = int(sys.argv[3])
batch_number = sys.argv[4]
print(
    f"Visible UI batch {batch_number}: result={result}; total={total} (expected {expected_count}), "
    f"passed={passed}, failed={failed}, skipped={skipped}; xcodebuild exit={xcodebuild_status}"
)

failures = summary.get("testFailures", [])
automation_startup_failure = (
    total == 1
    and passed == 0
    and skipped == 0
    and failed == 1
    and any(
        "PlayhouseUITests-Runner" in failure.get("testName", "")
        and "failed to initialize for ui testing" in failure.get("failureText", "").lower()
        for failure in failures
    )
)
if xcodebuild_status != 0 or result != "Passed" or total != expected_count or failed != 0 or skipped != 0 or passed != total:
    for failure in failures:
        print(f"{failure.get('testName', 'Unknown test')}: {failure.get('failureText', '')}")
    if any("Timed out while enabling automation mode" in failure.get("failureText", "") for failure in failures):
        print(
            "XCTest could not start a UI case because macOS automation mode timed out. "
            "Check that the user session is unlocked and Xcode Helper is enabled under "
            "System Settings > Privacy & Security > Accessibility, then rerun scripts/test-ui.sh."
        )
    if automation_startup_failure:
        raise SystemExit(2)
    raise SystemExit(1)
PY
    then
      :
    else
      batch_validation_status=$?
      overall_failed=1
    fi
    if (( batch_validation_status == 2 )); then
      printf 'Stopping remaining UI batches because XCTest did not start any selected case; retrying would repeat the same system automation failure.\n' >&2
      break
    fi
  fi
done

# A failed case keeps its data directory, and the daemon logs its starts and exits, in the
# guest's /tmp, which the next run's VM restart clears. Keep this run's copies (the top-level
# files of each preserved `data/`, with Diagnostics.jsonl) with the run's artifacts.
if [[ "${PLAYHOUSE_UI_TART_GUEST:-0}" == "1" ]]; then
  while IFS= read -r -d '' preserved_case; do
    [[ -d "${preserved_case}/data" ]] || continue
    preserved_copy="${test_output_dir}/preserved-case-data/$(basename "${preserved_case}")"
    mkdir -p "${preserved_copy}"
    find "${preserved_case}/data" -mindepth 1 -maxdepth 1 -type f -exec cp -p {} "${preserved_copy}/" \; 2>/dev/null || true
  done < <(find /tmp/playhouse-ui-test-data -mindepth 1 -maxdepth 1 -type d -name 'PlayhouseUITests-*' -newer "${run_started_marker}" -print0 2>/dev/null)
  find "/private/tmp/playhouse-bridge/$(id -u)" -maxdepth 1 -type f -name '*.sock.log' -newer "${run_started_marker}" \
    -exec cp -p {} "${test_output_dir}/" \; 2>/dev/null || true
fi

if ! python3 - "${test_output_dir}" "${batch_count}" "${expected_count}" <<'PY'
import json
import pathlib
import sys

output_dir = pathlib.Path(sys.argv[1])
batch_count = int(sys.argv[2])
expected = int(sys.argv[3])
totals = {"totalTestCount": 0, "passedTests": 0, "failedTests": 0, "skippedTests": 0}
all_passed = True
for batch_number in range(1, batch_count + 1):
    summary_path = output_dir / f"test-summary-batch-{batch_number:02d}.json"
    try:
        with summary_path.open(encoding="utf-8") as summary_file:
            summary = json.load(summary_file)
    except (OSError, json.JSONDecodeError):
        print(f"UI batch {batch_number} has no readable xcresult summary.")
        all_passed = False
        continue
    all_passed = all_passed and summary.get("result") == "Passed"
    for key in totals:
        value = summary.get(key, 0)
        if not isinstance(value, int):
            all_passed = False
            value = 0
        totals[key] += value

print(
    "Aggregate xcresult counts: "
    f"total={totals['totalTestCount']} (expected {expected}), "
    f"passed={totals['passedTests']}, failed={totals['failedTests']}, "
    f"skipped={totals['skippedTests']}, batches={batch_count}"
)
if (
    not all_passed
    or totals["totalTestCount"] != expected
    or totals["passedTests"] != expected
    or totals["failedTests"] != 0
    or totals["skippedTests"] != 0
):
    raise SystemExit("Aggregate xcresult counts must include every selected UI case exactly once with no failures or skips.")
PY
then
  overall_failed=1
fi

python3 "${dashboard_script}" finish --state-file "${dashboard_state}" --exit-status "${overall_failed}" >/dev/null

python3 - "${dashboard_state}" "${expected_count}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as state_file:
    state = json.load(state_file)
summary = state.get("summary") or {}
expected = int(sys.argv[2])
print(
    f"Visible UI suite: result={summary.get('result')}; total={summary.get('total')} (expected {expected}), "
    f"passed={summary.get('passed')}, failed={summary.get('failed')}, skipped={summary.get('skipped')}, "
    f"not run={summary.get('not_run')}; batches={summary.get('batch_count')}"
)
if state.get("suite_status") != "passed" or summary.get("total") != expected or summary.get("passed") != expected:
    raise SystemExit("Every paired UI case must run and pass with no skips.")
PY

if (( overall_failed != 0 )); then
  exit 1
fi
if (( ${#ui_cases[@]} == 0 )); then
  printf 'Playhouse full visible UI suite passed across %s fresh serial Xcode sessions.\n' "${batch_count}"
else
  printf 'Playhouse focused UI cases passed across %s Xcode session(s): %s\n' "${batch_count}" "${ui_cases[*]}"
fi
