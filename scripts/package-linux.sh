#!/usr/bin/env bash
# Package Playhouse for Ubuntu Desktop arm64. --electron packages the Electron app
# (playhouse-electron, scripts/linux/build-electron-deb.sh) instead of the GTK app.
set -euo pipefail

package=playhouse
if [[ "${1:-}" == --electron ]]; then
  package=playhouse-electron
  shift
fi
if (( $# != 2 )); then
  printf 'Usage: %s [--electron] <version> <output-directory>\n' "$0" >&2
  exit 2
fi
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version="$1"
mkdir -p -- "$2"
output="$(cd "$2" && pwd)"
image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  source "$repository_root/scripts/linux/docker-cleanup.sh"
  playhouse_docker_build "$image" "$repository_root/scripts/linux" --platform linux/arm64
fi

scratch=/tmp/playhouse-swift-build
cache=()
if [[ -n "${PLAYHOUSE_LINUX_PACKAGE_CACHE:-}" ]]; then
  cache=(-v "$PLAYHOUSE_LINUX_PACKAGE_CACHE:/build")
  scratch=/build
fi
container="$(docker create --init --label com.playhouse=1 --platform linux/arm64 \
  -v "$repository_root/Playhouse:/src/Playhouse:ro" \
  -v "$repository_root/Vendor:/src/Vendor:ro" \
  -v "$repository_root/scripts:/src/scripts:ro" \
  -v "$repository_root/LICENSE:/src/LICENSE:ro" \
  ${cache[@]+"${cache[@]}"} "$image" bash -euo pipefail -c '
    mkdir -p /work /package-results
    tar -C /src --exclude="Playhouse/.build" --exclude="Playhouse/.swiftpm" -cf - Playhouse Vendor |
      tar -C /work -xf -
    cd /work/Playhouse
    cp /src/scripts/linux/Package.resolved Package.resolved
    if [[ "$6" == playhouse ]]; then
      bash /src/scripts/linux/build-deb.sh "$1" "$2" /package-results "$3" "$4" "$5"
    else
      bash /src/scripts/linux/build-electron-deb.sh "$1" "$2" /package-results "$3" "$4" "$5" /electron-inputs
    fi
  ' playhouse-package "$version" "$scratch" "${PLAYHOUSE_LINUX_RELEASE_CHANNEL:-development}" \
  "${PLAYHOUSE_LINUX_BUILD_NUMBER:-$version}" "${PLAYHOUSE_LINUX_RELEASE_COMMIT:-}" "$package")"
trap 'docker rm -f -v "$container" >/dev/null; rm -rf -- "${staged:-}"' EXIT
if [[ "$package" == playhouse-electron ]]; then
  # Copied rather than mounted: Docker Desktop doesn't share every temporary folder.
  staged="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-electron-inputs.XXXXXX")"
  bash "$repository_root/scripts/linux/electron-deb-inputs.sh" "$staged/inputs" >/dev/null
  docker cp "$staged/inputs" "$container:/electron-inputs"
fi
docker start --attach "$container"
docker cp "$container:/package-results/${package}_${version}_arm64.deb" "$output/"
