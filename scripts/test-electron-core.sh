#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
profile="$(mktemp -d /tmp/playhouse-core.XXXXXXXX)"
profile="$(cd "$profile" && pwd -P)"
export PLAYHOUSE_ELECTRON_ID="com.playhouse.app.e2e.$(uuidgen)"
export PLAYHOUSE_MUTE_SOUNDS=1
unset PLAYHOUSE_BRIDGE_SOCKET_PATH PLAYHOUSE_CLI_EXECUTABLE ELECTRON_RUN_AS_NODE
python3 scripts/check-test-parity.py
(cd app && pnpm build)
python3 scripts/prepare-e2e-fixture.py --fixture-root "$profile/fixture"
echo "Test profile: $profile"
python3 scripts/test-bridge.py --electron "$root/app/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron" \
  --cli "$root/app/out/runtime/cli/playhouse-cli" --fixture-root "$profile/fixture" --data-root "$profile/data" \
  --service-name "$PLAYHOUSE_ELECTRON_ID.bridge" "$@"
if [[ "${PLAYHOUSE_E2E_KEEP_ARTIFACTS:-0}" != 1 ]]; then rm -rf -- "$profile"; fi
