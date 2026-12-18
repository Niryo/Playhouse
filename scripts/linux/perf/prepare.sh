#!/usr/bin/env bash

set -euo pipefail
[[ "$SIZE" == small || "$SIZE" == large ]] || exit 2
[[ "$DISPLAY_NUMBER" =~ ^[0-9]+$ ]] || exit 2
if [[ "${PERF_NATIVE:-0}" != 1 ]]; then
  pkill -u ubuntu -f "Xvfb :$DISPLAY_NUMBER" 2>/dev/null || true
fi
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
d="${PERF_ROOT:-/tmp/phperf}/$SIZE"
renderer=cairo
display=":$DISPLAY_NUMBER"
if [[ "${PERF_NATIVE:-0}" == 1 ]]; then
  renderer=gl
  display="$DISPLAY"
fi
if [[ "${PERF_NATIVE:-0}" != 1 ]]; then
  pkill -u ubuntu -f "$d/" 2>/dev/null || true
  rm -rf -- "$d"
fi
mkdir -p "$(dirname "$d")"
mkdir "$d"
cp -a "${PERF_BIN:-/tmp/phperf-bin}" "$d/bin"
mkdir -m 700 "$d"/{data,runtime,cache,state,share,tmp}; mkdir -p "$d/config/gtk-4.0"
printf "[Settings]\ngtk-cursor-blink=false\n" > "$d/config/gtk-4.0/settings.ini"
bridge=$(python3 -c "import json, sys; print(json.load(open(sys.argv[1]))[\"bridgeIdentifier\"])" "$d/bin/playhouse-identity.json")
python3 "$repo/scripts/prepare-e2e-fixture.py" --fixture-root "$d/fixtures" >/dev/null
bash "$repo/scripts/install-ui-provider-fixtures.sh" "$d/fixtures"
cat > "$d/env" <<ENV
export DISPLAY=$(printf %q "$display")
export PLAYHOUSE_DATA_DIRECTORY=$d/data
export PLAYHOUSE_E2E_DEFAULTS_SUITE=$d/data/preferences
export PLAYHOUSE_BRIDGE_SERVICE_NAME=$bridge.perf$SIZE
export PLAYHOUSE_MUTE_SOUNDS=1
export XDG_RUNTIME_DIR=$d/runtime
export XDG_CONFIG_HOME=$d/config
export GTK_A11Y=atspi GDK_BACKEND=x11 GSK_RENDERER=$renderer
export XDG_CACHE_HOME=$d/cache XDG_STATE_HOME=$d/state XDG_DATA_HOME=$d/share TMPDIR=$d/tmp
export CODEX_HOME=$d/data/codex-home
export PLAYHOUSE_E2E_CODEX_EXECUTABLE=$d/fixtures/codex-fixture-ui
export PLAYHOUSE_E2E_CLAUDE_EXECUTABLE=none PLAYHOUSE_E2E_OPENCODE_EXECUTABLE=none
export PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER=$d/fixtures/suggested-parent
export PATH=$d/fixtures/gh-fixture:$(printf %q "$PATH")
export CLI=$d/bin/playhouse-cli APP=$d/bin/playhouse FIX=$d/fixtures PERF_SESSION=$d
ENV
if [[ "${PERF_NATIVE:-0}" != 1 ]]; then chown -R ubuntu:ubuntu "$d"; fi
