#!/usr/bin/env bash
set -euo pipefail

repository_root="${SRCROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"
TARGET_BUILD_DIR="${1:-${PLAYHOUSE_PROFILE_DERIVED_DATA}/Build/Products/Debug}"
PRODUCT_BUNDLE_IDENTIFIER="${2:-${PLAYHOUSE_PROFILE_BUNDLE_ID}}"
playhouse_verify_build_identity "$PRODUCT_BUNDLE_IDENTIFIER"
app_contents="$TARGET_BUILD_DIR/Playhouse.app/Contents"
app_macos="$app_contents/MacOS"
cli_executable="$app_macos/playhouse-cli"
architecture="$(uname -m)"
daemon_executable="$app_macos/playhouse-daemon"
deployment_target="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
debug_flags=()
if [[ "${CONFIGURATION:-Debug}" == "Debug" ]]; then
  debug_flags=(-D DEBUG)
fi
# The tools follow the app's own SWIFT_OPTIMIZATION_LEVEL, which Xcode passes to this
# phase, so the app and its daemon and CLI are always built alike. Run outside Xcode,
# Debug is unoptimized like the project's Debug configuration, since the optimizer
# more than triples the time to compile these shared sources.
if [[ -n "${SWIFT_OPTIMIZATION_LEVEL:-}" ]]; then
  optimization_flag="${SWIFT_OPTIMIZATION_LEVEL}"
elif [[ "${CONFIGURATION:-Debug}" == "Debug" ]]; then
  optimization_flag=-Onone
else
  optimization_flag=-O
fi

mkdir -p "${app_macos}"

# The scheduler LaunchAgent, which fires scheduled tasks while the app is closed.
python3 "${repository_root}/scripts/write-scheduler-agent.py" "${app_contents}" "${PRODUCT_BUNDLE_IDENTIFIER:-com.playhouse.app}"

mkdir -p "$app_contents/Resources"
rsync -a --delete "$repository_root/Playhouse/Resources/PluginRuntime/" "$app_contents/Resources/PluginRuntime/"
python3 - "$app_contents/Info.plist" "$PRODUCT_BUNDLE_IDENTIFIER" <<'PYINFO'
import plistlib, sys
with open(sys.argv[1], 'wb') as stream:
    plistlib.dump(dict(CFBundleIdentifier=sys.argv[2], CFBundleName="Playhouse",
                      CFBundleExecutable="playhouse-cli", CFBundleVersion="1",
                      CFBundleShortVersionString="0.1.0", CFBundlePackageType="APPL"), stream)
PYINFO

core_sources=()
while IFS= read -r source; do
  core_sources+=("${source}")
done < <(find "${repository_root}/Playhouse/Core" -name '*.swift' -type f | LC_ALL=C sort)
if (( ${#core_sources[@]} == 0 )); then
  printf 'No PlayhouseCore sources found in %s\n' "${repository_root}/Playhouse/Core" >&2
  exit 1
fi
daemon_sources=(
  "${repository_root}/Playhouse/Bridge/DaemonMain.swift"
  "${repository_root}/Playhouse/Bridge/MacPlatformServices.swift"
)

# Reuse the compiled core for the CLI as well. Both tools must use the
# same diagnostics writer and rotation lock as the app.
cli_sources=(
  "${repository_root}/Playhouse/CLI/BridgeClient.swift"
  "${repository_root}/Playhouse/CLI/PlayhouseCLI.swift"
  "${repository_root}/Playhouse/CLI/PlayhouseCLIParsing.swift"
  "${repository_root}/Playhouse/CLI/PlayhouseCLIUtilities.swift"
)

# The daemon compiles the app's sources as one Swift 5 module, so GRDB (a Swift 6
# package) is linked as its own prebuilt static module. Its output path embeds
# the GRDB source fingerprint.
grdb_module="$("${repository_root}/scripts/build-grdb.sh" "${architecture}" "${deployment_target}" "${sdk}")"

bridge_stamp="${TARGET_BUILD_DIR}/.playhouse-bridge-build-stamp"
bridge_inputs=(
  "${BASH_SOURCE[0]}"
  "${grdb_module}"
  "${core_sources[@]}"
  "${daemon_sources[@]}"
  "${repository_root}/Playhouse/Bridge/SandboxCheck.h"
  "${cli_sources[@]}"
  "${architecture}-apple-macosx${deployment_target}"
  "${sdk}"
  "$(xcrun --sdk macosx swiftc -version)"
  "${CONFIGURATION:-Debug}"
  "${optimization_flag}"
  "${MARKETING_VERSION:-1.0}"
  "${CURRENT_PROJECT_VERSION:-1}"
  "${PLAYHOUSE_PROFILE_ROOT}"
)
bridge_fingerprint="$(
  {
    for input in "${bridge_inputs[@]}"; do
      if [[ -f "${input}" ]]; then
        shasum -a 256 "${input}"
      else
        printf '%s\n' "${input}"
      fi
    done
  } | shasum -a 256 | awk '{print $1}'
)"

# The executables read identity at runtime. Keep one stamp for the actual
# pair in this products directory and refresh bundle metadata on every build.
if [[ -x "${cli_executable}" && -x "${daemon_executable}" &&
      -f "${bridge_stamp}" && "$(cat "${bridge_stamp}")" == "${bridge_fingerprint}" ]]; then
  printf 'Reusing unchanged embedded bridge tools in %s\n' "${app_contents}"
else
rm -f "${bridge_stamp}"
core_module="$(mktemp -d "${TARGET_TEMP_DIR:-${TMPDIR:-/tmp}}/playhouse-core.XXXXXX")"
trap 'rm -rf "${core_module}"' EXIT
xcrun --sdk macosx swiftc ${PLAYHOUSE_E2E_JOBS:+"-j${PLAYHOUSE_E2E_JOBS}"} \
  -parse-as-library \
  -swift-version 5 \
  -module-name PlayhouseCore \
  -package-name playhouse \
  -target "${architecture}-apple-macosx${deployment_target}" \
  -sdk "${sdk}" \
  "${optimization_flag}" \
  ${debug_flags[@]+"${debug_flags[@]}"} \
  -I "${grdb_module}" \
  -I "${repository_root}/Vendor/GRDB.swift/Sources/GRDBSQLite" \
  -emit-module \
  -emit-module-path "${core_module}/PlayhouseCore.swiftmodule" \
  -emit-library -static \
  -o "${core_module}/libPlayhouseCore.a" \
  "${core_sources[@]}"

xcrun --sdk macosx swiftc ${PLAYHOUSE_E2E_JOBS:+"-j${PLAYHOUSE_E2E_JOBS}"} \
  -swift-version 5 \
  -package-name playhouse \
  -target "${architecture}-apple-macosx${deployment_target}" \
  -sdk "${sdk}" \
  "${optimization_flag}" \
  ${debug_flags[@]+"${debug_flags[@]}"} \
  -framework Foundation \
  -framework AppKit \
  -framework ServiceManagement \
  -framework JavaScriptCore \
  -framework Security \
  -I "${core_module}" \
  -L "${core_module}" \
  -lPlayhouseCore \
  -I "${grdb_module}" \
  -I "${repository_root}/Vendor/GRDB.swift/Sources/GRDBSQLite" \
  -L "${grdb_module}" \
  -lGRDB \
  -import-objc-header "${repository_root}/Playhouse/Bridge/SandboxCheck.h" \
  "${daemon_sources[@]}" \
  -o "${daemon_executable}"

xcrun --sdk macosx swiftc ${PLAYHOUSE_E2E_JOBS:+"-j${PLAYHOUSE_E2E_JOBS}"} \
  -swift-version 5 \
  -target "${architecture}-apple-macosx${deployment_target}" \
  -sdk "${sdk}" \
  "${optimization_flag}" \
  ${debug_flags[@]+"${debug_flags[@]}"} \
  -package-name playhouse \
  -framework Foundation \
  -framework Security \
  -framework JavaScriptCore \
  -I "${core_module}" \
  -L "${core_module}" \
  -lPlayhouseCore \
  -I "${grdb_module}" \
  -I "${repository_root}/Vendor/GRDB.swift/Sources/GRDBSQLite" \
  -L "${grdb_module}" \
  -lGRDB \
  -Xlinker -dead_strip \
  "${cli_sources[@]}" \
  -o "${cli_executable}"


chmod 755 "${cli_executable}" "${daemon_executable}"
codesign --force --sign - --timestamp=none "${cli_executable}"
codesign --force --sign - --timestamp=none "${daemon_executable}"
printf '%s\n' "${bridge_fingerprint}" > "${bridge_stamp}"
printf 'Embedded playhouse CLI and bridge daemon in %s\n' "${app_contents}"
fi

# Checked without launching the selected executable, including overrides. Only
# the app's own Info.plist needs stamping now: the daemon and the CLI both
# resolve their identity from it via `Bundle.main`, since both live flat under
# this same bundle's Contents/MacOS, unlike the XPC service this replaced
# (which needed its own bundle and its own stamped Info.plist).
python3 - "${app_contents}/Info.plist" "${PLAYHOUSE_PROFILE_ROOT}" <<'PYMETA'
import plistlib
import sys
path, worktree = sys.argv[1:3]
with open(path, 'rb') as stream:
    info = plistlib.load(stream)
info['PlayhouseStoreCompatibilityVersion'] = '2'
info['PlayhouseSourceWorktree'] = worktree
with open(path, 'wb') as stream:
    plistlib.dump(info, stream)
PYMETA
