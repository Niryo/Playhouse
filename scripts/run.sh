#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [[ "$(uname -s)" == Linux ]]; then
  exec bash "${repository_root}/scripts/linux/run.sh" "$@"
fi
mode="${1:---native}"
if (( $# > 1 )) || [[ "$mode" != --native && "$mode" != --electron && "$mode" != --both ]]; then
  echo "Usage: scripts/run.sh [--native|--electron|--both]" >&2
  exit 2
fi
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"
derived_data_dir="${PLAYHOUSE_PROFILE_DERIVED_DATA}"
architecture="$(uname -m)"
app_bundle="${derived_data_dir}/Build/Products/Debug/Playhouse.app"
app_executable="${app_bundle}/Contents/MacOS/Playhouse"
launch_data_directory="$(playhouse_resolve_launch_data_directory)" || exit 2
worktree_label="$(git -C "${repository_root}" branch --show-current)"
if [[ -z "${worktree_label}" ]]; then
  worktree_label="$(basename "${repository_root}")"
fi

terminate_running_playhouse() {
  playhouse_stop_profile_processes "$1"
}

# Older builds placed the lowercase CLI at Contents/MacOS/playhouse. On the
# default case-insensitive macOS filesystem that replaced the GUI executable.
if [[ -f "${app_executable}" ]] && /usr/bin/strings "${app_executable}" | /usr/bin/grep -Fq 'Playhouse CLI (uses the XPC service bundled in Playhouse.app)'; then
  rm -f "${app_executable}"
fi

xcodebuild build -quiet \
  -project "${repository_root}/Playhouse.xcodeproj" \
  -scheme Playhouse \
  -configuration Debug \
  -destination "platform=macOS,arch=${architecture}" \
  -derivedDataPath "${derived_data_dir}" \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGN_IDENTITY=- \
  ARCHS="${architecture}" \
  ONLY_ACTIVE_ARCH=YES \
  PLAYHOUSE_APP_BUNDLE_IDENTIFIER="${PLAYHOUSE_PROFILE_BUNDLE_ID}"

app_executable_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${app_bundle}/Contents/Info.plist")"
app_executable="${app_bundle}/Contents/MacOS/${app_executable_name}"
cli_executable="${app_bundle}/Contents/MacOS/playhouse-cli"
if [[ ! -x "${app_executable}" ]]; then
  printf 'Playhouse app executable is missing: %s\n' "${app_executable}" >&2
  exit 1
fi
if [[ ! -x "${cli_executable}" ]]; then
  printf 'Playhouse CLI was not embedded: %s\n' "${cli_executable}" >&2
  exit 1
fi
if [[ "${app_executable}" -ef "${cli_executable}" ]]; then
  printf 'Playhouse CLI and app executable resolve to the same file: %s\n' "${app_executable}" >&2
  exit 1
fi
if [[ "$mode" != --native ]]; then
  cd "${repository_root}/electron"
  if [[ ! -x node_modules/.bin/electron || ! -x node_modules/.bin/electron-vite ]]; then
    pnpm install --frozen-lockfile
  fi
  pnpm build
fi

# Keep the running app open while xcodebuild runs, and close it only once the
# new build is ready, so the app is unavailable just for the restart itself.
# This single stop also covers a bridge daemon an agent turn or CLI call
# started on demand from the previous build during the build: that old daemon
# reopens the task store for each request with the old build's model, so it
# would miss columns the new build added, or keep writing a store the new build
# has moved away from. Stopping every instance of this worktree right before
# the launch lets the new app and daemon share one model.
terminate_running_playhouse "now that the new build is ready"
playhouse_clear_inherited_bridge_overrides
if [[ "$mode" != --electron ]]; then
  open -n \
    --env "PLAYHOUSE_DATA_DIRECTORY=${launch_data_directory}" \
    --env "PLAYHOUSE_WORKTREE_LABEL=${worktree_label}" \
    "${app_bundle}"
fi
if [[ "$mode" != --native ]]; then
  # Use the real bundle identity and tools. start.mjs creates an isolated test bundle.
  export PLAYHOUSE_BIN="${app_bundle}/Contents/MacOS"
  export PLAYHOUSE_ELECTRON_ID="${PLAYHOUSE_PROFILE_BUNDLE_ID}"
  export PLAYHOUSE_ELECTRON_PROFILE="${PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY} Electron/Shared/${PLAYHOUSE_PROFILE_KEY}"
  export PLAYHOUSE_DATA_DIRECTORY="${launch_data_directory}"
  export PLAYHOUSE_WORKTREE_LABEL="${worktree_label}"
  exec node_modules/.bin/electron .
fi
