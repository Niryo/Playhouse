#!/usr/bin/env bash
set -euo pipefail
usage() {
  echo "Usage: $0 core | bridge (--case ID ... | --ported) | ui OUTPUT (--case ID ... | --all) | screens OUTPUT | atoms OUTPUT | desktop-ui OUTPUT --case ID ... | desktop-screens OUTPUT | desktop-perf OUTPUT | status | clean" >&2
  exit 2
}
mode="${1:-}"
[[ -n "$mode" ]] || usage
shift
output=
case "$mode" in
  core|status|clean) (( $# == 0 )) || usage ;;
  bridge) (( $# )) || usage ;;
  ui|screens|atoms|desktop-ui|desktop-screens|desktop-perf)
    output="${1:-}"
    [[ -n "$output" && ! -e "$output" && ! -L "$output" ]] || usage
    [[ "$output" == /* ]] || output="$PWD/$output"
    shift
    if [[ "$mode" == *ui ]]; then (( $# )) || usage
    else (( $# == 0 )) || usage; fi ;;
  installed) echo 'Installed tests require ARM64. Remote desktop is x86_64. No local fallback.' >&2; exit 2 ;;
  *) usage ;;
esac
args=
if [[ "$mode" == bridge && $# == 1 && "$1" == --ported ]]; then
  args=--ported
elif [[ "$mode" == ui && $# == 1 && "$1" == --all ]]; then
  args=
else
  while (( $# )); do
    [[ "$1" == --case && "${2:-}" =~ ^test_[A-Za-z0-9_]+$ ]] || usage
    args="$args --case $2"
    shift 2
  done
fi

cd "$(dirname "$0")/.."
# Pass this checkout's worker without installing or racing to replace a shared script.
worker="$(base64 < scripts/linux/remote-worker.sh | tr -d '\n')"
remote() {
  local account=playhouse-test
  local options=(-T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=16)
  if [[ "$mode" == desktop-* ]]; then
    account=home
    python3 scripts/linux/desktop-lock.py "${options[@]}" "$account@100.127.106.16" \
      "bash -c \"\$(echo '$worker' | base64 -d)\" worker $mode $args"
    return
  fi
  ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=16 \
    playhouse-test@100.127.106.16 "bash -c \"\$(echo '$worker' | base64 -d)\" worker $mode $args"
}
if [[ "$mode" == status || "$mode" == clean ]]; then remote </dev/null; exit; fi

temp="$(mktemp -d "${TMPDIR:-/tmp}/playhouse-remote.XXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
git ls-files -z --cached --others --exclude-standard -- Playhouse Vendor scripts LICENSE |
  python3 -c '
import os, pathlib, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as archive:
    for name in sorted(set(sys.stdin.buffer.read().split(b"\0")) - {b""}):
        path = pathlib.Path(os.fsdecode(name))
        if any(p.is_symlink() for p in (path, *path.parents)):
            sys.exit(f"Refusing symlink in snapshot: {path}")
        if path.is_file():
            archive.add(path, recursive=False)
' "$temp/src.tar.gz"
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
