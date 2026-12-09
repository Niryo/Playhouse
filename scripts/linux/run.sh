#!/usr/bin/env bash
# scripts/run.sh on Linux: builds this worktree's GTK app with its own identity, then restarts it.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"
launch_data_directory="$(playhouse_resolve_launch_data_directory)" || exit 2
worktree_label="$(git -C "${repository_root}" branch --show-current 2>/dev/null || true)"
if [[ -z "${worktree_label}" ]]; then
  worktree_label="$(basename "${repository_root}")"
fi

terminate_running_playhouse() {
  playhouse_stop_profile_processes "$1"
}

bash "${repository_root}/scripts/linux/build-app.sh"

app_executable="${PLAYHOUSE_PROFILE_APP_PATH}/playhouse"
cli_executable="${PLAYHOUSE_PROFILE_APP_PATH}/playhouse-cli"
for executable in "${app_executable}" "${cli_executable}" "${PLAYHOUSE_PROFILE_APP_PATH}/playhouse-daemon"; do
  if [[ ! -x "${executable}" ]]; then
    printf 'Playhouse build is missing %s\n' "${executable}" >&2
    exit 1
  fi
done
# As on macOS, the running app stays open while the build runs and closes only once the new
# build is ready, stopping with it any daemon a CLI call started from the previous build meanwhile.
# The launched app inherits this script's environment, so a bridge override inherited from
# another Playhouse app is cleared right before it starts.
terminate_running_playhouse "now that the new build is ready"
playhouse_clear_inherited_bridge_overrides
setsid -f env "PLAYHOUSE_DATA_DIRECTORY=${launch_data_directory}" "PLAYHOUSE_WORKTREE_LABEL=${worktree_label}" \
  "${app_executable}" >>"${PLAYHOUSE_PROFILE_DERIVED_DATA}/app.log" 2>&1 </dev/null
