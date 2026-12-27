#!/usr/bin/env bash
# Update the installed playhouse-electron package in native arm64 Docker: the signed fixtures
# scripts/build-linux-update-fixtures.sh --electron builds, the Electron window driven over its
# debugging port with the checkout's playwright-core, and the real pkexec and APT transaction.
set -euo pipefail

if (( $# != 2 )); then
  printf 'Usage: %s <fixture-directory> <artifact-directory>\n' "$0" >&2
  exit 2
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture="$(cd "$1" && pwd)"
[[ -d "$fixture/public" && -f "$fixture/server-cert.pem" && -f "$fixture/server-key.pem" ]]
[[ -f "$fixture/public/releases/download/v0.1.10/playhouse-electron_0.1.10_arm64.deb" ]]
mkdir -p -- "$2"
artifacts="$(cd "$2" && pwd)"
playwright="$(cd "$root/electron" && node -p 'const fs = require("node:fs"), path = require("node:path")
path.dirname(require.resolve("playwright-core/package.json", { paths: [fs.realpathSync("node_modules/playwright")] }))')"
image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  source "$root/scripts/linux/docker-cleanup.sh"
  playhouse_docker_build "$image" "$root/scripts/linux" --platform linux/arm64
fi
# The package's setuid chrome-sandbox creates PID and network namespaces, which Docker's
# default capability set and seccomp profile refuse; allow them so the real sandbox runs.
container="$(docker create --init --label com.playhouse=1 --platform linux/arm64 --shm-size 1g \
  --cap-add SYS_ADMIN --security-opt seccomp=unconfined \
  -v "$root/scripts:/src/scripts:ro" "$image" bash /src/scripts/linux/test-electron-update-in-container.sh)"
trap 'docker rm -f -v "$container" >/dev/null' EXIT
docker cp "$fixture" "$container:/fixtures"
staging="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-electron-driver.XXXXXX")"
mkdir "$staging/driver"
cp -R "$playwright" "$staging/driver/playwright-core"
docker cp "$staging/driver" "$container:/driver"
rm -rf -- "$staging"
result=0
docker start --attach "$container" || result=$?
if ! docker cp "$container:/update-results/." "$artifacts" && (( result == 0 )); then result=1; fi
exit "$result"
