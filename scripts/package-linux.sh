#!/usr/bin/env bash
# Package Playhouse for Ubuntu Desktop arm64.
set -euo pipefail

if (( $# != 2 )); then
  printf 'Usage: %s <version> <output-directory>\n' "$0" >&2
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
    bash /src/scripts/linux/build-deb.sh "$1" "$2" /package-results "$3" "$4" "$5"
  ' playhouse-package "$version" "$scratch" "${PLAYHOUSE_LINUX_RELEASE_CHANNEL:-development}" \
  "${PLAYHOUSE_LINUX_BUILD_NUMBER:-$version}" "${PLAYHOUSE_LINUX_RELEASE_COMMIT:-}")"
trap 'docker rm -f -v "$container" >/dev/null' EXIT
docker start --attach "$container"
docker cp "$container:/package-results/playhouse_${version}_arm64.deb" "$output/"
