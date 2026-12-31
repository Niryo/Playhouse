#!/usr/bin/env bash
set -euo pipefail

# Source this file and call playhouse_load_app_profile from launch scripts.
# Running it directly prints the profile for diagnostics and test fixtures.
playhouse_load_app_profile() {
  local requested_root="${1:?Expected a Playhouse source worktree path}"
  local common_git_dir primary_root profile_hash
  PLAYHOUSE_PROFILE_ROOT="$(cd "${requested_root}" && pwd -P)"
  if [[ -n "${PLAYHOUSE_SOURCE_CHECKOUT:-}" &&
        "${PLAYHOUSE_PROFILE_ROOT}" == "$(cd "${PLAYHOUSE_SOURCE_CHECKOUT}" 2>/dev/null && pwd -P)" ]]; then
    # A Linux Docker run copies or mounts the checkout without usable Git metadata, so the host
    # names the worktree it came from and that worktree's primary checkout
    # (scripts/linux/source-worktree.sh); the build is then that worktree's.
    if [[ -z "${PLAYHOUSE_SOURCE_WORKTREE:-}" || -z "${PLAYHOUSE_SOURCE_PRIMARY_WORKTREE:-}" ]]; then
      printf 'PLAYHOUSE_SOURCE_CHECKOUT needs PLAYHOUSE_SOURCE_WORKTREE and PLAYHOUSE_SOURCE_PRIMARY_WORKTREE.\n' >&2
      return 1
    fi
    PLAYHOUSE_PROFILE_ROOT="${PLAYHOUSE_SOURCE_WORKTREE}"
    primary_root="${PLAYHOUSE_SOURCE_PRIMARY_WORKTREE}"
  else
    common_git_dir="$(git -C "${PLAYHOUSE_PROFILE_ROOT}" rev-parse --git-common-dir)"
    if [[ "${common_git_dir}" != /* ]]; then
      common_git_dir="${PLAYHOUSE_PROFILE_ROOT}/${common_git_dir}"
    fi
    common_git_dir="$(cd "${common_git_dir}" && pwd -P)"
    primary_root="$(cd "${common_git_dir}/.." && pwd -P)"
  fi

  if [[ "$(uname -s)" == Linux ]]; then
    PLAYHOUSE_PROFILE_PLATFORM="linux"
    # The app's XDG data folder (PlayhouseAppIdentity.linuxDataDirectory), which ignores a relative XDG_DATA_HOME.
    if [[ "${XDG_DATA_HOME:-}" == /* ]]; then
      PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY="${XDG_DATA_HOME%/}/playhouse"
    else
      PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY="${HOME}/.local/share/playhouse"
    fi
    if [[ "${XDG_CACHE_HOME:-}" == /* ]]; then
      PLAYHOUSE_PROFILE_DERIVED_DATA="${XDG_CACHE_HOME%/}/playhouse/build"
    else
      PLAYHOUSE_PROFILE_DERIVED_DATA="${HOME}/.cache/playhouse/build"
    fi
  else
    PLAYHOUSE_PROFILE_PLATFORM="macos"
    PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY="${HOME}/Library/Application Support/Playhouse"
    PLAYHOUSE_PROFILE_DERIVED_DATA="${TMPDIR:-/tmp}"
    PLAYHOUSE_PROFILE_DERIVED_DATA="${PLAYHOUSE_PROFILE_DERIVED_DATA%/}/Playhouse-DerivedData"
  fi

  if [[ "${PLAYHOUSE_PROFILE_ROOT}" == "${primary_root}" ]]; then
    PLAYHOUSE_PROFILE_KIND="primary"
    PLAYHOUSE_PROFILE_KEY="primary"
    PLAYHOUSE_PROFILE_BUNDLE_ID="com.playhouse.app"
    PLAYHOUSE_PROFILE_DATA_DIRECTORY="${PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY}"
  else
    if command -v shasum >/dev/null; then
      profile_hash="$(printf '%s' "${PLAYHOUSE_PROFILE_ROOT}" | shasum -a 256 | cut -c 1-16)"
    else
      profile_hash="$(printf '%s' "${PLAYHOUSE_PROFILE_ROOT}" | sha256sum | cut -c 1-16)"
    fi
    PLAYHOUSE_PROFILE_KIND="linked"
    PLAYHOUSE_PROFILE_KEY="w${profile_hash}"
    PLAYHOUSE_PROFILE_BUNDLE_ID="com.playhouse.app.worktree.${PLAYHOUSE_PROFILE_KEY}"
    if [[ "${PLAYHOUSE_PROFILE_PLATFORM}" == linux ]]; then
      PLAYHOUSE_PROFILE_DERIVED_DATA="${PLAYHOUSE_PROFILE_DERIVED_DATA}-${PLAYHOUSE_PROFILE_KEY}"
    else
      PLAYHOUSE_PROFILE_DERIVED_DATA="${TMPDIR:-/tmp}"
      PLAYHOUSE_PROFILE_DERIVED_DATA="${PLAYHOUSE_PROFILE_DERIVED_DATA%/}/Playhouse-DerivedData-${PLAYHOUSE_PROFILE_KEY}"
    fi
    PLAYHOUSE_PROFILE_DATA_DIRECTORY="${PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY}/Worktrees/${PLAYHOUSE_PROFILE_KEY}"
  fi
  PLAYHOUSE_PROFILE_LOG_FILE="${PLAYHOUSE_PROFILE_DATA_DIRECTORY}/Diagnostics.jsonl"
  PLAYHOUSE_PROFILE_WORKTREE_ROOT="${PLAYHOUSE_PROFILE_DATA_DIRECTORY}/task-worktrees"
  PLAYHOUSE_PROFILE_BRIDGE_ID="${PLAYHOUSE_PROFILE_BUNDLE_ID}.bridge"
  # The built app is a macOS bundle or a Linux runtime directory with the CLI and
  # playhouse-identity.json.
  if [[ "${PLAYHOUSE_PROFILE_PLATFORM}" == linux ]]; then
    PLAYHOUSE_PROFILE_APP_PATH="${PLAYHOUSE_PROFILE_DERIVED_DATA}/app"
  else
    PLAYHOUSE_PROFILE_APP_PATH="${PLAYHOUSE_PROFILE_DERIVED_DATA}/Build/Products/Debug/Playhouse.app"
  fi
  export PLAYHOUSE_PROFILE_ROOT PLAYHOUSE_PROFILE_KIND PLAYHOUSE_PROFILE_KEY PLAYHOUSE_PROFILE_PLATFORM
  export PLAYHOUSE_PROFILE_BUNDLE_ID PLAYHOUSE_PROFILE_BRIDGE_ID PLAYHOUSE_PROFILE_DERIVED_DATA PLAYHOUSE_PROFILE_APP_PATH
  export PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY PLAYHOUSE_PROFILE_DATA_DIRECTORY PLAYHOUSE_PROFILE_LOG_FILE
  export PLAYHOUSE_PROFILE_WORKTREE_ROOT
}

# Write the identity a Linux build carries beside its binaries, the counterpart of the macOS
# Info.plist keys (PlayhouseAppIdentity.LinuxBuildIdentity reads it). A test build passes its
# own application identifier, which must extend this profile's with .e2e.
playhouse_write_linux_build_identity() {
  local directory="${1:?Expected the binary folder of a build}"
  local application_id="${2:-${PLAYHOUSE_PROFILE_BUNDLE_ID}}"
  if [[ "${application_id}" != "${PLAYHOUSE_PROFILE_BUNDLE_ID}" &&
        "${application_id}" != "${PLAYHOUSE_PROFILE_BUNDLE_ID}".e2e.* ]]; then
    printf 'Application ID %s does not belong to this worktree profile (%s).\n' "${application_id}" "${PLAYHOUSE_PROFILE_BUNDLE_ID}" >&2
    return 1
  fi
  python3 - "${directory}" "${application_id}" <<'PY'
import json
import os
import sys
from pathlib import Path

directory, application_id = Path(sys.argv[1]), sys.argv[2]
key = os.environ["PLAYHOUSE_PROFILE_KEY"]
identity = {
    "applicationIdentifier": application_id,
    "bridgeIdentifier": application_id + ".bridge",
    "worktreeKey": None if key == "primary" else key,
    "dataDirectory": os.environ["PLAYHOUSE_PROFILE_DATA_DIRECTORY"],
    "sourceWorktree": os.environ["PLAYHOUSE_PROFILE_ROOT"],
    "storeCompatibilityVersion": "2",
}
target = directory / "playhouse-identity.json"
staged = directory / ".playhouse-identity.json.tmp"
staged.write_text(json.dumps(identity, indent=2, sort_keys=True) + "\n", encoding="utf-8")
staged.chmod(0o644)
# Replace rather than rewrite, so a snapshot hard-linked to an older build keeps its own file.
staged.replace(target)
PY
}

playhouse_transcript_benchmark_key() {
  printf 'transcript-benchmark:%s' "${PLAYHOUSE_PROFILE_ROOT}" | shasum -a 256 | cut -c1-16 | sed 's/^/w/'
}

playhouse_verify_build_identity() {
  # The Release benchmark imports real fixture data. Its profile must remain
  # distinct even in the primary checkout.
  if [[ " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " == *" PLAYHOUSE_TRANSCRIPT_BENCHMARK "* &&
        "$1" == "com.playhouse.app.worktree.$(playhouse_transcript_benchmark_key)" ]]; then
    return 0
  fi
  local bundle_id="${1:?Expected the app bundle identifier}"
  if [[ "${bundle_id}" == "${PLAYHOUSE_PROFILE_BUNDLE_ID}" ||
        "${bundle_id}" == "${PLAYHOUSE_PROFILE_BUNDLE_ID}".e2e.* ]]; then
    return 0
  fi
  printf 'Bundle ID %s does not match this worktree profile (%s). Build with scripts/run.sh or pass PLAYHOUSE_APP_BUNDLE_IDENTIFIER=%s.\n' \
    "${bundle_id}" "${PLAYHOUSE_PROFILE_ROOT}" "${PLAYHOUSE_PROFILE_BUNDLE_ID}" >&2
  return 1
}

# Print the data directory a launcher should give this profile's app. Agent
# sessions inherit PLAYHOUSE_DATA_DIRECTORY from the Playhouse app that started
# them, so another app's own profile directory is replaced with this one.
# Any other foreign override is rejected, because the app refuses to open it.
playhouse_resolve_launch_data_directory() {
  local requested="${PLAYHOUSE_DATA_DIRECTORY:-}"
  local playhouse_support="${PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY}"
  local worktree_key
  while [[ "${requested}" == */ && "${requested}" != / ]]; do
    requested="${requested%/}"
  done
  if [[ -z "${requested}" || "${requested}" == "${PLAYHOUSE_PROFILE_DATA_DIRECTORY}" ]]; then
    printf '%s\n' "${PLAYHOUSE_PROFILE_DATA_DIRECTORY}"
    return 0
  fi
  worktree_key="${requested#"${playhouse_support}/Worktrees/"}"
  if [[ "${requested}" == "${playhouse_support}" ||
        ( "${worktree_key}" != "${requested}" && "${worktree_key}" =~ ^w[0-9a-f]{16}$ ) ]]; then
    printf 'Ignoring PLAYHOUSE_DATA_DIRECTORY inherited from another Playhouse app (%s); using this worktree’s data directory.\n' \
      "${requested}" >&2
    printf '%s\n' "${PLAYHOUSE_PROFILE_DATA_DIRECTORY}"
    return 0
  fi
  printf 'run.sh uses this worktree’s isolated data directory; PLAYHOUSE_DATA_DIRECTORY points elsewhere (%s).\n' \
    "${requested}" >&2
  return 2
}

# Agent sessions also inherit the starting app's socket through
# PLAYHOUSE_BRIDGE_SERVICE_NAME and PLAYHOUSE_BRIDGE_SOCKET_PATH, and `open -n`
# hands the launched app the caller's whole environment. A window launched with
# them would send this worktree's data directory to that other app's worker, and
# every bridge request would fail with "cannot open another app's task store".
# Clear any bridge override that does not name this worktree's own bridge.
playhouse_clear_inherited_bridge_overrides() {
  local service="${PLAYHOUSE_BRIDGE_SERVICE_NAME:-}"
  if [[ -n "${service}" && "${service}" != "${PLAYHOUSE_PROFILE_BRIDGE_ID}" ]]; then
    printf 'Ignoring PLAYHOUSE_BRIDGE_SERVICE_NAME inherited from another Playhouse app (%s); using this worktree’s bridge.\n' \
      "${service}" >&2
    unset PLAYHOUSE_BRIDGE_SERVICE_NAME
    service=""
  fi
  # A socket path only belongs with this worktree's own service name.
  if [[ -n "${PLAYHOUSE_BRIDGE_SOCKET_PATH:-}" && -z "${service}" ]]; then
    printf 'Ignoring PLAYHOUSE_BRIDGE_SOCKET_PATH inherited from another Playhouse app (%s).\n' \
      "${PLAYHOUSE_BRIDGE_SOCKET_PATH}" >&2
    unset PLAYHOUSE_BRIDGE_SOCKET_PATH
  fi
}

# Match this checkout only, including old native processes left by an upgrade.
playhouse_profile_processes() {
  local app_bundle="${PLAYHOUSE_PROFILE_APP_PATH}"
  local process_name process_id process_command process_prefix
  # Resolve pnpm symlinks before matching the main process in this checkout.
  local runtime="$PLAYHOUSE_PROFILE_ROOT/app/node_modules/electron/dist"
  if [[ "$PLAYHOUSE_PROFILE_PLATFORM" == linux ]]; then
    runtime="$runtime/electron"
  else
    runtime="$PLAYHOUSE_PROFILE_ROOT/app/node_modules/.cache/dev-$PLAYHOUSE_PROFILE_BUNDLE_ID/Playhouse.app/Contents/MacOS/Electron"
  fi
  local cli_runtime="$PLAYHOUSE_PROFILE_ROOT/app/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron"
  if [[ "$PLAYHOUSE_PROFILE_PLATFORM" == linux ]]; then cli_runtime="$runtime"; fi
  if [[ -x "$runtime" || -x "$cli_runtime" ]]; then
    local resolved cli_resolved
    cli_resolved="$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$cli_runtime")"
    resolved="$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$runtime")"
    while IFS= read -r process_id; do
      process_command="$(ps -ww -p "$process_id" -o command= 2>/dev/null || true)"
      if [[ "$process_command" == "$resolved ." || "$process_command" == "$runtime ." ||
            "$process_command" == "$cli_resolved $PLAYHOUSE_PROFILE_ROOT/app --from-cli" ||
            "$process_command" == "$cli_runtime $PLAYHOUSE_PROFILE_ROOT/app --from-cli" ]]; then
        printf '%s\n' "$process_id"
      fi
    done < <(pgrep -ix electron || true)
  fi
  if [[ "${PLAYHOUSE_PROFILE_PLATFORM}" == linux ]]; then
    # The binaries run from SwiftPM's folder inside the profile's build folder, whatever links to it.
    process_prefix="$(cd "${PLAYHOUSE_PROFILE_DERIVED_DATA}" 2>/dev/null && pwd -P)/" || return 0
    # Linux process names are limited to 15 bytes. Verify the full executable
    # path after looking up both process names.
    for process_name in playhouse playhouse-daemo; do
      while IFS= read -r process_id; do
        [[ -n "${process_id}" ]] || continue
        process_command="$(readlink "/proc/${process_id}/exe" 2>/dev/null || true)"
        if [[ "${process_command}" == "${process_prefix}"* ]]; then
          printf '%s\n' "${process_id}"
        fi
      done < <(pgrep -x "${process_name}" || true)
    done
    return 0
  fi
  if [[ "${app_bundle}" == /private/var/* ]]; then
    app_bundle="/var/${app_bundle#/private/var/}"
  fi
  for process_name in Playhouse playhouse-daemon; do
    while IFS= read -r process_id; do
      [[ -n "${process_id}" ]] || continue
      process_command="$(ps -p "${process_id}" -o command= 2>/dev/null || true)"
      if [[ "${process_command}" == /private/var/* ]]; then
        process_command="/var/${process_command#/private/var/}"
      fi
      if [[ "${process_command}" == "${app_bundle}/Contents/"* ]]; then
        printf '%s\n' "${process_id}"
      fi
    done < <(pgrep -x "${process_name}" || true)
  done
}

# Stop this worktree's app and any legacy processes, politely first.
playhouse_stop_profile_processes() {
  local reason="$1"
  local running_pids process_id attempt
  running_pids="$(playhouse_profile_processes)"
  if [[ -z "${running_pids}" ]]; then
    return
  fi

  printf 'Closing Playhouse instance(s) from this worktree %s...\n' "${reason}"
  while IFS= read -r process_id; do
    if [[ -n "${process_id}" ]]; then
      kill -TERM "${process_id}" 2>/dev/null || true
    fi
  done <<< "${running_pids}"

  for ((attempt = 0; attempt < 50; attempt++)); do
    if [[ -z "$(playhouse_profile_processes)" ]]; then
      return
    fi
    sleep 0.1
  done

  running_pids="$(playhouse_profile_processes)"
  if [[ -n "${running_pids}" ]]; then
    printf 'Playhouse did not exit after SIGTERM; forcing it to stop.\n' >&2
    while IFS= read -r process_id; do
      if [[ -n "${process_id}" ]]; then
        kill -KILL "${process_id}" 2>/dev/null || true
      fi
    done <<< "${running_pids}"

    for ((attempt = 0; attempt < 20; attempt++)); do
      if [[ -z "$(playhouse_profile_processes)" ]]; then
        return
      fi
      sleep 0.1
    done
    printf 'Could not stop the running Playhouse process(es).\n' >&2
    return 1
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if (( $# != 1 )); then
    printf 'Usage: %s <source-worktree>\n' "$0" >&2
    exit 2
  fi
  playhouse_load_app_profile "$1"
  python3 - <<'PY'
import json
import os
print(json.dumps({
    "root": os.environ["PLAYHOUSE_PROFILE_ROOT"],
    "kind": os.environ["PLAYHOUSE_PROFILE_KIND"],
    "platform": os.environ["PLAYHOUSE_PROFILE_PLATFORM"],
    "appPath": os.environ["PLAYHOUSE_PROFILE_APP_PATH"],
    "supportDirectory": os.environ["PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY"],
    "key": os.environ["PLAYHOUSE_PROFILE_KEY"],
    "bundleID": os.environ["PLAYHOUSE_PROFILE_BUNDLE_ID"],
    "bridgeID": os.environ["PLAYHOUSE_PROFILE_BRIDGE_ID"],
    "derivedData": os.environ["PLAYHOUSE_PROFILE_DERIVED_DATA"],
    "dataDirectory": os.environ["PLAYHOUSE_PROFILE_DATA_DIRECTORY"],
    "logFile": os.environ["PLAYHOUSE_PROFILE_LOG_FILE"],
    "worktreeRoot": os.environ["PLAYHOUSE_PROFILE_WORKTREE_ROOT"],
}, sort_keys=True))
PY
fi
