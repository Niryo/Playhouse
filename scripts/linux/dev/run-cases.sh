#!/usr/bin/env bash
# Builds this worktree in its Linux dev container and runs Linux UI cases there.
# usage: scripts/linux/dev/run-cases.sh [-j N] [-r] [-f Cases05.swift,Cases06.swift] (-a | test_case...)
#   -a  run every registered Linux UI case (the `ui` list in LinuxPortCases.json); only when the
#       whole suite is asked for (see "Which cases to run" in docs/linux-ui-porting.md).
#   -f  compile the runner from only these case files (the other tables become empty), so a
#       half-written file elsewhere can't break this build. Default: every file.
#   -j  run up to N cases at once (default 2; 3 suits a Docker VM with 6 CPUs).
#   -r  run optimized binaries (see RELEASE in common.sh): faster cases, much slower rebuilds.
# PLAYHOUSE_LINUX_UI_PROFILE=1 logs how long each command a case runs takes.
# Prints one line per case. Full logs: /tmp/playhouse-linux-dev/<key>/logs/<case>.log
# Artifacts: docker cp <container>:/ui-results/<case without test_>/<file> /tmp/...
set -u
# Bash reads a script while it runs it, so an edit to this file during a long run would have the
# rest of the run execute from shifted offsets. A brace group is read whole before it runs.
{
source "$(dirname "$0")/common.sh"
jobs=2; files=""; release=""; all=""
while getopts "j:f:ra" o; do case $o in j) jobs=$OPTARG;; f) files=$OPTARG;; r) release=1;; a) all=1;; *) exit 2;; esac; done
shift $((OPTIND-1))
if [[ -n "$all" ]]; then
  (( $# == 0 )) || { echo "Use -a by itself or name the cases." >&2; exit 2; }
  set -- $(python3 "$dev_root/scripts/check-test-parity.py" --list-linux-ui)
fi
(( $# )) || { echo "Name at least one test_ case." >&2; exit 2; }
started=$(date +%s)
dev_ensure_container; dev_check_disk
# The binaries and the runner come from snapshots named by their sources' hashes (see
# dev_build_snapshot_script), so a run with unchanged sources builds nothing. Runner snapshots
# are kept while recently used; each case's own folder is removed when it ends.
# Case artifacts are kept a day, for copying out a failure's evidence.
trap 'docker exec "$dev_container" bash -c "find /tmp -maxdepth 1 -name '"'"'playhouse-linux-ui.*'"'"' -mmin +90 -exec rm -rf {} + 2>/dev/null; find /ui-results -mindepth 1 -maxdepth 1 -mmin +1440 -exec rm -rf {} + 2>/dev/null; true"' EXIT
snapshot=$(docker exec "${dev_source_env[@]}" -e FILES="$files" -e RELEASE="$release" "$dev_container" bash -c "$dev_build_snapshot_script"'
runner_key=$( { cd /work/Playhouse/LinuxUITests && sha1sum *.swift; swift --version 2>&1; echo "files=$FILES layout=2"; } | sha1sum | cut -c1-16)
d=/build/snapshots/run-${app#/build/snapshots/app-}-$runner_key
if [ ! -e $d/.complete ]; then
  # Hard links, not symbolic ones: the CLI reports the path it runs from, which cases compare with
  # the path they launched it by. They take no space beside the app snapshot.
  rm -rf $d; cp -al "$app" $d; rm -f $d/.complete; mkdir -p $d/src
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
  swiftc *.swift -o $d/playhouse-linux-ui-runner 2>&1 | grep -E "error" -A3 | head -40 >&2
  test -x $d/playhouse-linux-ui-runner || { echo "RUNNER COMPILE FAILED" >&2; exit 4; }
  chmod -R a+rX $d
  touch $d/.complete
fi
touch $d
# Past the four most recent, a runner snapshot no case has started from for an hour is removed:
# every case start marks its snapshot used, so a long run elsewhere keeps its own.
ls -1dt /build/snapshots/run-* | tail -n +5 | while read -r old; do
  if [ -n "$(find "$old" -maxdepth 0 -mmin +60)" ]; then rm -rf "$old"; fi
done
dev_unlock
echo "SNAPSHOT=$d"
') || { printf '%s\n' "$snapshot"; echo "build failed"; exit 1; }
printf '%s\n' "$snapshot" | grep -v '^SNAPSHOT='
snapshot=$(printf '%s\n' "$snapshot" | sed -n 's/^SNAPSHOT=//p')
for c in "$@"; do
  while (( $(jobs -rp | wc -l) >= jobs )); do sleep 2; done
  (
    log="$dev_state/logs/$c.log"
    rm -f "$dev_state/logs/$c.status"
    docker exec "${dev_source_env[@]}" -e PLAYHOUSE_LINUX_UI_PREBUILT="$snapshot" ${PLAYHOUSE_TRACE:+-e PLAYHOUSE_TRACE=1} ${PLAYHOUSE_LINUX_UI_PROFILE:+-e PLAYHOUSE_LINUX_UI_PROFILE=1} ${PLAYHOUSE_GTK_DUMP:+-e PLAYHOUSE_GTK_DUMP=$PLAYHOUSE_GTK_DUMP} ${PLAYHOUSE_GTK_WARNING_TRACE:+-e PLAYHOUSE_GTK_WARNING_TRACE=1} -w /work/Playhouse "$dev_container" \
      bash -c "touch $snapshot; rm -rf /ui-results/${c#test_}; mkdir -p /ui-results; bash /src/scripts/linux/test-visible.sh /build/dev --case $c 2>&1" \
      | sed "s/\x1b\[[0-9;]*m//g" > "$log"
    st=${PIPESTATUS[0]}
    echo "$st" > "$dev_state/logs/$c.status"
    echo "$c exit=$st :: $(grep -v '^\s*$' "$log" | grep -vE 'warning|dbus-daemon|SpiRegistry|Gtk-WARNING|Gtk-CRITICAL|^\(playhouse|Glycin|libEGL' | tail -1 | cut -c1-300)"
  ) &
  sleep 1
done
wait
failed=()
for c in "$@"; do [[ "$(cat "$dev_state/logs/$c.status" 2>/dev/null)" == 0 ]] || failed+=("$c"); done
elapsed=$(( $(date +%s) - started ))
printf 'Linux UI cases: total=%s, passed=%s, failed=%s in %dm%02ds\n' "$#" $(( $# - ${#failed[@]} )) "${#failed[@]}" $(( elapsed / 60 )) $(( elapsed % 60 ))
(( ${#failed[@]} == 0 )) || { printf 'Failed: %s\n' "${failed[@]}"; exit 1; }
exit 0
}
