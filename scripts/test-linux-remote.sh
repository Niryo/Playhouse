#!/usr/bin/env bash
set -euo pipefail
usage() {
  echo "Usage: $0 core | (installed|electron-installed|update|electron-update) OUTPUT | electron OUTPUT [--atoms] [--case ID ...] | bridge (--case ID ... | --ported) | ui OUTPUT (--case ID ... | --all) | screens OUTPUT | atoms OUTPUT | desktop-ui OUTPUT --case ID ... | desktop-screens OUTPUT | home-perf OUTPUT [benchmark options] | desktop-perf OUTPUT [benchmark options] | perf OUTPUT [--sizes small,large] [--runs N] [--soak-minutes N] [--idle-seconds N] [--only LIST] | status | clean" >&2
  exit 2
}
mode="${1:-}"
[[ -n "$mode" ]] || usage
# Linux testing is paused while the app is migrated to Electron on macOS (see "Linux tests
# are paused" in AGENTS.md). Only status and clean, which run no test, work without the override.
if [[ "$mode" != status && "$mode" != clean && "${PLAYHOUSE_ALLOW_LINUX_TESTS:-}" != 1 ]]; then
  echo 'Linux tests are paused (see "Linux tests are paused" in AGENTS.md). Set PLAYHOUSE_ALLOW_LINUX_TESTS=1 only when the user explicitly asks to run them.' >&2
  exit 3
fi
shift
output=
case "$mode" in
  core|status|clean) (( $# == 0 )) || usage ;;
  bridge) (( $# )) || usage ;;
  installed|electron-installed|update|electron-update|electron|ui|screens|atoms|desktop-ui|desktop-screens|home-perf|desktop-perf|perf)
    output="${1:-}"
    [[ -n "$output" && ! -e "$output" && ! -L "$output" ]] || usage
    [[ "$output" == /* ]] || output="$PWD/$output"
    shift
    if [[ "$mode" == *ui ]]; then (( $# )) || usage
    elif [[ "$mode" != *perf && "$mode" != electron && "$mode" != *installed ]]; then (( $# == 0 )) || usage; fi ;;
  *) usage ;;
esac
args=
if [[ "$mode" == *installed ]]; then
  registry="$(python3 "$(dirname "$0")/check-test-parity.py" --list-linux-installed)"
  [[ -n "$registry" ]]
  while (( $# )); do
    [[ "$1" == --case && "${2:-}" =~ ^test_[a-zA-Z0-9_]+$ && " $args " != *" $2 "* ]] || usage
    grep -Fxq "$2" <<< "$registry" || usage
    args="$args $2"
    shift 2
  done
  if [[ -n "$args" ]]; then registry="$(printf '%s\n' $args)"; fi
elif [[ "$mode" == bridge && $# == 1 && "$1" == --ported ]]; then
  args=--ported
elif [[ "$mode" == ui && $# == 1 && "$1" == --all ]]; then
  args=
elif [[ "$mode" == *perf ]]; then
  source "$(dirname "$0")/linux/perf/options.sh"
  perf_options "$@"
  args="--sizes $sizes --runs $runs --soak-minutes $soak --idle-seconds $idle"
  if [[ -n "$only" ]]; then args="$args --only $only"; fi
else
  while (( $# )); do
    # electron --atoms also captures and compares the atom snapshot fixtures.
    if [[ "$mode" == electron && "$1" == --atoms ]]; then args="$args --atoms"; shift; continue; fi
    [[ "$1" == --case && "${2:-}" =~ ^test_[A-Za-z0-9_]+$ ]] || usage
    args="$args --case $2"
    shift 2
  done
fi

cd "$(dirname "$0")/.."
revision="$(git rev-parse HEAD)"
worker_path=scripts/linux/remote-worker.sh
account=playhouse-test
# ui and screens run as playhouse-test on a private Xvfb screen in the container;
# only the desktop-* aliases and home-perf drive the home account's physical seat.
case "$mode" in
  desktop-*) mode="home-${mode#desktop-}" ;;
esac
if [[ "$mode" == home-* ]]; then
  host="${PLAYHOUSE_LINUX_REMOTE_HOST:-100.127.106.16}"
  [[ "$host" == 100.127.106.16 ]] || exit 2
  account=home
  # Expose only a read-only handle to the same flock inode across accounts.
  lockdir=$(ssh -T -o BatchMode=yes -o ConnectTimeout=15 "playhouse-test@$host" 'set -e
    d=$(mktemp -d /tmp/ph-lock.XXXXXXXX)
    ln playhouse-runner/state/lock "$d/lock"
    chmod 711 "$d"
    echo "$d"')
  [[ "$lockdir" =~ ^/tmp/ph-lock\.[a-zA-Z0-9]{8}$ ]] || exit 2
  args="$lockdir $args"
fi
# Pass this checkout's worker without installing or racing to replace a shared script.
worker="$(base64 < "$worker_path" | tr -d '\n')"
target="$account@${PLAYHOUSE_LINUX_REMOTE_HOST:-100.127.106.16}"
connection=(ssh -T -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=16)
remote=("${connection[@]}" "$target" "bash -c \"\$(echo '$worker' | base64 -d)\" worker $mode $revision $args")
if [[ "$mode" == status || "$mode" == clean ]]; then "${remote[@]}" </dev/null; exit; fi

temp="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-remote.XXXXXX")"
cleanup() {
  rm -rf -- "$temp"
  if [[ "$account" == home ]]; then
    ssh -nT -o BatchMode=yes -o ConnectTimeout=15 "playhouse-test@$host" "unlink '$lockdir/lock' && rmdir '$lockdir'"
  fi
}
trap cleanup EXIT
# Take the SSH client down with this script. The runner stops a run once the client's stdin to
# it ends; a client orphaned by a TERM sent to this script alone would keep the run going.
client=
stop() {
  # Its rsync uploads and ssh too: a background job ignores INT, and so do they.
  if [[ -n "$client" ]]; then
    pkill -TERM -P "$client" 2>/dev/null || true
    kill -TERM "$client" 2>/dev/null || true
  fi
  exit "$1"
}
trap 'stop 130' INT
trap 'stop 143' TERM
trap 'stop 129' HUP
bash scripts/linux/source-snapshot.sh "$temp/src.tar.gz"
# The Electron cases run a bundle built here (scripts/linux/electron-bundle.sh); the runner
# downloads, installs and builds nothing, and keeps the dependencies archive between runs.
electron_bundle=""
if [[ "$mode" == electron-* ]]; then
  electron_bundle="$(bash scripts/linux/electron-bundle.sh "$temp" amd64-test)"
elif [[ "$mode" == electron ]]; then
  electron_bundle="$(bash scripts/linux/electron-bundle.sh "$temp")"
fi
result=0
# Keep the lock-owning SSH channel open while rsync uses a second channel. It runs in the
# background so a signal reaches the traps above at once instead of after the whole run.
python3 - "$temp/src.tar.gz" "$target" "${connection[*]}" "$electron_bundle" "${remote[@]}" > "$temp/results.tar" <<'PY' &
import hashlib, shutil, subprocess, sys, time

source, target, transport, electron_bundle, *remote = sys.argv[1:]
with open(source, "rb") as archive:
    digest = hashlib.sha256(archive.read()).hexdigest()

def upload(directory, worker, path, name, label, options=("--partial", "--checksum"), attempts=3):
    for attempt in range(attempts):
        if worker.poll() is not None:
            sys.exit(worker.returncode or 1)
        if attempt:
            print("Resuming", label, "upload", file=sys.stderr)
            time.sleep(3)
        status = subprocess.call([
            "rsync", *options, "--timeout=120", "-e", transport,
            f"--rsync-path=flock -w 150 {directory}/upload.lock timeout 30m rsync",
            path, f"{target}:{directory}/{name}",
        ], stdout=sys.stderr)
        if status == 0:
            return
    sys.exit(status)

with subprocess.Popen(remote, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as worker:
    directory = worker.stdout.readline().strip().decode()
    if directory not in ("playhouse-runner/state/upload", "playhouse-seat-runner/state/upload"):
        worker.stdin.close()
        sys.exit(worker.wait() or 1)
    electron_line = ""
    if electron_bundle:
        deps, deps_digest, app, app_digest = electron_bundle.rstrip("\n").split("\t")
        cached = worker.stdout.readline().strip().decode()
        if not cached.startswith("electron-cached"):
            worker.stdin.close()
            sys.exit(worker.wait() or 1)
        if deps_digest in cached.split()[1:]:
            print("The runner already has these Electron dependencies.", file=sys.stderr)
        else:
            # In 8 MB chunks: rsync gives a chunk its final name only once it is complete, so after
            # a stalled connection (a relayed Tailscale link can stall) --ignore-existing resumes
            # from the first missing chunk. The worker joins them and checks the digest.
            print("Uploading the Electron dependencies to", target, file=sys.stderr)
            import os, tempfile
            # Inside the run's temporary directory, which the shell's EXIT trap removes.
            chunks = tempfile.mkdtemp(dir=os.path.dirname(source))
            subprocess.check_call(["split", "-b", "8m", deps, os.path.join(chunks, "part-")])
            upload(directory, worker, chunks + "/", f"electron-deps-{deps_digest}/", "Electron dependencies",
                   options=("--recursive", "--ignore-existing"), attempts=40)
            shutil.rmtree(chunks)
        upload(directory, worker, app, "electron-app.tar.gz", "Electron app")
        electron_line = f"{deps_digest} {app_digest}\n"
    print("Uploading Linux snapshot to", target, file=sys.stderr)
    upload(directory, worker, source, "source.tar.gz", "snapshot")
    worker.stdin.write((digest + "\n" + electron_line).encode())
    # Leave stdin open until the worker exits: it stops the run once stdin ends, so a
    # killed or timed-out host does not leave the runner building and testing for nobody.
    worker.stdin.flush()
    shutil.copyfileobj(worker.stdout, sys.stdout.buffer)
    sys.exit(worker.wait())
PY
client=$!
wait "$client" || result=$?
client=
if [[ -n "$output" && -s "$temp/results.tar" ]]; then
  mkdir -p -- "$(dirname "$output")"
  mkdir -- "$output"
  tar -xf "$temp/results.tar" -C "$output"
elif [[ -n "$output" && $result == 0 ]]; then
  echo 'Missing remote artifacts' >&2
  exit 1
fi
if [[ "$result" == 0 ]]; then
  case "$mode" in
    installed|electron-installed|update|electron-update)
      python3 scripts/linux/package-evidence.py --verify "$mode" "$output" <<< "${registry:-}" ;;
  esac
fi
exit "$result"
