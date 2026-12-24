#!/usr/bin/env bash
# Runs a command on the current X display under a window manager, Openbox as on the GTK runner
# (test-visible.sh), so a frame, its extents and maximizing behave as on a desktop. Openbox can
# take several seconds to claim a display on a busy host; it is given 90 seconds.
set -uo pipefail
log="$(mktemp /tmp/openbox.XXXXXX.log)"
openbox >"$log" 2>&1 &
manager=$!
deadline=$((SECONDS + 90))
until [[ "$(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null)" == *"window id #"* ]]; do
  if (( SECONDS >= deadline )) || ! kill -0 "$manager" 2>/dev/null; then
    echo "Openbox did not claim the display; openbox log:" >&2
    cat "$log" >&2
    exit 1
  fi
  sleep 0.05
done
status=0
"$@" || status=$?
kill "$manager" 2>/dev/null || true
exit "$status"
