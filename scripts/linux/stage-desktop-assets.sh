#!/usr/bin/env bash
set -euo pipefail

assets="${1:?Pass the Playhouse source directory}/Assets.xcassets"
logo="${2:?Pass the staged logo path}"
icon="${3:?Pass the staged desktop icon path}"

install -D -m 644 "$assets/PlayhouseLogo.imageset/PlayhouseLogo.png" "$logo"
# Every other asset-catalog image the atoms draw (`IconProps.asset`), as <name>.svg or <name>.png
# beside the logo; GTK's pixbuf loaders read both.
for imageset in "$assets"/*.imageset; do
  name=$(basename "$imageset" .imageset)
  [ "$name" = PlayhouseLogo ] && continue
  for extension in svg png; do
    if [ -f "$imageset/$name.$extension" ]; then
      install -m 644 "$imageset/$name.$extension" "$(dirname "$logo")/$name.$extension"
      break
    fi
  done
done
# The app's icon glyphs (PHBundledIcons), one per PHIcon; the check fails a build missing one.
python3 "$(dirname "$0")/../check-icon-glyphs.py" --playhouse "${1}"
install -d "$(dirname "$logo")/Icons"
install -m 644 "${1}/Resources/LinuxIcons"/*.svg "${1}/Resources/LinuxIcons"/*-LICENSE.txt "$(dirname "$logo")/Icons/"
# The app's bundled fonts (PHBundledFonts), which it loads for its own process only.
fonts="${1}/Resources/LinuxFonts"
install -d "$(dirname "$logo")/Fonts"
install -m 644 "$fonts"/*.ttf "$fonts"/*-OFL.txt "$fonts"/metrics.json "$(dirname "$logo")/Fonts/"
install -d "$(dirname "$icon")"
python3 - "$assets/AppIcon.appiconset/AppIcon.png" "$icon" <<'PY'
import sys
from PIL import Image

with Image.open(sys.argv[1]) as image:
    image.resize((512, 512), Image.Resampling.LANCZOS).save(sys.argv[2])
PY
