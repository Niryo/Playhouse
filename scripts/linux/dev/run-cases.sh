#!/usr/bin/env bash
# Builds this worktree in its Linux dev container and runs Linux UI cases there.
# usage: scripts/linux/dev/run-cases.sh [-j N] [-f Cases05.swift,Cases06.swift] test_case...
#   -f  compile the runner from only these case files (the other tables become empty), so a
#       half-written file elsewhere can't break this build. Default: every file.
#   -j  run up to N cases at once (default 2; don't go higher).
# Prints one line per case. Full logs: /tmp/playhouse-linux-dev/<key>/logs/<case>.log
# Artifacts: docker cp <container>:/ui-results/<case without test_>/<file> /tmp/...
set -u
source "$(dirname "$0")/common.sh"
jobs=2; files=""
while getopts "j:f:" o; do case $o in j) jobs=$OPTARG;; f) files=$OPTARG;; *) exit 2;; esac; done
shift $((OPTIND-1))
(( $# )) || { echo "Name at least one test_ case." >&2; exit 2; }
dev_ensure_container; dev_check_disk
run=$(date +%s)-$$-$RANDOM
# Remove this run's snapshot even when interrupted, and anything older runs left behind.
trap 'docker exec "$dev_container" bash -c "rm -rf /build/runs/$run; find /tmp -maxdepth 1 -name '"'"'playhouse-linux-ui.*'"'"' -mmin +90 -exec rm -rf {} + 2>/dev/null; find /build/runs -maxdepth 1 -mindepth 1 -mmin +240 -exec rm -rf {} + 2>/dev/null; true"' EXIT
docker exec -e FILES="$files" -e SNAPSHOT="/build/runs/$run" "$dev_container" bash -c "$dev_build_snapshot_script"'
d=$SNAPSHOT; mkdir -p $d/src
cp /work/Playhouse/LinuxUITests/*.swift $d/src/
cd $d/src
if [ -n "$FILES" ]; then
  keep="LinuxUIRunner.swift LinuxUICaseTables.swift $(ls LinuxUISupport*.swift 2>/dev/null) $(echo $FILES | tr , " ")"
  stub=""
  for f in Cases*.swift; do
    case " $keep " in *" $f "*) ;; *) t=cases${f#Cases}; t=${t%.swift}; stub="$stub
extension LinuxUIFixture { static let $t: [String: LinuxUICase] = [:] }"; rm $f;; esac
  done
  printf "import Foundation\n%s\n" "$stub" > Stubs.swift
fi
swiftc *.swift -o $d/playhouse-linux-ui-runner 2>&1 | grep -E "error" -A3 | head -40
test -x $d/playhouse-linux-ui-runner || { echo "RUNNER COMPILE FAILED"; exit 4; }
chmod -R a+rX $d
' || { echo "build failed"; exit 1; }
for c in "$@"; do
  while (( $(jobs -rp | wc -l) >= jobs )); do sleep 2; done
  (
    log="$dev_state/logs/$c.log"
    docker exec -e PLAYHOUSE_LINUX_UI_PREBUILT="/build/runs/$run" ${PLAYHOUSE_TRACE:+-e PLAYHOUSE_TRACE=1} ${PLAYHOUSE_GTK_DUMP:+-e PLAYHOUSE_GTK_DUMP=$PLAYHOUSE_GTK_DUMP} -w /work/Playhouse "$dev_container" \
      bash -c "rm -rf /ui-results/${c#test_}; mkdir -p /ui-results; bash /src/scripts/linux/test-visible.sh /build/dev --case $c 2>&1" \
      | sed "s/\x1b\[[0-9;]*m//g" > "$log"
    st=${PIPESTATUS[0]}
    echo "$c exit=$st :: $(grep -v '^\s*$' "$log" | grep -vE 'warning|dbus-daemon|SpiRegistry|Gtk-WARNING|Gtk-CRITICAL|^\(playhouse|Glycin|libEGL' | tail -1 | cut -c1-300)"
  ) &
  sleep 1
done
wait

