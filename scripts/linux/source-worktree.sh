# Source on the host before starting a Linux Docker run. The container sees the checkout at
# /src without usable Git metadata, so scripts/app-profile.sh can't tell a primary checkout from a
# linked worktree there; these variables tell it, and every build and test in the container then
# takes this worktree's identity (see playhouse_write_linux_build_identity).
#
# playhouse_source_worktree_docker_env <checkout> sets `playhouse_source_worktree_env` to the
# `-e NAME=value` arguments for docker run or docker exec.
playhouse_source_worktree_docker_env() {
  local checkout worktree common primary
  checkout="$(cd "${1:?Pass the checkout the container mounts}" && pwd -P)"
  if [[ -n "${PLAYHOUSE_SOURCE_CHECKOUT:-}" &&
        "${checkout}" == "$(cd "${PLAYHOUSE_SOURCE_CHECKOUT}" 2>/dev/null && pwd -P)" ]]; then
    # Already inside a run that describes this checkout.
    worktree="${PLAYHOUSE_SOURCE_WORKTREE:?}"
    primary="${PLAYHOUSE_SOURCE_PRIMARY_WORKTREE:?}"
  else
    worktree="${checkout}"
    common="$(git -C "${checkout}" rev-parse --git-common-dir)"
    [[ "${common}" == /* ]] || common="${checkout}/${common}"
    primary="$(cd "${common}/.." && pwd -P)"
  fi
  playhouse_source_worktree_env=(
    -e PLAYHOUSE_SOURCE_CHECKOUT=/src
    -e "PLAYHOUSE_SOURCE_WORKTREE=${worktree}"
    -e "PLAYHOUSE_SOURCE_PRIMARY_WORKTREE=${primary}"
  )
}
