#!/usr/bin/env bash
# Run the complete shared Linux desktop and bridge contracts and compare atoms.
set -euo pipefail

if (( $# != 1 )); then
  printf 'Usage: %s <artifact-directory>\n' "$0" >&2
  exit 2
fi

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "$scripts/check-test-parity.py" --require-linux
mkdir -p -- "$1"
artifacts="$(cd "$1" && pwd)"

if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  export PLAYHOUSE_LINUX_IMAGE=playhouse-linux-dev
  source "$scripts/linux/docker-cleanup.sh"
  playhouse_docker_build "$PLAYHOUSE_LINUX_IMAGE" "$scripts/linux"
fi

"$scripts/test-linux-core.sh" --bridge --ported
"$scripts/test-linux-core.sh" --ui "$artifacts/ui"
"$scripts/test-linux-core.sh" --atoms "$artifacts/atoms"
"$scripts/test-linux-installed.sh" "$artifacts/installed"
