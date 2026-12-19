#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
size="$1" runs="$2" soak="$3" idle="$4" only="$5"
PLAYHOUSE_E2E_CODEX_EXECUTABLE="$FIX/codex-fixture-long-history-success" \
  python3 "$here/seed.py" "$size" > "$PERF_SESSION/fixture.json"
printf 'Measuring the %s fixture…\n' "$size" >&2
python3 "$here/driver.py" "$PERF_SESSION/fixture.json" "$PERF_SESSION/result.json" \
  --runs "$runs" --soak-minutes "$soak" --idle-seconds "$idle" --only "$only"
