#!/usr/bin/env bash
set -euo pipefail
usage() {
  echo "Usage: $0 core | bridge (--case ID ... | --ported) | ui OUTPUT (--case ID ... | --all) | screens OUTPUT | atoms OUTPUT | desktop-ui OUTPUT --case ID ... | desktop-screens OUTPUT | home-perf OUTPUT [benchmark options] | desktop-perf OUTPUT [benchmark options] | perf OUTPUT [--sizes small,large] [--runs N] [--soak-minutes N] [--idle-seconds N] [--only LIST] | status | clean" >&2
  exit 2
}
mode="${1:-}"
[[ -n "$mode" ]] || usage
shift
output=
case "$mode" in
  core|status|clean) (( $# == 0 )) || usage ;;
  bridge) (( $# )) || usage ;;
  ui|screens|atoms|desktop-ui|desktop-screens|home-perf|desktop-perf|perf)
    output="${1:-}"
    [[ -n "$output" && ! -e "$output" && ! -L "$output" ]] || usage
    [[ "$output" == /* ]] || output="$PWD/$output"
    shift
    if [[ "$mode" == *ui ]]; then (( $# )) || usage
    elif [[ "$mode" != *perf ]]; then (( $# == 0 )) || usage; fi ;;
  installed) echo 'Installed tests require ARM64. Remote desktop is x86_64. No local fallback.' >&2; exit 2 ;;
  *) usage ;;
esac
args=
if [[ "$mode" == bridge && $# == 1 && "$1" == --ported ]]; then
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
    [[ "$1" == --case && "${2:-}" =~ ^test_[A-Za-z0-9_]+$ ]] || usage
    args="$args --case $2"
    shift 2
  done
fi

cd "$(dirname "$0")/.."
revision="$(git rev-parse HEAD)"
worker_path=scripts/linux/remote-worker.sh
account=playhouse-test
if [[ "$mode" == home-perf ]]; then
  host="${PLAYHOUSE_LINUX_REMOTE_HOST:-100.127.106.16}"
  [[ "$host" == 100.127.106.16 ]] || exit 2
  account=home
  # Expose only a read-only handle to the same flock inode across accounts.
  lockdir=$(ssh -T -o BatchMode=yes "playhouse-test@$host" 'set -e
    d=$(mktemp -d /tmp/ph-lock.XXXXXXXX)
    ln playhouse-runner/state/lock "$d/lock"
    chmod 711 "$d"
    echo "$d"')
  [[ "$lockdir" =~ ^/tmp/ph-lock\.[a-zA-Z0-9]{8}$ ]] || exit 2
  args="$lockdir $args"
elif [[ "$mode" == desktop-* ]]; then
  worker_path=scripts/linux/remote-desktop.sh
  mode="${mode#desktop-}"
fi
# Pass this checkout's worker without installing or racing to replace a shared script.
worker="$(base64 < "$worker_path" | tr -d '\n')"
remote() {
  ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=16 \
    "$account@${PLAYHOUSE_LINUX_REMOTE_HOST:-100.127.106.16}" "bash -c \"\$(echo '$worker' | base64 -d)\" worker $mode $revision $args"
}
if [[ "$mode" == status || "$mode" == clean ]]; then remote </dev/null; exit; fi

temp="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-remote.XXXXXX")"
cleanup() {
  rm -rf -- "$temp"
  if [[ "$account" == home ]]; then
    ssh -nT -o BatchMode=yes "playhouse-test@$host" "unlink '$lockdir/lock' && rmdir '$lockdir'"
  fi
}
trap cleanup EXIT
bash scripts/linux/source-snapshot.sh "$temp/src.tar.gz"
result=0
remote < "$temp/src.tar.gz" > "$temp/results.tar" || result=$?
if [[ -n "$output" && -s "$temp/results.tar" ]]; then
  mkdir -p -- "$(dirname "$output")"
  mkdir -- "$output"
  tar -xf "$temp/results.tar" -C "$output"
elif [[ -n "$output" && $result == 0 ]]; then
  echo 'Missing remote artifacts' >&2
  exit 1
fi
exit "$result"
