#!/usr/bin/env bash
# Build signed update fixtures without changing the checkout or its trust key.
# --electron builds the playhouse-electron package's fixtures instead (scripts/linux/build-electron-deb.sh),
# from the inputs scripts/linux/electron-deb-inputs.sh prepares here.
set -euo pipefail

package=playhouse
if [[ "${1:-}" == --electron ]]; then
  package=playhouse-electron
  shift
fi
if (( $# != 1 )); then
  printf 'Usage: %s [--electron] <empty-output-directory>\n' "$0" >&2
  exit 2
fi
repository="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p -- "$1"
output="$(cd "$1" && pwd)"
if [[ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
  printf 'Use an empty fixture output directory.\n' >&2
  exit 2
fi

image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  source "$repository/scripts/linux/docker-cleanup.sh"
  playhouse_docker_build "$image" "$repository/scripts/linux" --platform linux/arm64
fi
scratch=/tmp/playhouse-swift-build
cache=()
if [[ "$package" == playhouse-electron ]]; then
  staged="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-electron-inputs.XXXXXX")"
  trap 'rm -rf -- "$staged"' EXIT
  bash "$repository/scripts/linux/electron-deb-inputs.sh" "$staged/inputs" >/dev/null
fi
if [[ -n "${PLAYHOUSE_LINUX_PACKAGE_CACHE:-}" ]]; then
  cache=(-v "$PLAYHOUSE_LINUX_PACKAGE_CACHE:/build")
  scratch=/build
fi
container="$(docker create --init --label com.playhouse=1 --platform linux/arm64 \
  -v "$repository/Playhouse:/src/Playhouse:ro" -v "$repository/Vendor:/src/Vendor:ro" \
  -v "$repository/scripts:/src/scripts:ro" -v "$repository/LICENSE:/src/LICENSE:ro" \
  ${cache[@]+"${cache[@]}"} "$image" bash /src/scripts/linux/build-update-fixtures-in-container.sh "$scratch" "$package")"
trap 'docker rm -f -v "$container" >/dev/null; rm -rf -- "${staged:-}"' EXIT
# Copied rather than mounted: Docker Desktop doesn't share every temporary folder.
if [[ -n "${staged:-}" ]]; then docker cp "$staged/inputs" "$container:/electron-inputs"; fi
docker start --attach "$container"
docker cp "$container:/fixtures/." "$output/"
