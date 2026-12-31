#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Headless runs use isolated fixtures and a cached build per worktree.
# Never take the shared UI/app lock here.
SECONDS=0
phase_start=0
phase="static"
report_phase() {
  printf 'E2E phase=%s elapsed_seconds=%s\n' "${phase}" "$((SECONDS - phase_start))" >&2
  phase_start=${SECONDS}
  phase="$1"
}
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"

selected_cases=()
while (( $# > 0 )); do
  case "$1" in
    --case)
      if (( $# < 2 )) || [[ "$2" == --* ]]; then
        printf 'Expected a bridge test case ID after --case.\n' >&2
        exit 2
      fi
      selected_cases+=("$2")
      shift 2
      ;;
    *)
      printf 'Unknown argument: %s\nUsage: %s [--case test_case_id]...\n' "$1" "$0" >&2
      exit 2
      ;;
  esac
done

test_output_dir="$(mktemp -d /tmp/playhouse-bridge.XXXXXX)"
test_output_dir="$(cd "$test_output_dir" && pwd -P)"
echo "$$" > "${test_output_dir}/.runner-pid"
cleanup() {
  local status=$?
  report_phase finished
  printf 'E2E total_seconds=%s exit_status=%s\n' "${SECONDS}" "${status}" >&2
  # A passing run has nothing to inspect, and each run's app data holds full
  # app copies from the update cases, so only failures keep their artifacts.
  if (( status == 0 )) && [[ "${PLAYHOUSE_E2E_KEEP_ARTIFACTS:-0}" != "1" ]]; then
    # A daemon idling out may still write under data/; a later run's prune
    # clears what is left rather than failing this passing run.
    if rm -rf -- "${test_output_dir}" 2>/dev/null; then
      printf 'Bridge test artifacts removed after a passing run (set PLAYHOUSE_E2E_KEEP_ARTIFACTS=1 to keep them).\n' >&2
    else
      printf 'Could not fully remove bridge test artifacts: %s\n' "${test_output_dir}" >&2
    fi
  else
    printf 'Bridge test artifacts: %s\n' "${test_output_dir}" >&2
  fi
}
trap cleanup EXIT
# A failed run's artifacts stay for inspection; earlier runs past the
# retention window are dropped so they do not pile up in /tmp.
python3 "${repository_root}/scripts/prune-test-artifacts.py" \
  --root "$(dirname "${test_output_dir}")" --prefix playhouse-bridge. --age-from mtime \
  --keep "$(basename "${test_output_dir}")"
python3 "${repository_root}/scripts/check-test-parity.py"
report_phase build
export PLAYHOUSE_TEST_BUILD=1
export PLAYHOUSE_ELECTRON_ID="${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.$(uuidgen)"
unset PLAYHOUSE_BRIDGE_SOCKET_PATH PLAYHOUSE_CLI_EXECUTABLE ELECTRON_RUN_AS_NODE
e2e_bundle_identifier="$PLAYHOUSE_ELECTRON_ID"
service_name="${e2e_bundle_identifier}.bridge"
electron_root="${repository_root}/app"
electron_path="$electron_root/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron"
cli_path="$electron_root/out/runtime/cli/playhouse-cli"
(
  cd "$electron_root"
  pnpm install --frozen-lockfile
  if [[ ! -x "$electron_path" ]]; then node node_modules/electron/install.js; fi
  pnpm build
  pnpm check
  pnpm test:wire
  pnpm test:core
)
report_phase fixture
data_root="${test_output_dir}/data"
fixture_root="${test_output_dir}/fixtures"
bridge_log="${test_output_dir}/bridge-tests.log"

python3 "${repository_root}/scripts/prepare-e2e-fixture.py" --fixture-root "${fixture_root}"
if [[ ! -x "${cli_path}" ]]; then
  printf 'The app build did not produce its bundled CLI at %s.\n' "${cli_path}" >&2
  exit 1
fi

bridge_arguments=(
  "${repository_root}/scripts/test-bridge.py"
  --electron "$electron_path"
  --cli "${cli_path}"
  --fixture-root "${fixture_root}"
  --data-root "${data_root}"
  --service-name "${service_name}"
)
if (( ${#selected_cases[@]} > 0 )); then
  for selected_case in "${selected_cases[@]}"; do
    bridge_arguments+=(--case "${selected_case}")
  done
fi

# The self-update checks must distinguish a running window from its CLI. Use the
# signed package for these cases and inspect the same package for artwork.
package_cases=" test_app_override_rejects_incompatible_bundles test_worktree_app_profiles_isolate_identity_and_store test_schedule_one_time_task_fires_when_due test_service_reports_bridge_version test_update_installs_over_its_own_app_and_daemon test_update_restart_now_keeps_claude_turn_running test_update_restart_now_keeps_codex_turn_running "
needs_package=0
if (( ${#selected_cases[@]} == 0 )); then
  needs_package=1
else
  for selected_case in "${selected_cases[@]}"; do
    if [[ "$selected_case" == test_update_* || "$package_cases" == *" $selected_case "* ]]; then needs_package=1; fi
  done
fi
if (( needs_package )); then
  report_phase package
  (
    cd "$repository_root/app"
    PLAYHOUSE_ELECTRON_TEST_ID="$e2e_bundle_identifier" \
      CSC_IDENTITY_AUTO_DISCOVERY=false pnpm exec electron-builder --config electron-builder.cjs \
      --mac --dir -c.directories.output="$test_output_dir/package"
  )
  packages=("$test_output_dir"/package/*/Playhouse.app)
  [[ ${#packages[@]} == 1 && -x "${packages[0]}/Contents/MacOS/Playhouse" ]]
  export PLAYHOUSE_TEST_PACKAGE="${packages[0]}"
fi

report_phase cases
# Task status sounds play at volume 0 in every CLI call and daemon the suite starts.
export PLAYHOUSE_MUTE_SOUNDS=1
set +e
python3 "${bridge_arguments[@]}" 2>&1 | tee "${bridge_log}"
bridge_status="${PIPESTATUS[0]}"
set -e
if (( bridge_status != 0 )); then
  printf 'The CLI/XPC bridge suite failed; full output: %s\n' "${bridge_log}" >&2
  exit "${bridge_status}"
fi

printf 'Playhouse CLI/XPC bridge verification passed without launching the UI.\n'
