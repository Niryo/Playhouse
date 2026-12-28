#!/usr/bin/env bash
set -euo pipefail
[[ "$(uname -m):$(dpkg --print-architecture)" == x86_64:amd64 && -f /run/.containerenv ]]
export PLAYHOUSE_AMD64_FIXTURE=1
mode="$2"
package=playhouse
prefix=
if [[ "$mode" == electron-* ]]; then
  package=playhouse-electron
  prefix=electron-
  mkdir /electron-inputs
  ln -s /electron-deps/{runtime,headers} /electron-app/{app,node-pty} /electron-inputs/
  cp -a /electron-app/driver /driver
fi
ln -s /ui-results /update-results
if [[ -z "${3:-}" ]]; then
  python3 /src/scripts/linux/package-evidence.py --digest "$mode" >/ui-results/assertions
  echo "$mode amd64 $PLAYHOUSE_PERF_REVISION $PLAYHOUSE_PERF_SNAPSHOT" | tee /ui-results/revision
  bash /src/scripts/linux/build-update-fixtures-in-container.sh "$1" "$package"
  if [[ "$mode" == *installed ]]; then
    python3 /src/scripts/check-test-parity.py --list-linux-installed >/ui-results/registry
    exit 0
  fi
fi
bash "/src/scripts/linux/test-${prefix}update-in-container.sh" "${3:-}"
apt-get purge -y "$package"
paths=("/usr/lib/$package" "/usr/bin/$package" "/usr/bin/$package-cli")
if [[ "$package" == playhouse ]]; then paths+=(/usr/bin/playhouse-daemon); fi
for path in "${paths[@]}"; do [[ ! -e "$path" && ! -L "$path" ]]; done
if dpkg-query -W "$package" 2>/dev/null; then exit 1; fi
echo "${3:-$mode} passed" > /ui-results/result
