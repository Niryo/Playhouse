#!/usr/bin/env bash
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cases="$(python3 "$scripts/check-test-parity.py" --list-linux-installed)"
if [[ -z "$cases" ]]; then exit 0; fi
output="${1:?Pass an artifact directory for the installed Linux cases.}"
fixtures="$(mktemp -d /tmp/playhouse-linux-installed-fixtures.XXXXXX)"
trap 'rm -rf -- "$fixtures"' EXIT

bash "$scripts/build-linux-update-fixtures.sh" "$fixtures"
while IFS= read -r test_case; do
  bash "$scripts/test-linux-update-docker.sh" "$fixtures" "$output/${test_case#test_}" --case "$test_case"
done <<<"$cases"
