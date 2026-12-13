#!/usr/bin/env bash
# A persistent GTK Playhouse session in this worktree's dev container, for debugging a case
# much faster than full runs. PHS=<1-9> (default 1) picks an independent sandbox on display :7<n>.
# usage: scripts/linux/dev/sandbox.sh start     build, then launch the app with isolated data and fixtures
#        scripts/linux/dev/sandbox.sh x '<cmd>'  run <cmd> as the app user in the session; $CLI, $APP,
#                                                $FIX and DISPLAY are set. App log: /tmp/phsandbox<n>/app.log
#        scripts/linux/dev/sandbox.sh stop       quit the session and delete its build and data
set -u
source "$(dirname "$0")/common.sh"
N=${PHS:-1}
case "${1:-}" in
start)
  "$0" stop >/dev/null 2>&1
  dev_ensure_container; dev_check_disk
  docker exec -e N="$N" -e SNAPSHOT="/tmp/phsandbox$N/bin" "$dev_container" bash -c 'rm -rf /tmp/phsandbox$N'
  docker exec "${dev_source_env[@]}" -e N="$N" -e SNAPSHOT="/tmp/phsandbox$N/bin" "$dev_container" bash -c "$dev_build_snapshot_script"'
    mkdir -p "$SNAPSHOT"; cp -a "$app/." "$SNAPSHOT/"; dev_unlock
    d=/tmp/phsandbox$N
    mkdir -m 700 $d/data $d/runtime
    bridge=$(python3 -c "import json, sys; print(json.load(open(sys.argv[1]))[\"bridgeIdentifier\"])" "$SNAPSHOT/playhouse-identity.json")
    python3 /src/scripts/prepare-e2e-fixture.py --fixture-root $d/fixtures >/dev/null
    bash /src/scripts/install-ui-provider-fixtures.sh $d/fixtures
    cat > $d/env <<ENV
export DISPLAY=:7$N
export PLAYHOUSE_DATA_DIRECTORY=$d/data
export PLAYHOUSE_E2E_DEFAULTS_SUITE=$d/data/preferences
export PLAYHOUSE_BRIDGE_SERVICE_NAME=$bridge.sandbox$N
export PLAYHOUSE_MUTE_SOUNDS=1
export PLAYHOUSE_WORKTREE_LABEL="Playhouse UI Test Worktree"
export XDG_RUNTIME_DIR=$d/runtime
export XDG_CONFIG_HOME=$d/config
export GTK_A11Y=atspi GDK_BACKEND=x11 GSK_RENDERER=cairo
export CODEX_HOME=$d/data/codex-home
export PLAYHOUSE_E2E_CODEX_EXECUTABLE=$d/fixtures/codex-fixture-ui
export PLAYHOUSE_E2E_CLAUDE_EXECUTABLE=none PLAYHOUSE_E2E_OPENCODE_EXECUTABLE=none
export PATH=$d/fixtures/gh-fixture:/usr/local/bin:/usr/bin:/bin
export CLI=$d/bin/playhouse-cli APP=$d/bin/playhouse FIX=$d/fixtures
ENV
    chown -R ubuntu:ubuntu $d
    setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env bash -c "
      source $d/env
      Xvfb :7$N -screen 0 1920x1200x24 >/dev/null 2>&1 &
      sleep 1
      dbus-daemon --session --fork --print-address=1 > $d/dbus
      export DBUS_SESSION_BUS_ADDRESS=\$(cat $d/dbus)
      echo export DBUS_SESSION_BUS_ADDRESS=\$DBUS_SESSION_BUS_ADDRESS >> $d/env
      openbox >/dev/null 2>&1 &
      sleep 0.5
      PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER=$d/fixtures/suggested-parent setsid \$APP > $d/app.log 2>&1 < /dev/null &
      echo started
    "
  '
  ;;
x)
  shift
  docker exec -e N="$N" "$dev_container" setpriv --reuid=ubuntu --regid=ubuntu --init-groups --reset-env \
    bash -c "source /tmp/phsandbox$N/env; $*"
  ;;
stop)
  docker exec -e N="$N" "$dev_container" bash -c 'for p in $(pgrep -u ubuntu -f "phsandbox$N/"); do kill $p; done; pkill -u ubuntu -f "Xvfb :7$N"; rm -rf /tmp/phsandbox$N; true'
  ;;
*)
  echo "usage: PHS=<n> $0 start|x '<cmd>'|stop" >&2; exit 2
  ;;
esac
