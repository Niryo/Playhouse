#!/usr/bin/env bash
# Run the signed installation UI workflow in native arm64 Docker.
set -euo pipefail

if (( $# < 2 || $# > 4 || $# == 3 )); then
  printf 'Usage: %s <fixture-directory> <artifact-directory> [--case <id>]\n' "$0" >&2
  exit 2
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture="$(cd "$1" && pwd)"
test_case=""
if (( $# == 4 )); then
  if [[ "$3" != --case ]] || ! python3 "$root/scripts/check-test-parity.py" --list-linux-installed | grep -Fxq -- "$4"; then
    printf 'Unknown installed Linux case: %s\n' "$4" >&2
    exit 2
  fi
  test_case="$4"
fi
[[ -d "$fixture/public" && -f "$fixture/server-cert.pem" && -f "$fixture/server-key.pem" ]]
mkdir -p -- "$2"
artifacts="$(cd "$2" && pwd)"
image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  source "$root/scripts/linux/docker-cleanup.sh"
  playhouse_docker_build "$image" "$root/scripts/linux" --platform linux/arm64
fi
container="$(docker create --init --label com.playhouse=1 --platform linux/arm64 \
  -v "$root/scripts:/src/scripts:ro" "$image" bash /src/scripts/linux/test-update-in-container.sh "$test_case")"
trap 'docker rm -f -v "$container" >/dev/null' EXIT
docker cp "$fixture" "$container:/fixtures"
result=0
docker start --attach "$container" || result=$?
if ! docker cp "$container:/update-results/." "$artifacts" && (( result == 0 )); then result=1; fi
exit "$result"
