#!/usr/bin/env bash
set -euo pipefail
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$repository_root/scripts/app-profile.sh"
playhouse_load_app_profile "$repository_root"
target="${1:-$PLAYHOUSE_PROFILE_DERIVED_DATA/Build/Products/Debug}"
identifier="${2:-$PLAYHOUSE_PROFILE_BUNDLE_ID}"
playhouse_verify_build_identity "$identifier"
contents="$target/Playhouse.app/Contents"
mkdir -p "$contents/MacOS"
cd "$repository_root/app"
if [[ ! -x node_modules/electron/dist/Electron.app/Contents/MacOS/Electron ]]; then pnpm install --frozen-lockfile; fi
if [[ "${PLAYHOUSE_RUNTIME_BUILT:-}" != 1 ]]; then pnpm build; fi
node --input-type=module - "$contents/MacOS" "$identifier" <<'JS'
import { launcher } from './dev-bin.mjs'
const [, , bin, id] = process.argv
const env = process.env
const settings = { PLAYHOUSE_ELECTRON_ID: id }
if (!id.includes('.e2e.')) {
  Object.assign(settings, {
    PLAYHOUSE_PROFILE_BUNDLE_ID: id,
    PLAYHOUSE_PROFILE_DATA_DIRECTORY: env.PLAYHOUSE_PROFILE_DATA_DIRECTORY,
    PLAYHOUSE_DATA_DIRECTORY: env.PLAYHOUSE_PROFILE_DATA_DIRECTORY,
    PLAYHOUSE_ELECTRON_PROFILE: env.PLAYHOUSE_PROFILE_SUPPORT_DIRECTORY + ' Electron/Shared/' + env.PLAYHOUSE_PROFILE_KEY
  })
}
launcher(bin, settings)
JS
python3 - "$contents/Info.plist" "$identifier" "$PLAYHOUSE_PROFILE_ROOT" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as output:
    plistlib.dump(dict(CFBundleIdentifier=sys.argv[2], CFBundleName="Playhouse", CFBundleExecutable="playhouse-cli",
                       CFBundleVersion="1", CFBundleShortVersionString="0.1.0", CFBundlePackageType="APPL",
                       PlayhouseStoreCompatibilityVersion="2", PlayhouseSourceWorktree=sys.argv[3]), output)
PY
