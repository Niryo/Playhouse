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
install -d "$(dirname "$icon")"
python3 - "$assets/AppIcon.appiconset/AppIcon.png" "$icon" <<'PY'
import sys
from PIL import Image

with Image.open(sys.argv[1]) as image:
    image.resize((512, 512), Image.Resampling.LANCZOS).save(sys.argv[2])
PY
