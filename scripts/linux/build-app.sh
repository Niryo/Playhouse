#!/usr/bin/env bash
# Builds this worktree's GTK app, CLI and daemon on Linux into its profile's build folder, gives
# them this worktree's identity (playhouse-identity.json) and links the profile's app path to them.
# scripts/linux/run.sh and scripts/playhouse.sh call it; the caller has loaded the app profile.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"
build_root="${PLAYHOUSE_PROFILE_DERIVED_DATA}"
source_copy="${build_root}/source"

# SwiftPM writes its lockfile beside Package.swift, so build from a copy with the Linux lockfile,
# as the Docker builds do; tar keeps modification times, so the build stays incremental.
mkdir -p "${source_copy}"
exec 9>"${build_root}/build.lock"
flock 9
tar -C "${repository_root}" --exclude='Playhouse/.build' --exclude='Playhouse/.swiftpm' -cf - Playhouse Vendor |
  tar -C "${source_copy}" -xf -
cp "${repository_root}/scripts/linux/Package.resolved" "${source_copy}/Playhouse/Package.resolved"

options=(--package-path "${source_copy}/Playhouse" --scratch-path "${build_root}/swiftpm" --force-resolved-versions)
for product in playhouse playhouse-cli playhouse-daemon; do
  swift build "${options[@]}" --product "${product}"
done
binaries="$(swift build "${options[@]}" --show-bin-path)"
ln -sfn "${source_copy}/Playhouse/Resources/PluginRuntime" "${binaries}/PluginRuntime"
bash "${repository_root}/scripts/linux/stage-desktop-assets.sh" "${source_copy}/Playhouse" \
  "${binaries}/Assets/PlayhouseLogo.png" "${binaries}/Assets/AppIcon.png"
playhouse_write_linux_build_identity "${binaries}"
ln -sfn "${binaries}" "${PLAYHOUSE_PROFILE_APP_PATH}"
