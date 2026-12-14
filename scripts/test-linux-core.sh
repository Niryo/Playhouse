#!/usr/bin/env bash
# Builds the shared modules, CLI, and daemon and runs the core tests in Docker.
#
# Usage: scripts/test-linux-core.sh
#   PLAYHOUSE_LINUX_IMAGE   prebuilt image to use (default builds scripts/linux/Dockerfile)
#   PLAYHOUSE_LINUX_CACHE   Docker volume for SwiftPM's build directory (default: none, a fresh build);
#                           it carries this worktree's label, so it goes when the worktree does
#                           (name it `playhouse-...`: an older unlabeled cache is collected by that prefix)
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
mode=core
if [[ "${1:-}" == --bridge ]]; then
  mode=bridge
  shift
elif [[ "${1:-}" == --atoms && $# == 2 ]]; then
  mode=atoms
  mkdir -p -- "$2"
  artifact_output="$(cd "$2" && pwd)"
  container_artifacts=/atom-results
  shift 2
elif [[ "${1:-}" == --screens && $# == 2 ]]; then
  mode=screens
  mkdir -p -- "$2"
  artifact_output="$(cd "$2" && pwd)"
  container_artifacts=/ui-results
  shift 2
elif [[ "${1:-}" == --ui && $# -ge 2 ]]; then
  mode=ui
  mkdir -p -- "$2"
  artifact_output="$(cd "$2" && pwd)"
  container_artifacts=/ui-results
  shift 2
elif (( $# )); then
  printf 'Usage: %s [--bridge [--ported | --case id ...] | --atoms output-directory | --screens output-directory | --ui output-directory [--case id ...]]\n' "$0" >&2
  exit 2
fi

source "${repository_root}/scripts/linux/docker-cleanup.sh"
playhouse_docker_collect_worktrees
playhouse_docker_collect_leftovers "${image}"
if [[ -z "${PLAYHOUSE_LINUX_IMAGE:-}" ]]; then
  printf 'Building %s from scripts/linux/Dockerfile\n' "${image}" >&2
  playhouse_docker_build "${image}" "${repository_root}/scripts/linux"
fi

# The builds take this worktree's identity, which the container can't read from Git.
source "${repository_root}/scripts/linux/source-worktree.sh"
playhouse_source_worktree_docker_env "${repository_root}"

scratch=/tmp/playhouse-build
volume=()
if [[ -n "${PLAYHOUSE_LINUX_CACHE:-}" ]]; then
  playhouse_docker_volume "${PLAYHOUSE_LINUX_CACHE}" "${repository_root}"
  volume=(-v "${PLAYHOUSE_LINUX_CACHE}:/build")
  scratch=/build
fi

docker_arguments=(
  --init
  --label com.playhouse=1
  -v "${repository_root}/Playhouse:/src/Playhouse:ro"
  -v "${repository_root}/Vendor:/src/Vendor:ro"
  -v "${repository_root}/scripts:/src/scripts:ro"
  ${volume[@]+"${volume[@]}"}
  "${playhouse_source_worktree_env[@]}"
  -w /src/Playhouse
  "${image}"
  bash /src/scripts/linux/test-in-container.sh "${scratch}" "${mode}" "$@"
)
if [[ -z "${artifact_output:-}" ]]; then
  exec docker run --rm "${docker_arguments[@]}"
fi

# Copy evidence through Docker, so the output can be anywhere on the Mac
# even when the Docker daemon runs in a VM that cannot mount that path.
container="$(docker create "${docker_arguments[@]}")"
trap 'docker rm -f -v "$container" >/dev/null' EXIT
result=0
docker start --attach "$container" || result=$?
if ! docker cp "$container:$container_artifacts/." "$artifact_output" && (( result == 0 )); then
  result=1
fi
exit "$result"
