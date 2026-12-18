#!/usr/bin/env bash
set -euo pipefail
options=(-c release --scratch-path /build/release --force-resolved-versions -Xswiftc -DDEBUG)
for product in playhouse playhouse-cli playhouse-daemon; do
  swift build "${options[@]}" --product "$product"
done
bin="$(swift build "${options[@]}" --show-bin-path)"
mkdir /tmp/phperf-bin
cp -a "$bin"/{playhouse,playhouse-cli,playhouse-daemon,GRDB_GRDB.bundle} Resources/PluginRuntime /tmp/phperf-bin/
bash /src/scripts/linux/stage-desktop-assets.sh "$PWD" /tmp/phperf-bin/Assets/{PlayhouseLogo,AppIcon}.png
source /src/scripts/app-profile.sh
playhouse_load_app_profile /src
playhouse_write_linux_build_identity /tmp/phperf-bin "${PLAYHOUSE_PROFILE_BUNDLE_ID}.e2e.linux"

for size in small large; do
  SIZE="$size" DISPLAY_NUMBER="${DISPLAY#:}" bash /src/scripts/linux/perf/prepare.sh
  dir=/tmp/phperf/$size
  status=0
  setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env env XAUTHORITY="$XAUTHORITY" \
    bash -ec 'source "/tmp/phperf/$1/env"; export GSK_RENDERER=gl
      trap "pkill -u ubuntu -f $PERF_SESSION/ || true" EXIT
      dbus-run-session -- bash /src/scripts/linux/perf/measure.sh "$@"' \
    bash "$size" 5 10 30 "" 2>&1 | tee "/ui-results/linux-$size.log" || status=$?
  for file in perf.log app.log; do
    if [[ -f "$dir/$file" ]]; then cp "$dir/$file" "/ui-results/linux-$size-$file"; fi
  done
  if (( status )); then exit "$status"; fi
  cp "$dir/result.json" "/ui-results/linux-$size.json"
done
python3 /src/scripts/linux/perf/report.py /ui-results
