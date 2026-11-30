#!/usr/bin/env bash
# Removes this worktree's dev container and its build-cache volume (run it when the task ends).
set -u
source "$(dirname "$0")/common.sh"
docker rm -f "$dev_container" >/dev/null 2>&1 || true
docker volume rm "$dev_volume" >/dev/null 2>&1 || true
rm -rf "$dev_state"
echo "Removed $dev_container and $dev_volume."
