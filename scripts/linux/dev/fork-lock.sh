#!/usr/bin/env bash
# Runs a command holding the machine-wide SwiftCrossUI fork lock, so only one agent at a time edits
# the fork checkout, commits, pushes, and bumps the pin in Package.swift and Package.resolved.
# usage: scripts/linux/dev/fork-lock.sh <command...>
exec python3 -c 'import fcntl,subprocess,sys
f=open("/tmp/playhouse-swift-cross-ui-fork.lock","w"); fcntl.flock(f,fcntl.LOCK_EX)
sys.exit(subprocess.call(sys.argv[1:]))' "$@"
