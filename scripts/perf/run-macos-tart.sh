#!/usr/bin/env bash
# The macOS reference for the Linux performance harness (docs/linux-performance.md): runs the
# same scenarios on the same fixture sizes in the shared Tart VM, through the UI test build
# (PlayhouseUITestPerformanceHarness.swift), and times them from the app's own log.
#
# usage: scripts/perf/run-macos-tart.sh [--sizes small,large] [--runs 5] [--soak-minutes 10]
#                                       [--idle-seconds 30] [--out <dir>]
# Writes <out>/macos-<size>.json; scripts/linux/perf/report.py puts them beside the Linux numbers.
set -euo pipefail
repository_root="$(cd "$(dirname "$0")/../.." && pwd)"
sizes=small,large runs=5 soak=10 idle=30 out=""
while (($#)); do
  case "$1" in
    --sizes) sizes="$2"; shift 2 ;;
    --runs) runs="$2"; shift 2 ;;
    --soak-minutes) soak="$2"; shift 2 ;;
    --idle-seconds) idle="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done
out="${out:-$(mktemp -d /tmp/playhouse-perf-macos.XXXXXX)}"
mkdir -p "$out"
log="$out/macos-tart.log"
status=0
"$repository_root/scripts/test-ui-tart.sh" --reset-vm-state --perf-reference "$sizes:$runs:$soak:$idle" 2>&1 | tee "$log" || status=$?
artifacts="$(sed -n 's/^Tart UI run artifacts: //p' "$log" | tail -1)"
perf=""
if [[ -n "$artifacts" && -d "$artifacts" ]]; then
  perf="$(find "$artifacts" -maxdepth 3 -type d -name perf -path '*playhouse-ui.*' | head -1 || true)"
fi
if [[ -z "$perf" ]]; then
  printf 'The guest left no performance logs (exit %s); see %s.\n' "$status" "$log" >&2
  exit 1
fi
cp -R "$perf" "$out/macos-logs"
for size in ${sizes//,/ }; do
  python3 "$repository_root/scripts/perf/macos_report.py" "$perf" "$size" "$out/macos-$size.json" >/dev/null
done
printf 'macOS reference: %s (guest exit %s)\n' "$out" "$status" >&2
exit "$status"
