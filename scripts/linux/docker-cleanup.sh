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

# Creates the build-cache volume $1 for the worktree $2 unless it exists. Docker creates the
# volume of a `-v name:/path` mount on its own, but without labels, and then nothing removes it;
# these let playhouse_docker_collect_worktrees remove it once the worktree is gone.
playhouse_docker_volume() {
  docker volume inspect "$1" >/dev/null 2>&1 \
    || docker volume create --label "$playhouse_docker_label" --label "com.playhouse.worktree=$2" "$1" >/dev/null
}

# Removes what the worktrees' collection can't reach and what one-off runs leave behind:
# stopped Playhouse containers created over a day ago (a container of a Playhouse image carries
# its label), except the worktrees' dev containers; Playhouse volumes no container uses, except
# the worktrees' caches; unlabeled `playhouse-*` volumes no container uses that are over a day
# old; and Playhouse images other than playhouse-linux-dev and the images named as arguments (the
# one the caller is about to use) that no container uses and that were last built or tagged over
# a day ago. The age keeps what a run in another worktree has just made.
playhouse_docker_collect_leftovers() {
  local day_ago day_ago_utc name labels created kept keep
  day_ago="$(date -v-1d +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -d '1 day ago' +%Y-%m-%dT%H:%M:%S)"
  day_ago_utc="$(date -u -v-1d '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -d '1 day ago' '+%Y-%m-%d %H:%M:%S')"
  docker container prune -f --filter until=24h --filter "label=$playhouse_docker_label" \
    --filter 'label!=com.playhouse.worktree' >/dev/null 2>&1 || true
  docker volume prune -af --filter "label=$playhouse_docker_label" \
    --filter 'label!=com.playhouse.worktree' >/dev/null 2>&1 || true
  # Docker reports volume times in local time and image tag times in UTC, each compared as text
  # to the matching cutoff.
  while read -r name labels created; do
    [[ "$name" == playhouse-* && "$labels" == 0 && "${created:0:19}" < "$day_ago" ]] || continue
    docker volume rm "$name" >/dev/null 2>&1 && printf 'Removed the unused volume %s\n' "$name" >&2
  done < <(docker volume ls -q --filter dangling=true | while read -r name; do
    docker volume inspect -f '{{.Name}} {{len .Labels}} {{.CreatedAt}}' "$name" 2>/dev/null || true
  done)
  while read -r name created; do
    [[ "$name" != playhouse-linux-dev:* && "${created:0:19}" < "$day_ago_utc" ]] || continue
    kept=0
    for keep in "$@"; do
      [[ "$name" == "$keep" || "$name" == "$keep:latest" ]] && kept=1
    done
    (( kept == 0 )) || continue
    docker image rm "$name" >/dev/null 2>&1 && printf 'Removed the unused image %s\n' "$name" >&2
  done < <(docker images --filter "label=$playhouse_docker_label" --format '{{.Repository}}:{{.Tag}}' \
    | grep -v '<none>' | while read -r name; do
      printf '%s %s\n' "$name" "$(docker image inspect -f '{{.Metadata.LastTagTime}}' "$name" 2>/dev/null || true)"
    done)
  return 0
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
