#!/usr/bin/env bash
set -euo pipefail
source /src/scripts/linux/perf/options.sh
perf_options "$@"
{
  if [[ "${PERF_NATIVE:-0}" == 1 ]]; then
    echo 'Profile: home X11 seat, Podman, GL'
    python3 /src/scripts/linux/perf/x11-compositor.py
    glxinfo -B | tee /dev/stderr | grep 'Accelerated: yes'
    glxinfo -B
    xdpyinfo | grep dimensions
    GDK_BACKEND=x11 python3 /src/scripts/linux/perf/monitor.py
    gtk4-query-settings | grep -E "gtk-theme-name|gtk-application-prefer-dark-theme|gtk-xft-dpi"
  else
  echo 'Profile: CI-like, Xvfb 1920x1200x24, Openbox, Cairo software rendering'
  fi
  echo 'Swift build: release -O, -DDEBUG, per-file optimization, one build job'
  printf 'Base revision: %s\nSource archive SHA256: %s\n' "$PLAYHOUSE_PERF_REVISION" "$PLAYHOUSE_PERF_SNAPSHOT"
  printf 'Fixtures: %s\nRuns: %s\nSoak minutes: %s\nIdle seconds: %s\nScenarios: %s\n' "$sizes" "$runs" "$soak" "$idle" "${only:-all}"
  date -u
  cat /etc/os-release
  uname -smr
  lscpu
  swift --version
  pkg-config --modversion gtk4
} > /ui-results/conditions.txt
bash /src/scripts/linux/perf/build.sh /tmp/phperf-bin /build -Xswiftc -no-whole-module-optimization 2>&1 | tee /ui-results/build.log

sha256sum /tmp/phperf-bin/{playhouse,playhouse-cli,playhouse-daemon} >> /ui-results/conditions.txt
result=0
display=80
for size in ${sizes//,/ }; do
  display=$((display + 1))
  SIZE="$size" DISPLAY_NUMBER="$display" bash /src/scripts/linux/perf/prepare.sh
  dir=/tmp/phperf/$size
  status=0
  if [[ "${PERF_NATIVE:-0}" == 1 ]]; then
    (source "$dir/env"; exec dbus-run-session -- bash /src/scripts/linux/perf/measure.sh "$size" "$runs" "$soak" "$idle" "$only") 2>&1 | tee "/ui-results/linux-$size.log" || status=$?
  else
  setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env \
    bash -ec 'source "/tmp/phperf/$1/env"; exec dbus-run-session -- bash /src/scripts/linux/perf/xvfb.sh "$@"' \
    bash "$size" "$runs" "$soak" "$idle" "$only" 2>&1 | tee "/ui-results/linux-$size.log" || status=$?
  fi
  for file in "$dir"/{perf.log,app.log,fixture.json,error-*.png}; do
    if [[ -f "$file" ]]; then cp "$file" "/ui-results/linux-$size-${file##*/}"; fi
  done
  if [[ -f "$dir/result.json" ]]; then cp "$dir/result.json" "/ui-results/linux-$size.json"
  elif (( status == 0 )); then status=1
  fi
  if (( status )); then result=$status; fi
done
python3 /src/scripts/linux/perf/report.py /ui-results
exit "$result"
