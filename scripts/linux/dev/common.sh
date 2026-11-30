# Shared settings for the Linux UI porting loop. Each worktree gets its own long-lived Docker
# container and build-cache volume, so tasks porting cases in parallel never share a build.
# PLAYHOUSE_LINUX_DEV_CONTAINER and PLAYHOUSE_LINUX_DEV_VOLUME override the derived names.
dev_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
dev_key="$(printf '%s' "$dev_root" | shasum | cut -c1-10)"
dev_container="${PLAYHOUSE_LINUX_DEV_CONTAINER:-playhouse-linux-dev-$dev_key}"
dev_volume="${PLAYHOUSE_LINUX_DEV_VOLUME:-playhouse-linux-dev-cache-$dev_key}"
dev_image="${PLAYHOUSE_LINUX_IMAGE:-playhouse-linux-dev}"
dev_state="/tmp/playhouse-linux-dev/$dev_key"
mkdir -p "$dev_state/logs"
source "$dev_root/scripts/linux/docker-cleanup.sh"

# Starts this worktree's container, building the image or creating the container when missing.
# The worktree is mounted read-only at /src; builds copy it to /work inside the container.
# Both carry the worktree path, so the next start anywhere removes them once the worktree is gone.
dev_ensure_container() {
  playhouse_docker_collect_worktrees
  if [[ "$(docker inspect -f '{{.State.Running}}' "$dev_container" 2>/dev/null)" == true ]]; then
    return
  fi
  if docker inspect "$dev_container" >/dev/null 2>&1; then
    docker start "$dev_container" >/dev/null
    return
  fi
  docker image inspect "$dev_image" >/dev/null 2>&1 || playhouse_docker_build "$dev_image" "$dev_root/scripts/linux"
  docker volume inspect "$dev_volume" >/dev/null 2>&1 \
    || docker volume create --label "$playhouse_docker_label" --label "com.playhouse.worktree=$dev_root" "$dev_volume" >/dev/null
  docker run -d --name "$dev_container" --label "$playhouse_docker_label" --label "com.playhouse.worktree=$dev_root" \
    -v "$dev_volume:/build" -v "$dev_root:/src:ro" "$dev_image" sleep infinity >/dev/null
}

# A cold build needs about 10 GB; with less, the linker fails with misleading missing-object errors.
dev_check_disk() {
  local free
  free=$(docker exec "$dev_container" df -Pk /build | awk 'NR==2 {print int($4 / 1048576)}')
  if (( free < 10 )); then
    printf 'warning: the Docker disk has only %s GB free; builds may fail. Free space in Docker first.\n' "$free" >&2
  fi
}

# Copies the worktree into the container and builds the GTK app, CLI and daemon incrementally,
# then copies the binaries to $1 inside the container. Builds in one container are serialized.
dev_build_snapshot_script='
set -e
exec 9>/build/dev.lock; flock 9
mkdir -p /work && tar -C /src --exclude=Playhouse/.build --exclude=Playhouse/.swiftpm -cf - Playhouse Vendor | tar -C /work -xf -
cp /src/scripts/linux/Package.resolved /work/Playhouse/Package.resolved
mkdir -p /build/dev
# shim.h is static inline C: Swift files that inline it do not rebuild when only it changes.
if [ /work/Playhouse/Platform/LinuxGtk/shim.h -nt /build/dev/.shim-stamp ]; then grep -rl "import CGtkPlayhouse" /work/Playhouse --include=*.swift | xargs touch; touch /build/dev/.shim-stamp; fi
cd /work/Playhouse
for p in playhouse playhouse-cli playhouse-daemon; do
  swift build --scratch-path /build/dev --force-resolved-versions -Xswiftc -DPLAYHOUSE_LINUX_BRIDGE_TESTS --product $p 2>&1 | grep -E "error:|Build complete" | grep -v "^\[" || true
done
b=$(swift build --scratch-path /build/dev --show-bin-path)
for p in playhouse playhouse-cli playhouse-daemon; do test -x $b/$p || { echo "BUILD FAILED: $p"; exit 3; }; done
ln -sfn /work/Playhouse/Resources/PluginRuntime "$b/PluginRuntime"
bash /src/scripts/linux/stage-desktop-assets.sh "$PWD" "$b/Assets/PlayhouseLogo.png" "$b/Assets/AppIcon.png"
mkdir -p "$SNAPSHOT"
cp -a $b/playhouse $b/playhouse-cli $b/playhouse-daemon $b/Assets $b/GRDB_GRDB.bundle "$SNAPSHOT/"
cp -a /work/Playhouse/Resources/PluginRuntime "$SNAPSHOT/PluginRuntime"
flock -u 9
'
