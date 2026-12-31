#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if (( $# )); then echo "Usage: scripts/run.sh" >&2; exit 2; fi
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"
launch_data_directory="$(playhouse_resolve_launch_data_directory)" || exit 2
worktree_label="$(git -C "${repository_root}" branch --show-current)"
if [[ -z "${worktree_label}" ]]; then
  worktree_label="$(basename "${repository_root}")"
fi

terminate_running_playhouse() {
  playhouse_stop_profile_processes "$1"
}

if [[ "$PLAYHOUSE_PROFILE_PLATFORM" == linux ]]; then
  export PLAYHOUSE_BIN="$PLAYHOUSE_PROFILE_APP_PATH"
else
  export PLAYHOUSE_BIN="$PLAYHOUSE_PROFILE_APP_PATH/Contents/MacOS"
fi
cd "$repository_root/app"
pnpm install --frozen-lockfile
pnpm build
if [[ "$PLAYHOUSE_PROFILE_PLATFORM" == linux ]]; then
  PLAYHOUSE_RUNTIME_BUILT=1 bash ../scripts/linux/build-app.sh
else
  PLAYHOUSE_RUNTIME_BUILT=1 bash ../scripts/build-bridge.sh
fi
export PLAYHOUSE_ELECTRON_ID="${PLAYHOUSE_PROFILE_BUNDLE_ID}"
export PLAYHOUSE_ELECTRON_PROFILE="${PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY} Electron/Shared/${PLAYHOUSE_PROFILE_KEY}"
export PLAYHOUSE_DATA_DIRECTORY="${launch_data_directory}"
export PLAYHOUSE_WORKTREE_LABEL="${worktree_label}"
runtime=node_modules/.bin/electron
if [[ "$PLAYHOUSE_PROFILE_PLATFORM" != linux ]]; then
  runtime="$(bash ../scripts/dev-runtime-mac.sh "$PLAYHOUSE_ELECTRON_ID")"
fi
terminate_running_playhouse "now that the new build is ready"
playhouse_clear_inherited_bridge_overrides
exec "$runtime" .
