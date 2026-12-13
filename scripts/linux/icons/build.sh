#!/usr/bin/env bash
# Regenerates Playhouse/Resources/LinuxIcons from icons.json and sf-metrics.json; see
# Playhouse/Resources/LinuxIcons/README.md. Needs npm and the Linux dev image (playhouse-linux-dev).
# usage: scripts/linux/icons/build.sh [review-directory]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
# Docker Desktop shares the home folder but not /tmp.
work="$(mktemp -d "${HOME}/.cache/playhouse-icons.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# The icon sets, pinned; each unpacks into its own directory.
for package in lucide-static@1.84.0:lucide @tabler/icons@3.54.0:tabler @phosphor-icons/core@2.1.1:phosphor; do
  name="${package##*:}"
  mkdir -p "$work/download/$name" "$work/sources"
  (cd "$work/download/$name" && npm pack --silent "${package%:*}" >/dev/null && tar -xzf ./*.tgz)
  mv "$work/download/$name/package" "$work/sources/$name"
done

review=()
if [[ $# -ge 1 ]]; then
  mkdir -p "$1"
  review=(-v "$(cd "$1" && pwd):/review")
fi
docker run --rm -v "$here:/icons:ro" -v "$work/sources:/sources:ro" \
  -v "$root/Playhouse/Resources/LinuxIcons:/output" ${review[@]+"${review[@]}"} "$image" bash -c '
    Xvfb :9 >/dev/null 2>&1 &
    sleep 1
    arguments=(/icons/icons.json /icons/sf-metrics.json /sources /output)
    [[ -d /review ]] && arguments+=(--review /review)
    DISPLAY=:9 GDK_BACKEND=x11 GSK_RENDERER=cairo python3 /icons/build-icons.py "${arguments[@]}"'
python3 "$root/scripts/check-icon-glyphs.py"
