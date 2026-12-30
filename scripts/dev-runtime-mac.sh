#!/bin/bash
# Run from app/. Keep the Electron distribution pristine for electron-builder.
set -euo pipefail
# Resolve the package first so a clean install downloads the runtime on demand.
node -e 'require("electron")' >&2
[[ "$1" =~ ^[a-zA-Z0-9.-]+$ ]]
target="node_modules/.cache/dev-$1/Playhouse.app"
mkdir -p "$(dirname "$target")"
stage="$(mktemp -d node_modules/.cache/runtime.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Playhouse.app"
cp -Rc node_modules/electron/dist/Electron.app "$bundle"
contents="$bundle/Contents"

# Electron locates helper bundles and executables by the main CFBundleName.
rename_executable() {
  local dir="$1" old="$2" name="Playhouse${2#Electron}"
  mv "$dir/MacOS/$old" "$dir/MacOS/$name"
  for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    plutil -replace "$key" -string "$name" "$dir/Info.plist"
  done
}
# Electron detects development mode from the executable filename.
for key in CFBundleName CFBundleDisplayName; do
  plutil -replace "$key" -string Playhouse "$contents/Info.plist"
done
for helper in "$contents"/Frameworks/Electron\ Helper*.app; do
  base="$(basename "$helper" .app)"
  rename_executable "$helper/Contents" "$base"
  mv "$helper" "$contents/Frameworks/Playhouse${base#Electron}.app"
done
plutil -replace CFBundleIconFile -string Playhouse.icns "$contents/Info.plist"
icons="$stage/Playhouse.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=""
    if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    sips -Z "$((size * scale))" ../Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png \
      --out "$icons/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$icons" -o "$contents/Resources/Playhouse.icns"
codesign --force --deep --sign - "$bundle" >&2
rm -rf "$target"
mv "$bundle" "$target"
echo "$PWD/$target/Contents/MacOS/Electron"
