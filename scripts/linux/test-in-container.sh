#!/usr/bin/env bash
set -euo pipefail

scratch=(--scratch-path "$1" --force-resolved-versions)
mode="$2"
shift 2

# SwiftPM resolves remote dependencies into a lockfile beside Package.swift.
# Build from an isolated writable copy while keeping the host source read-only.
mkdir -p /work
tar -C /src --exclude='Playhouse/.build' --exclude='Playhouse/.swiftpm' -cf - Playhouse Vendor |
  tar -C /work -xf -
cd /work/Playhouse
cp /src/scripts/linux/Package.resolved Package.resolved

# A cached build misses changes to the C shims (Platform/*/shim.h): their module maps are
# [system] modules, whose headers Swift's incremental build doesn't track, so a shim-only change
# kept running the old GTK code. When they change, this package's targets and the clang module
# cache are rebuilt; the dependencies' build is kept. A cache without the stamp is rebuilt too,
# since nothing records which headers it was compiled from.
headers="$(find Platform -type f \( -name '*.h' -o -name module.modulemap \) -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)"
build="${scratch[1]}"
stamp="$build/.platform-headers"
if [[ "$(cat "$stamp" 2>/dev/null || true)" != "$headers" ]]; then
  echo "The C shim headers changed; rebuilding the targets that import them." >&2
  targets="$(swift package dump-package | python3 -c 'import json, sys; print("\n".join(t["name"] for t in json.load(sys.stdin)["targets"]))')"
  for target in $targets; do
    rm -rf "$build"/*/debug/"$target".build "$build"/*/debug/Modules/"$target".* "$build"/*/release/"$target".build
  done
  rm -rf "$build"/*/debug/ModuleCache "$build"/*/release/ModuleCache
fi
mkdir -p "$build"
printf '%s\n' "$headers" >"$stamp"

if [[ "$mode" == perf ]]; then
  exec bash /src/scripts/linux/perf/remote.sh "$@"
fi

if [[ "$mode" == screens ]]; then
  mkdir -p /ui-results
  manifest=/src/scripts/screen-snapshots/fixtures.json
  screen_case="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["case"])' "$manifest")"
  bash /src/scripts/linux/test-visible.sh "${scratch[1]}" --case "$screen_case"
  exec python3 /src/scripts/screen-snapshots/screens.py compare /ui-results
fi

if [[ "$mode" == ui ]]; then
  mkdir -p /ui-results
  exec bash /src/scripts/linux/test-visible.sh "${scratch[1]}" "$@"
fi

if [[ "$mode" == atoms ]]; then
  swift build "${scratch[@]}" --product playhouse-linux-atom-snapshots
  snapshot="$(swift build "${scratch[@]}" --show-bin-path)/playhouse-linux-atom-snapshots"
  assets="$(dirname "$snapshot")/Assets"
  bash /src/scripts/linux/stage-desktop-assets.sh "$PWD" "$assets" "$assets/AppIcon.png"
  manifest=/src/scripts/atom-snapshots/catalog-fixtures.json
  mkdir -p /atom-results/linux
  fixtures="$(python3 /src/scripts/atom-snapshots/compare.py --manifest "$manifest" --list-linux)"
  # A fixture that fails to capture has no PNG, so the comparison reports it
  # as failed; the rest are still captured and compared.
  while IFS= read -r fixture; do
    xvfb-run -a dbus-run-session -- env GSK_RENDERER=cairo TZ=UTC \
      timeout 15s "$snapshot" "$manifest" "$fixture" /work/Playhouse/Resources/PluginRuntime "/atom-results/linux/$fixture.png" ||
      printf 'Could not capture %s on Linux.\n' "$fixture" >&2
  done <<< "$fixtures"
  exec python3 /src/scripts/atom-snapshots/compare.py \
    --manifest "$manifest" --reference /src/scripts/atom-snapshots/macos \
    --candidate /atom-results/linux --output /atom-results/comparison
fi

if [[ "$mode" == bridge ]]; then
  if [[ "${1:-}" == --ported ]]; then
    if (( $# != 1 )); then
      printf 'Use --ported by itself to run the registered Linux CLI cases.\n' >&2
      exit 2
    fi
    shift
    ported="$(python3 /src/scripts/check-test-parity.py --list-linux-cli)"
    if [[ -z "$ported" ]]; then
      printf 'The Linux CLI registry is empty.\n' >&2
      exit 2
    fi
    while IFS= read -r case_id; do
      set -- "$@" --case "$case_id"
    done <<< "$ported"
  fi
fi

swift --version
swift build "${scratch[@]}" --target PlayhouseUI
swift build "${scratch[@]}" --product playhouse-cli
swift build "${scratch[@]}" --product playhouse-daemon
binary_directory="$(swift build "${scratch[@]}" --show-bin-path)"
ln -sfn /work/Playhouse/Resources/PluginRuntime "${binary_directory}/PluginRuntime"
cli="${binary_directory}/playhouse-cli"
if [[ "$mode" == electron ]]; then
  # --case IDs select Playwright tests by their shared contract ID; none runs every port.
  # --atoms also captures the atom snapshots (scripts/atom-snapshots/catalog-fixtures.json).
  electron_args=()
  electron_cases=()
  electron_atoms=0
  while (( $# )); do
    if [[ "$1" == --atoms ]]; then electron_atoms=1; shift; continue; fi
    [[ "$1" == --case && "${2:-}" =~ ^test_[A-Za-z0-9_]+$ ]] || { echo "Unexpected Electron argument: $1" >&2; exit 2; }
    electron_cases+=("$2")
    shift 2
  done
  if (( ${#electron_cases[@]} )); then
    electron_args=(--grep "\\b($(IFS='|'; printf '%s' "${electron_cases[*]}"))\$")
  fi
  source /src/scripts/app-profile.sh
  playhouse_load_app_profile /src
  mkdir /tmp/electron-bin
  cp "$cli" "$binary_directory/playhouse-daemon" /tmp/electron-bin/
  # The daemon renders catalog pages from the plugin runtime beside it.
  ln -sfn /work/Playhouse/Resources/PluginRuntime /tmp/electron-bin/PluginRuntime
  playhouse_write_linux_build_identity /tmp/electron-bin "${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.electron"
  # The host sends the built app and its dependencies (scripts/linux/electron-bundle.sh): nothing
  # is downloaded, installed or built here. Node and Electron's libraries are in the image.
  cp -R /src/electron /tmp/electron
  # The dependencies stay read-only; node-pty alone is copied, since it ships no Linux prebuild and
  # its addon is built here against Electron's Node-API headers, as build-electron-deb.sh does.
  mkdir /tmp/electron/node_modules
  for entry in /electron-deps/node_modules/* /electron-deps/node_modules/.[!.]*; do
    [[ "$(basename "$entry")" == node-pty ]] || ln -s "$entry" /tmp/electron/node_modules/
  done
  pty_source="$(realpath /electron-deps/node_modules/node-pty)"
  pty=/tmp/electron/node_modules/node-pty
  mkdir -p "$pty/build/Release"
  cp -R "$pty_source/lib" "$pty_source/package.json" "$pty/"
  clang++ -shared -fPIC -O2 -D_FORTIFY_SOURCE=2 -fexceptions -DNAPI_CPP_EXCEPTIONS -DBUILDING_NODE_EXTENSION \
    -I/electron-deps/headers/include/node -I"$(dirname "$pty_source")/node-addon-api" \
    "$pty_source/src/unix/pty.cc" -lutil -o "$pty/build/Release/pty.node"
  rm -rf /tmp/electron/out
  cp -R /electron-app/out /tmp/electron/out
  # The renderer bundles the app's icons, fonts and assets and the capture reads the atom
  # fixtures from the checkout, beside electron/ as in the repository.
  ln -sfn /src/Playhouse /tmp/Playhouse
  ln -sfn /src/scripts /tmp/scripts
  chown -R ubuntu:ubuntu /tmp/electron
  cd /tmp/electron
  mkdir -p /ui-results/electron
  chown ubuntu:ubuntu /ui-results/electron
  # The task-status seeder compiles with swiftc as the ubuntu user.
  runuser -u ubuntu -- env PATH="$PATH" PLAYHOUSE_BIN=/tmp/electron-bin PLAYHOUSE_ELECTRON_ARTIFACTS=/ui-results/electron \
    ELECTRON_OVERRIDE_DIST_PATH=/electron-deps/runtime \
    PLAYHOUSE_ELECTRON_ATOMS="$electron_atoms" PLAYHOUSE_ELECTRON_CASES="${#electron_cases[@]}" \
    bash /src/scripts/linux/electron-smoke.sh "${electron_args[@]}"
  exit 0
fi
if [[ "$mode" == bridge ]]; then
  # The bridge suite's CLI and daemon carry this worktree's test identity (scripts/app-profile.sh).
  source /src/scripts/app-profile.sh
  playhouse_load_app_profile /src
  playhouse_write_linux_build_identity "$binary_directory" "${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.linux"
fi
"$cli" help --for task >/dev/null
swift test "${scratch[@]}"
python3 /src/scripts/atom-snapshots/test_compare.py

if [[ "$mode" == bridge ]]; then
  output="$(mktemp -d /tmp/playhouse-linux-bridge.XXXXXX)"
  test_cases="$output/cases"
  install -d -m 700 -o ubuntu -g ubuntu "$test_cases"
  chmod 755 "$output"

  bash /src/scripts/linux/stage-desktop-assets.sh "$PWD" \
    "$binary_directory/Assets" "$binary_directory/Assets/AppIcon.png"
  clang /src/scripts/linux/test-read-only.c -o "$binary_directory/playhouse-read-only"
  swift build "${scratch[@]}" --product playhouse-codex-question-probe
  setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env env \
    PLAYHOUSE_SOURCE_CHECKOUT="$PLAYHOUSE_SOURCE_CHECKOUT" PLAYHOUSE_SOURCE_WORKTREE="$PLAYHOUSE_SOURCE_WORKTREE" \
    PLAYHOUSE_SOURCE_PRIMARY_WORKTREE="$PLAYHOUSE_SOURCE_PRIMARY_WORKTREE" \
    bash /src/scripts/linux/test-bridge-as-user.sh "$binary_directory" "$test_cases" "$@"

  # This separate check needs different UIDs and manages its daemon itself.
  export XDG_RUNTIME_DIR="$output/peer-runtime"
  mkdir -m 700 "$XDG_RUNTIME_DIR"
  python3 /src/scripts/linux/check-bridge-peer.py "$cli" "$output/peer-data"
fi
