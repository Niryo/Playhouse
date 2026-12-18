#!/usr/bin/env bash

set -euo pipefail
[[ "$SIZE" == small || "$SIZE" == large ]] || exit 2
[[ "$DISPLAY_NUMBER" =~ ^[0-9]+$ ]] || exit 2
if [[ "${PLAYHOUSE_DESKTOP:-}" != 1 ]]; then
  pkill -u ubuntu -f "Xvfb :$DISPLAY_NUMBER" 2>/dev/null || true
fi
d=/tmp/phperf/$SIZE
pkill -u ubuntu -f "$d/" 2>/dev/null || true
rm -rf -- "$d"; mkdir -p "$d"; cp -a /tmp/phperf-bin "$d/bin"
mkdir -m 700 $d/data $d/runtime; mkdir -p $d/config/gtk-4.0
printf "[Settings]\ngtk-cursor-blink=false\n" > $d/config/gtk-4.0/settings.ini
bridge=$(python3 -c "import json, sys; print(json.load(open(sys.argv[1]))[\"bridgeIdentifier\"])" "$d/bin/playhouse-identity.json")
python3 /src/scripts/prepare-e2e-fixture.py --fixture-root $d/fixtures >/dev/null
bash /src/scripts/install-ui-provider-fixtures.sh $d/fixtures
cat > $d/env <<ENV
export DISPLAY=:$DISPLAY_NUMBER
export PLAYHOUSE_DATA_DIRECTORY=$d/data
export PLAYHOUSE_E2E_DEFAULTS_SUITE=$d/data/preferences
export PLAYHOUSE_BRIDGE_SERVICE_NAME=$bridge.perf$SIZE
export PLAYHOUSE_MUTE_SOUNDS=1
export XDG_RUNTIME_DIR=$d/runtime
export XDG_CONFIG_HOME=$d/config
export GTK_A11Y=atspi GDK_BACKEND=x11 GSK_RENDERER=cairo
export CODEX_HOME=$d/data/codex-home
export PLAYHOUSE_E2E_CODEX_EXECUTABLE=$d/fixtures/codex-fixture-ui
export PLAYHOUSE_E2E_CLAUDE_EXECUTABLE=none PLAYHOUSE_E2E_OPENCODE_EXECUTABLE=none
export PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER=$d/fixtures/suggested-parent
export PATH=$d/fixtures/gh-fixture:/usr/local/bin:/usr/bin:/bin
export CLI=$d/bin/playhouse-cli APP=$d/bin/playhouse FIX=$d/fixtures PERF_SESSION=$d
ENV
chown -R ubuntu:ubuntu $d
