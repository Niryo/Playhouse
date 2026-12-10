#!/usr/bin/env bash
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
output="${1:?Pass an artifact directory for the installed Linux cases.}"
shift
registry="$(python3 "$scripts/check-test-parity.py" --list-linux-installed)"
cases=()
while (( $# )); do
  if [[ "$1" != --case || $# -lt 2 ]]; then
    printf 'Use --case followed by a named installed Linux contract.\n' >&2
    exit 2
  fi
  if ! grep -Fxq -- "$2" <<< "$registry" ||
    { (( ${#cases[@]} )) && printf '%s\n' "${cases[@]}" | grep -Fx -- "$2" >/dev/null; }; then
    printf 'Unknown or duplicate installed Linux case: %s\n' "$2" >&2
    exit 2
  fi
  cases+=("$2")
  shift 2
done
if (( ${#cases[@]} == 0 )); then
  while IFS= read -r case_id; do
    if [[ -n "$case_id" ]]; then
      cases+=("$case_id")
    fi
  done <<< "$registry"
fi
if (( ${#cases[@]} == 0 )); then exit 0; fi
fixtures="$(mktemp -d /tmp/playhouse-linux-installed-fixtures.XXXXXX)"
trap 'rm -rf -- "$fixtures"' EXIT

bash "$scripts/build-linux-update-fixtures.sh" "$fixtures"
for test_case in "${cases[@]}"; do
  bash "$scripts/test-linux-update-docker.sh" "$fixtures" "$output/${test_case#test_}" --case "$test_case"
done
