#!/usr/bin/env bash
# Live provider cases in the Electron window (electron/tests/live-providers.spec.ts): real turns on
# this Mac's signed-in Claude Code or Codex, in isolated profiles.
#   PLAYHOUSE_RUN_LIVE_INTEGRATION=1 PLAYHOUSE_LIVE_UI_ON_HOST=1 scripts/test-electron-live.sh --provider claude|codex
# They open windows on this Mac, which the VM can't replace because it isn't signed in, so they run
# only on the user's explicit request (PLAYHOUSE_LIVE_UI_ON_HOST=1).
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${1:-}" != --provider || ! "${2:-}" =~ ^(claude|codex)$ || $# -ne 2 ]]; then
  printf 'Usage: scripts/test-electron-live.sh --provider claude|codex\n' >&2
  exit 2
fi
if [[ "${PLAYHOUSE_RUN_LIVE_INTEGRATION:-}" != 1 || "${PLAYHOUSE_LIVE_UI_ON_HOST:-}" != 1 ]]; then
  printf 'Live Electron cases use this Mac and its provider accounts. Set PLAYHOUSE_RUN_LIVE_INTEGRATION=1 and PLAYHOUSE_LIVE_UI_ON_HOST=1 only when the user asked for them.\n' >&2
  exit 2
fi
export PLAYHOUSE_LIVE_PROVIDER="$2"
# The Goal case is Codex's, as natively (scripts/live-ui-cases.txt).
cases='live_conversation_turn_controls|live_auto_branch_claims'
[[ "$PLAYHOUSE_LIVE_PROVIDER" == codex ]] && cases+='|live_codex_goal_lifecycle'
source "${root}/scripts/app-profile.sh"
playhouse_load_app_profile "$root"
build_info="$(python3 "${root}/scripts/prepare-e2e-build.py" --root "$root" --profile-bundle-id "$PLAYHOUSE_PROFILE_BUNDLE_ID" --architecture "$(uname -m)")"
derived_data="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["derivedData"])' "$build_info")"
cd "${root}/electron"
export PLAYHOUSE_TEST_BUILD=1 PLAYHOUSE_ELECTRON_WORKERS=1
export PLAYHOUSE_BIN="${derived_data}/Build/Products/Debug/Playhouse.app/Contents/MacOS"
export PLAYHOUSE_ELECTRON_ARTIFACTS="${PLAYHOUSE_ELECTRON_ARTIFACTS:-/tmp/playhouse-electron-live/${PLAYHOUSE_LIVE_PROVIDER}}"
node_modules/.bin/electron-vite build
# Two live runs would share the screen and the accounts.
exec python3 "${root}/scripts/with-file-lock.py" /tmp/playhouse-live-ui-host.lock node_modules/.bin/playwright test --grep "\\b(${cases})\$"
