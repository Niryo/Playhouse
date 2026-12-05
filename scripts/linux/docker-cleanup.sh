# Docker helpers every Playhouse Linux script sources so it leaves no storage behind.
# Every image, container and volume a script creates carries the `com.playhouse` label, so
# cleanup only ever touches Playhouse's own objects and never another project's.
playhouse_docker_label=com.playhouse=1

# Builds image $1 from the Dockerfile directory $2 (extra docker build arguments follow), then
# deletes the image the build replaced and any other untagged Playhouse image. Without this,
# every Dockerfile change leaves the previous multi-gigabyte image behind as an untagged one.
#
# The image records the base image its Dockerfile starts FROM, and when a rebuild moves to another
# base, the previous base (several gigabytes for the Swift image) is removed too, unless an image
# or container still uses it. Worktrees on branches with different bases share the image name,
# so switching between them pulls each base again.
playhouse_docker_build() {
  local image="$1" context="$2" previous base previous_base
  shift 2
  previous="$(docker image inspect -f '{{.Id}}' "$image" 2>/dev/null || true)"
  previous_base="$(docker image inspect -f '{{index .Config.Labels "com.playhouse.base"}}' "$image" 2>/dev/null || true)"
  base="$(awk 'toupper($1) == "FROM" { print $2; exit }' "$context/Dockerfile")"
  docker build --label "$playhouse_docker_label" --label "com.playhouse.base=$base" "$@" -t "$image" "$context"
  if [[ -n "$previous" && "$previous" != "$(docker image inspect -f '{{.Id}}' "$image")" ]]; then
    docker image rm "$previous" >/dev/null 2>&1 || true
  fi
  if [[ -n "$previous_base" && "$previous_base" != "$base" ]]; then
    docker image rm "$previous_base" >/dev/null 2>&1 || true
  fi
  docker image prune -f --filter "label=$playhouse_docker_label" >/dev/null 2>&1 || true
}

# Removes the dev containers and build-cache volumes of worktrees that no longer exist. Each
# carries its worktree path in the `com.playhouse.worktree` label (see dev/common.sh).
playhouse_docker_collect_worktrees() {
  local kind name worktree
  for kind in container volume; do
    while read -r name worktree; do
      [[ -n "$name" && -n "$worktree" && ! -d "$worktree" ]] || continue
      if [[ "$kind" == container ]]; then
        docker rm -f "$name" >/dev/null 2>&1 || true
      else
        docker volume rm "$name" >/dev/null 2>&1 || true
      fi
      printf 'Removed %s %s of the deleted worktree %s\n' "$kind" "$name" "$worktree" >&2
    done < <(
      if [[ "$kind" == container ]]; then
        docker ps -a --filter label=com.playhouse.worktree \
          --format '{{.Names}} {{.Label "com.playhouse.worktree"}}'
      else
        docker volume ls -q --filter label=com.playhouse.worktree | while read -r volume; do
          printf '%s %s\n' "$volume" "$(docker volume inspect -f '{{index .Labels "com.playhouse.worktree"}}' "$volume")"
        done
      fi
    )
  done
}
