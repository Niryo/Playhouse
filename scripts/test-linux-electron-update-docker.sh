#!/usr/bin/env bash
# Update the installed playhouse-electron package in native arm64 Docker: the signed fixtures
# scripts/build-linux-update-fixtures.sh --electron builds, the Electron window driven over its
# debugging port with the checkout's playwright-core, and the real pkexec and APT transaction.
#
# The suite is the whole update workflow (electron_update_workflow,
# scripts/linux/test-electron-update-installation.sh) and one installed case per update contract
# (scripts/linux/electron-installed-cases/test_*.sh, the Electron counterparts of the GTK
# installed-cases/), each in a fresh container. --case (repeatable) picks some; the default runs all.
# Each prints "Electron installed case passed: <id>" or "Electron installed case FAILED: <id>",
# and the run ends with "Electron installed suite: total=N, passed=P, failed=F, skipped=0".
set -euo pipefail

usage() { printf 'Usage: %s <fixture-directory> <artifact-directory> [--case <id>]...\n' "$0" >&2; exit 2; }
(( $# >= 2 )) || usage
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture="$(cd "$1" && pwd)"
artifact_argument="$2"
shift 2
workflow=electron_update_workflow
registry=("$workflow")
for path in "$root"/scripts/linux/electron-installed-cases/test_*.sh; do
  registry+=("$(basename "$path" .sh)")
done
cases=()
while (( $# )); do
  [[ "$1" == --case && $# -ge 2 ]] || usage
  known=no
  for name in "${registry[@]}"; do [[ "$name" == "$2" ]] && known=yes; done
  if [[ "$known" != yes ]] || { (( ${#cases[@]} )) && printf '%s\n' "${cases[@]}" | grep -Fxq -- "$2"; }; then
    printf 'Unknown or duplicate Electron installed case: %s\n' "$2" >&2
    exit 2
  fi
  cases+=("$2")
  shift 2
done
(( ${#cases[@]} )) || cases=("${registry[@]}")

[[ -d "$fixture/public" && -f "$fixture/server-cert.pem" && -f "$fixture/server-key.pem" ]]
[[ -f "$fixture/public/releases/download/v0.1.10/playhouse-electron_0.1.10_arm64.deb" ]]
mkdir -p -- "$artifact_argument"
artifacts="$(cd "$artifact_argument" && pwd)"
playwright="$(cd "$root/electron" && node -p 'const fs = require("node:fs"), path = require("node:path")
path.dirname(require.resolve("playwright-core/package.json", { paths: [fs.realpathSync("node_modules/playwright")] }))')"
image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  source "$root/scripts/linux/docker-cleanup.sh"
  playhouse_docker_build "$image" "$root/scripts/linux" --platform linux/arm64
fi
staging="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-electron-driver.XXXXXX")"
container=""
trap 'if [[ -n "$container" ]]; then docker rm -f -v "$container" >/dev/null; fi; rm -rf -- "$staging"' EXIT
mkdir "$staging/driver"
cp -R "$playwright" "$staging/driver/playwright-core"

# One case in its own container, its artifacts in <artifact-directory>/<id>.
run_case() {
  local id="$1" output result=0
  local arguments=()
  [[ "$id" == "$workflow" ]] || arguments=("$id")
  output="$artifacts/$id"
  mkdir -p -- "$output"
  # The package's setuid chrome-sandbox creates PID and network namespaces, which Docker's
  # default capability set and seccomp profile refuse; allow them so the real sandbox runs.
  container="$(docker create --init --label com.playhouse=1 --platform linux/arm64 --shm-size 1g \
    --cap-add SYS_ADMIN --security-opt seccomp=unconfined \
    -v "$root/scripts:/src/scripts:ro" "$image" bash /src/scripts/linux/test-electron-update-in-container.sh \
    ${arguments[@]+"${arguments[@]}"})"
  docker cp "$fixture" "$container:/fixtures" >/dev/null
  docker cp "$staging/driver" "$container:/driver" >/dev/null
  docker start --attach "$container" || result=$?
  if ! docker cp "$container:/update-results/." "$output" && (( result == 0 )); then result=1; fi
  docker rm -f -v "$container" >/dev/null
  container=""
  return "$result"
}

passed=0
failed=0
for id in "${cases[@]}"; do
  printf 'Electron installed case started: %s\n' "$id"
  if run_case "$id"; then
    passed=$((passed + 1))
    printf 'Electron installed case passed: %s\n' "$id"
  else
    failed=$((failed + 1))
    printf 'Electron installed case FAILED: %s\n' "$id"
  fi
done
printf 'Electron installed suite: total=%d, passed=%d, failed=%d, skipped=0\n' "${#cases[@]}" "$passed" "$failed"
(( failed == 0 ))
