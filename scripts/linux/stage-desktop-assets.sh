#!/usr/bin/env bash
set -euo pipefail

assets="${1:?Pass the Playhouse source directory}/Assets.xcassets"
staged="${2:?Pass the staged Assets directory}"
icon="${3:?Pass the staged desktop icon path}"

install -d "$staged"
# Every asset-catalog image the atoms draw (`IconProps.asset`), the header's PlayhouseLogo among
# them, as <name>.svg or <name>.png; GTK's pixbuf loaders read both. A build directory reused
# from before an asset changed format keeps its other file, which the app would read first.
for imageset in "$assets"/*.imageset; do
  name=$(basename "$imageset" .imageset)
  for extension in svg png; do
    if [ -f "$imageset/$name.$extension" ]; then
      rm -f "$staged/$name.svg" "$staged/$name.png"
      install -m 644 "$imageset/$name.$extension" "$staged/$name.$extension"
      break
    fi
  done
done
[ -f "$staged/PlayhouseLogo.svg" ] || { echo "The header logo PlayhouseLogo.svg was not staged." >&2; exit 1; }
# The app's icon glyphs (PHBundledIcons), one per PHIcon; the check fails a build missing one.
python3 "$(dirname "$0")/../check-icon-glyphs.py" --playhouse "${1}"
install -d "$staged/Icons"
install -m 644 "${1}/Resources/LinuxIcons"/*.svg "${1}/Resources/LinuxIcons"/*-LICENSE.txt "$staged/Icons/"
# The app's bundled fonts (PHBundledFonts), which it loads for its own process only.
fonts="${1}/Resources/LinuxFonts"
install -d "$staged/Fonts"
install -m 644 "$fonts"/*.ttf "$fonts"/*-OFL.txt "$fonts"/metrics.json "$staged/Fonts/"
install -d "$(dirname "$icon")"
python3 - "$assets/AppIcon.appiconset/AppIcon.png" "$icon" <<'PY'
import sys
from PIL import Image

with Image.open(sys.argv[1]) as image:
    image.resize((512, 512), Image.Resampling.LANCZOS).save(sys.argv[2])
PY
