#!/usr/bin/env bash
set -euo pipefail
binaries="$1"
work="$2"
shift 2
export XDG_RUNTIME_DIR="$work/runtime"
export XDG_CONFIG_HOME="$work/config"
export GIT_CONFIG_GLOBAL="$work/gitconfig"
# The daemon serves the bridge its build identity names, as a macOS test bundle's does.
PLAYHOUSE_BRIDGE_SERVICE_NAME="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["bridgeIdentifier"])' "$binaries/playhouse-identity.json")"
export PLAYHOUSE_BRIDGE_SERVICE_NAME
export PLAYHOUSE_MUTE_SOUNDS=1
mkdir -m 700 "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME"
git config --file "$GIT_CONFIG_GLOBAL" user.name "Playhouse Fixture"
git config --file "$GIT_CONFIG_GLOBAL" user.email "fixture@playhouse.test"
cleanup() {
  "$binaries/playhouse-cli" daemon shutdown >/dev/null 2>&1 || true
  pulseaudio --kill >/dev/null 2>&1 || true
}
trap cleanup EXIT
pulseaudio -n --log-target=stderr --daemonize=yes --disable-shm=true --exit-idle-time=-1 \
  --load=module-native-protocol-unix --load=module-null-sink
pactl get-default-sink >/dev/null
python3 /src/scripts/prepare-e2e-fixture.py --fixture-root "$work/fixtures"
python3 /src/scripts/test-bridge.py --cli "$binaries/playhouse-cli" \
  --fixture-root "$work/fixtures" --data-root "$work/data" --service-name "$PLAYHOUSE_BRIDGE_SERVICE_NAME" "$@"
