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
# Every docker exec passes this worktree's identity (`dev_source_env`), which the container can't
# read from Git; the builds and the cases take it from there.
source "$dev_root/scripts/linux/source-worktree.sh"
playhouse_source_worktree_docker_env "$dev_root"
dev_source_env=("${playhouse_source_worktree_env[@]}")

# Starts this worktree's container, building the image or creating the container when missing.
# The worktree is mounted read-only at /src; builds copy it to /work inside the container.
# Both carry the worktree path, so the next start anywhere removes them once the worktree is gone.
dev_ensure_container() {
  playhouse_docker_collect_worktrees
  # The container runs with an init process that reaps orphans. Without it, `sleep infinity` is
  # PID 1, every orphaned process (each case's daemon, Xvfb, git) stays a zombie, and the CLI's
  # `daemon shutdown`, which waits for the daemon's PID to go away, waits out its whole 20-second
  # timeout in every case. A container made before this is replaced; the build cache is kept.
  if docker inspect "$dev_container" >/dev/null 2>&1 &&
     [[ "$(docker inspect -f '{{.HostConfig.Init}}' "$dev_container")" != true ]]; then
    docker rm -f "$dev_container" >/dev/null
  fi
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
  docker run -d --init --name "$dev_container" --label "$playhouse_docker_label" --label "com.playhouse.worktree=$dev_root" \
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

# Copies the worktree into the container and builds the GTK app, CLI and daemon into a snapshot
# named by a hash of the sources they build from, leaving `$app` set to it. Sources that match an
# existing snapshot skip the build entirely, since even a no-op `swift build` spends seconds
# planning each product. The two most recently used snapshots are kept, and older ones once
# they have gone unused for an hour.
# Builds in one container are serialized; the lock is held until the caller runs `dev_unlock`
# (or exits), so the caller can finish its own cached step under it too.
# With RELEASE=1 the binaries are optimized, in their own build directory: the app lays its views
# out faster, which shortens the cases that wait on it, but a change rebuilds far more
# slowly than a debug build does. DEBUG stays defined, which the test-only identities require.
dev_build_snapshot_script='
set -e
dev_unlock() { flock -u 9; exec 9>&-; }
if [ "${RELEASE:-}" = 1 ]; then
  scratch=/build/release; build=(-c release --scratch-path $scratch -Xswiftc -DDEBUG)
else
  scratch=/build/dev; build=(--scratch-path $scratch)
fi
exec 9>/build/dev.lock; flock 9
mkdir -p /work && tar -C /src --exclude=Playhouse/.build --exclude=Playhouse/.swiftpm -cf - Playhouse Vendor | tar -C /work -xf -
cp /src/scripts/linux/Package.resolved /work/Playhouse/Package.resolved
key=$( { cd /work && find Playhouse Vendor -type f ! -path "Playhouse/LinuxUITests/*" ! -path "Playhouse/.build/*" ! -path "Playhouse/.swiftpm/*" -print0 \
  | sort -z | xargs -0 sha1sum; sha1sum /src/scripts/linux/stage-desktop-assets.sh /src/scripts/check-icon-glyphs.py /src/scripts/app-profile.sh; swift --version 2>&1; echo build-v2 "${build[@]}" "$PLAYHOUSE_SOURCE_WORKTREE" "$PLAYHOUSE_SOURCE_PRIMARY_WORKTREE"; } | sha1sum | cut -c1-16)
app=/build/snapshots/app-$key
# The per-run snapshots of earlier versions of this script.
rm -rf /build/runs
if [ -e "$app/.complete" ]; then
  echo "Build is up to date (snapshot $key)"
else
  mkdir -p $scratch
  # shim.h is static inline C: Swift files that inline it do not rebuild when only it changes.
  if [ /work/Playhouse/Platform/LinuxGtk/shim.h -nt $scratch/.shim-stamp ]; then grep -rl "import CGtkPlayhouse" /work/Playhouse --include=*.swift | xargs touch; touch $scratch/.shim-stamp; fi
  cd /work/Playhouse
  for p in playhouse playhouse-cli playhouse-daemon; do
    swift build "${build[@]}" --force-resolved-versions --product $p >/tmp/dev-build.log 2>&1 \
      || { grep -E "error:" -A3 /tmp/dev-build.log | head -60; echo "BUILD FAILED: $p"; exit 3; }
  done
  b=$(swift build "${build[@]}" --show-bin-path)
  ln -sfn /work/Playhouse/Resources/PluginRuntime "$b/PluginRuntime"
  bash /src/scripts/linux/stage-desktop-assets.sh "$PWD" "$b/Assets/PlayhouseLogo.png" "$b/Assets/AppIcon.png"
  rm -rf "$app"; mkdir -p "$app"
  cp -a $b/playhouse $b/playhouse-cli $b/playhouse-daemon $b/Assets $b/GRDB_GRDB.bundle "$app/"
  cp -a /work/Playhouse/Resources/PluginRuntime "$app/PluginRuntime"
  # The binaries carry this worktree'"'"'s test identity (scripts/app-profile.sh).
  (
    source /src/scripts/app-profile.sh
    playhouse_load_app_profile /src
    playhouse_write_linux_build_identity "$app" "${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.linux"
  )
  chmod -R a+rX "$app"
  touch "$app/.complete"
  echo "Built snapshot $key"
fi
touch "$app"
# Past the two most recent, a snapshot not used for an hour is removed. The cases of a run use the
# runner snapshot run-cases.sh links from it, which stays whole without it.
ls -1dt /build/snapshots/app-* | tail -n +3 | while read -r old; do
  if [ -n "$(find "$old" -maxdepth 0 -mmin +60)" ]; then rm -rf "$old"; fi
done
'
