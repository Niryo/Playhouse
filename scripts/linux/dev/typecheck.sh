#!/usr/bin/env bash
# Typechecks the Linux UI runner on macOS in seconds, with only the named case files (the other
# tables become empty), so a half-written file elsewhere can't fail yours.
# usage: scripts/linux/dev/typecheck.sh Cases05.swift[,Cases06.swift]
set -u
source "$(dirname "$0")/common.sh"
tests="$dev_root/Playhouse/LinuxUITests"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
keep=" LinuxUIRunner.swift LinuxUICaseTables.swift $(cd "$tests"; ls LinuxUISupport*.swift | tr '\n' ' ') $(echo "${1:-}" | tr , ' ') "
stub="import Foundation"
for f in "$tests"/*.swift; do
  b=$(basename "$f")
  case "$keep" in
    *" $b "*) cp "$f" "$t/";;
    *) case $b in Cases*) n=${b#Cases}; n=${n%.swift}; stub="$stub
extension LinuxUIFixture { static let cases$n: [String: LinuxUICase] = [:] }";; esac;;
  esac
done
echo "$stub" > "$t/Stubs.swift"
cd "$t" && swiftc -typecheck *.swift 2>&1 | grep -E "error" -A4 | head -60
