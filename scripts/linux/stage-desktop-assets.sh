#!/usr/bin/env bash
set -euo pipefail

assets="${1:?Pass the Playhouse source directory}/Assets.xcassets"
logo="${2:?Pass the staged logo path}"
icon="${3:?Pass the staged desktop icon path}"

install -D -m 644 "$assets/PlayhouseLogo.imageset/PlayhouseLogo.png" "$logo"
install -d "$(dirname "$icon")"
python3 - "$assets/AppIcon.appiconset/AppIcon.png" "$icon" <<'PY'
import sys
from PIL import Image

with Image.open(sys.argv[1]) as image:
    image.resize((512, 512), Image.Resampling.LANCZOS).save(sys.argv[2])
PY
