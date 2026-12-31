#!/usr/bin/env bash
# Prepare the worktree launcher for the Electron-owned profile.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"
build_root="${PLAYHOUSE_PROFILE_DERIVED_DATA}"

mkdir -p "$build_root"
exec 9>"$build_root/build.lock"
flock 9
cd "$repository_root/app"
if [[ "${PLAYHOUSE_RUNTIME_BUILT:-}" != 1 ]]; then
  pnpm install --frozen-lockfile
  pnpm build
fi
bin="$build_root/electron-bin"
mkdir -p "$bin"
node --input-type=module - "$bin" <<'JS'
import { launcher } from './dev-bin.mjs'
const env = process.env
launcher(process.argv[2], {
  PLAYHOUSE_ELECTRON_ID: env.PLAYHOUSE_PROFILE_BUNDLE_ID,
  PLAYHOUSE_PROFILE_BUNDLE_ID: env.PLAYHOUSE_PROFILE_BUNDLE_ID,
  PLAYHOUSE_PROFILE_DATA_DIRECTORY: env.PLAYHOUSE_PROFILE_DATA_DIRECTORY,
  PLAYHOUSE_DATA_DIRECTORY: env.PLAYHOUSE_PROFILE_DATA_DIRECTORY,
  PLAYHOUSE_ELECTRON_PROFILE: env.PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY + ' Electron/Shared/' + env.PLAYHOUSE_PROFILE_KEY
})
JS
playhouse_write_linux_build_identity "$bin"
ln -sfn "$bin" "$PLAYHOUSE_PROFILE_APP_PATH"
