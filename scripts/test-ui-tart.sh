#!/usr/bin/env bash
set -euo pipefail

repository_root="${PLAYHOUSE_UI_TART_REPOSITORY_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
script_path="${repository_root}/scripts/test-ui-tart.sh"
vm_name="${PLAYHOUSE_UI_TART_VM:-playhouse-ui}"
# This directory is bind-mounted into the VM at boot, so it must resolve to the
# same path for every checkout. A TMPDIR-derived default is per-login-session on
# macOS and would make a running VM usable only by the session that started it.
artifact_root="${PLAYHOUSE_UI_TART_ARTIFACTS:-/tmp/playhouse-ui-tart-artifacts}"
export PLAYHOUSE_UI_LOCK_TIMEOUT_SECONDS="${PLAYHOUSE_UI_LOCK_TIMEOUT_SECONDS:-120}"

# Hold the host checkout's UI-test lock for the entire VM run.
# test-ui.sh sets the marker only when its caller already owns that host lock.
if [[ "${PLAYHOUSE_UI_TART_HOST_LOCKED:-0}" != "1" ]]; then
	exec "${repository_root}/scripts/with-e2e-lock.sh" -- env PLAYHOUSE_UI_TART_HOST_LOCKED=1 bash "${script_path}" "$@"
fi
if [[ "${PLAYHOUSE_UI_TART_IMMUTABLE:-0}" != "1" ]]; then
	immutable_runner="$(mktemp "${TMPDIR:-/tmp}/playhouse-ui-tart-runner.XXXXXX")"
	cp "${script_path}" "${immutable_runner}"
	chmod 700 "${immutable_runner}"
	exec env \
		PLAYHOUSE_UI_TART_IMMUTABLE=1 \
		PLAYHOUSE_UI_TART_IMMUTABLE_PATH="${immutable_runner}" \
		PLAYHOUSE_UI_TART_REPOSITORY_ROOT="${repository_root}" \
		bash "${immutable_runner}" "$@"
fi
original_args=("$@")

usage() {
	cat <<'USAGE'
Usage: scripts/test-ui-tart.sh [--vm <tart-vm>] [--stop-vm-after-run] [--reset-vm-state] [--show-vm] [--live-provider <claude|codex>] [--case <case-id>]...
       scripts/test-ui-tart.sh [--vm <tart-vm>] [--stop-vm-after-run] [--reset-vm-state] --atom-references
       scripts/test-ui-tart.sh [--vm <tart-vm>] [--stop-vm-after-run] [--reset-vm-state] --electron [--atoms] [--case <case-id>]...
       scripts/test-ui-tart.sh --transcript-benchmark | --transcript-check
       scripts/test-ui-tart.sh [--vm <tart-vm>] --perf-reference <sizes>:<runs>:<soak minutes>:<idle seconds>

Runs visible UI tests in a persistent Tart macOS VM. It snapshots the checkout
inside the VM and copies test artifacts back to the host.
Pass --show-vm to open the VM display through Screen Sharing.
The VM remains running for subsequent focused runs by default.
Pass --atom-references to render the macOS atom snapshot references in the VM
instead of running UI tests, replacing scripts/atom-snapshots/macos.
Pass --electron to run the Electron Playwright parity suite in the VM instead of
XCTest: it builds the app-bundled CLI and daemon, runs the ported cases (only the
named ones with --case) against isolated real stores, then compares their screen
captures with scripts/screen-snapshots/macos on the host (electron/parity/compare.py).
Pass PLAYHOUSE_UI_SCREEN_WIDTH=1920 PLAYHOUSE_UI_SCREEN_HEIGHT=1200 for captures.
Add --atoms to --electron to also capture the Electron atom snapshots
(scripts/atom-snapshots/catalog-fixtures.json) and compare them with
scripts/atom-snapshots/macos; --atoms without --case captures only the atoms.
Pass --perf-reference to drive the Linux performance harness's scenarios on macOS
instead of running UI tests; scripts/perf/run-macos-tart.sh runs it and reads the results.
Pass --stop-vm-after-run to stop it after this invocation.
Pass --reset-vm-state to terminate leftover app/test processes first.
The runner holds the host repository's .e2e.lock for the full UI test session.
Pass --live-provider only when the guest has that provider's CLI and a login
(Claude Code for claude, Codex CLI for codex). --live-codex is shorthand for
--live-provider codex.

Environment:
  PLAYHOUSE_UI_TART_VM         VM name (default: playhouse-ui)
  PLAYHOUSE_UI_TART_ARTIFACTS  Host artifact root
  PLAYHOUSE_TEST_ARTIFACT_RETENTION_HOURS Hours to keep earlier runs' artifacts (default: 48)
  PLAYHOUSE_UI_SCREEN_WIDTH    Guest screen width in points for the run (default: 1280)
  PLAYHOUSE_UI_SCREEN_HEIGHT   Guest screen height in points for the run (default: 960)
  PLAYHOUSE_UI_TEST_TIMEOUT_SECONDS Per-case XCTest allowance (default: 180)
  --live-provider <provider>   Run live UI cases against claude or codex; guest access is required
  --stop-vm-after-run          Stop the persistent VM after this run
  --reset-vm-state             Reset guest app/test processes before this run
USAGE
}

ui_cases=()
show_vm=0
live_provider=""
keep_vm=1
reset_vm_state=0
atom_references=0
electron=0
electron_atoms_requested=0
perf_reference=""
transcript_mode=""
while (($#)); do
	case "$1" in
		--vm)
			if (($# < 2)) || [[ "$2" == --* ]]; then
				printf 'Expected a Tart VM name after --vm.\n' >&2
				exit 2
			fi
			vm_name="$2"
			shift 2
			;;
		--case)
			if (($# < 2)) || [[ "$2" == --* ]]; then
				printf 'Expected a test case ID after --case.\n' >&2
				exit 2
			fi
			ui_cases+=(--case "$2")
			shift 2
			;;
		--show-vm)
			show_vm=1
			shift
			;;
		--keep-vm)
			keep_vm=1
			shift
			;;
		--stop-vm-after-run)
			keep_vm=0
			shift
			;;
		--reset-vm-state)
			reset_vm_state=1
			shift
			;;
		--transcript-benchmark|--transcript-check)
			if [[ -n "$transcript_mode" ]]; then
				printf 'Select one transcript mode.\n' >&2
				exit 2
			fi
			transcript_mode="$1"
			shift
			;;
		--perf-reference)
			# scripts/perf/run-macos-tart.sh: <sizes>:<runs>:<soak minutes>:<idle seconds>.
			perf_reference="${2:?--perf-reference needs <sizes>:<runs>:<soak minutes>:<idle seconds>}"
			shift 2
			;;
		--atom-references)
			atom_references=1
			shift
			;;
		--electron)
			electron=1
			shift
			;;
		--atoms)
			electron_atoms_requested=1
			shift
			;;
		--live-codex)
			live_provider=codex
			shift
			;;
		--live-provider)
			if (($# < 2)) || [[ "$2" != claude && "$2" != codex ]]; then
				printf 'Expected claude or codex after --live-provider.\n' >&2
				exit 2
			fi
			live_provider="$2"
			shift 2
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			printf 'Unknown argument: %s\n' "$1" >&2
			usage >&2
			exit 2
			;;
	esac
done

# Bash 3.2 treats expanding an empty array under `set -u` as an unbound
# variable. Pass an explicit sentinel so full-suite runs remain portable.
if [[ -n "$transcript_mode" ]]; then
	if (( ${#ui_cases[@]} || atom_references || electron || electron_atoms_requested )) || [[ -n "$live_provider$perf_reference" ]]; then
		printf 'Run the transcript benchmark separately from other UI cases.\n' >&2
		exit 2
	fi
	ui_cases=("$transcript_mode")
elif (( atom_references == 1 )); then
	if ((${#ui_cases[@]} > 0)) || [[ -n "$live_provider" ]]; then
		printf 'Use --atom-references without --case or --live-provider.\n' >&2
		exit 2
	fi
	ui_cases=(--atom-references)
elif (( electron_atoms_requested == 1 && electron == 0 )); then
	printf 'Use --atoms with --electron.\n' >&2
	exit 2
elif (( electron == 1 )); then
	if [[ -n "$live_provider" || -n "$perf_reference" ]]; then
		printf 'Use --electron without --live-provider or --perf-reference.\n' >&2
		exit 2
	fi
	atoms_flag=()
	(( electron_atoms_requested == 1 )) && atoms_flag=(--atoms)
	ui_cases=(--electron ${atoms_flag[@]+"${atoms_flag[@]}"} ${ui_cases[@]+"${ui_cases[@]}"})
elif [[ -n "$perf_reference" ]]; then
	if ((${#ui_cases[@]} > 0)) || [[ -n "$live_provider" ]]; then
		printf 'Use --perf-reference without --case or --live-provider.\n' >&2
		exit 2
	fi
	ui_cases=(--perf-harness "$perf_reference")
elif ((${#ui_cases[@]} == 0)); then
	ui_cases=(--all-cases)
fi

# Repository locks are worktree-local, while a Tart VM is shared host-wide.
# Serialize startup, reuse, execution, and cleanup for each VM.
if [[ "${PLAYHOUSE_UI_TART_VM_LOCKED:-0}" != "1" ]]; then
	vm_lock_name="${vm_name//\//_}"
	runner="${PLAYHOUSE_UI_TART_IMMUTABLE_PATH:-${script_path}}"
	exec python3 "${repository_root}/scripts/with-file-lock.py" \
		"/tmp/playhouse-ui-tart-${vm_lock_name}.lock" \
		env PLAYHOUSE_UI_TART_VM_LOCKED=1 bash "${runner}" ${original_args[@]+"${original_args[@]}"}
fi

if ! command -v tart >/dev/null 2>&1; then
	printf 'Tart is required but was not found in PATH.\n' >&2
	exit 1
fi
if ! tart list --quiet | rg -Fxq -- "$vm_name"; then
	printf 'Tart VM %q was not found. Create or clone the VM first.\n' "$vm_name" >&2
	exit 1
fi

run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
# The artifact root is a predictable path under sticky /tmp and the whole
# checkout is copied through it, so it must be a private directory we own.
if [[ -L "$artifact_root" ]]; then
	printf 'Refusing to use a symlink as the Tart artifact root: %s\n' "$artifact_root" >&2
	exit 74
fi
mkdir -p "$artifact_root"
if [[ ! -O "$artifact_root" ]]; then
	printf 'Refusing to use a Tart artifact root owned by another user: %s\n' "$artifact_root" >&2
	exit 74
fi
chmod 700 "$artifact_root"
# Every run keeps its .xcresult for screenshot export and triage. Drop runs
# past the retention window so the shared root does not grow without bound.
python3 "${repository_root}/scripts/prune-test-artifacts.py" \
	--root "$artifact_root" --age-from run-id --keep "$run_id"
run_artifacts="${artifact_root}/${run_id}"
mkdir -p "$run_artifacts"
launch_log="${run_artifacts}/tart-run.log"
vm_pid=""
vm_started=0
# A kept-alive VM carries no checkout-specific state: the artifact mount is the
# same path for every checkout, per-run artifacts are namespaced by run_id, and
# the guest source snapshot is a fixed shared path. Any run holding the VM lock
# may therefore reuse whatever is already running.
vm_attached=0

cleanup() {
	status=$?
	trap - EXIT INT TERM
	# Stop a VM this run touched when it never became usable, or when asked to.
	if { (( vm_started == 1 && vm_attached == 0 )) || (( keep_vm == 0 )); } &&
		(( vm_started == 1 || vm_attached == 1 )); then
		tart stop "$vm_name" >/dev/null 2>&1 || true
		if [[ -n "$vm_pid" ]]; then
			wait "$vm_pid" 2>/dev/null || true
		fi
	fi
	# The host transfer copy is only needed until the guest snapshots it; drop it
	# on every exit so full checkouts do not accumulate under the shared /tmp root.
	if [[ -n "${source_sync_root:-}" ]]; then
		rm -rf -- "$source_sync_root" || true
	fi
	if (( status != 0 )) && [[ -f "$launch_log" ]]; then
		printf '\nTart VM launch log: %s\n' "$launch_log" >&2
		tail -40 "$launch_log" >&2 || true
	fi
	rm -f "${PLAYHOUSE_UI_TART_IMMUTABLE_PATH:-}"
}
trap cleanup EXIT INT TERM

start_vm() {
	printf 'Starting Tart VM %s for UI run %s...\n' "$vm_name" "$run_id"
	tart_display_args=(--no-graphics)
	if (( show_vm == 1 )); then
		tart_display_args=(--vnc)
	fi
	python3 - "$launch_log" "${tart_display_args[@]}" --no-audio \
		--dir="artifacts:${artifact_root}" \
		"$vm_name" <<'PY' &
import subprocess
import sys
import os

log_path = sys.argv[1]
arguments = sys.argv[2:]
try:
    os.setsid()
except PermissionError:
    pass
for descriptor in range(3, 256):
    try:
        os.close(descriptor)
    except OSError:
        pass
with open(log_path, "ab", buffering=0) as log_file:
    child = subprocess.Popen(
        ["tart", "run", *arguments],
        stdin=subprocess.DEVNULL,
        stdout=log_file,
        stderr=subprocess.STDOUT,
        start_new_session=True,
        env={key: value for key, value in os.environ.items() if key != "CI"},
        close_fds=True,
    )
    raise SystemExit(child.wait())
PY
	vm_pid=$!
	vm_started=1
}

wait_for_guest() {
	local guest_ready=0
	for _ in $(seq 1 180); do
		if tart exec "$vm_name" /usr/bin/true >/dev/null 2>&1; then
			guest_ready=1
			break
		fi
		if (( vm_started == 1 )) && ! kill -0 "$vm_pid" 2>/dev/null; then
			printf 'Tart VM exited before the guest agent became available.\n' >&2
			exit 1
		fi
		sleep 2
	done
	if (( guest_ready == 0 )); then
		printf 'Timed out waiting for Tart guest agent in VM %q.\n' "$vm_name" >&2
		exit 1
	fi
}

guest_shares_artifact_root() {
	tart exec "$vm_name" /bin/test -d "/Volumes/My Shared Files/artifacts/${run_id}" >/dev/null 2>&1
}

# Once the guest kernel has restarted its GPU (it writes a .gpuRestart report),
# WebKit's GPU process keeps hanging until the VM reboots, and a web view's
# content process can stall for good. A reused VM in that state is rebooted
# before the run instead of failing WebKit cases partway through it.
guest_gpu_restarted_since_boot() {
	tart exec "$vm_name" /bin/bash -c '
		boot=$(/usr/sbin/sysctl -n kern.boottime | /usr/bin/sed -E "s/^[{] sec = ([0-9]+),.*/\1/")
		for report in /Library/Logs/DiagnosticReports/*.gpuRestart; do
			[[ -e "$report" ]] || continue
			(( $(/usr/bin/stat -f %m "$report") > boot )) && exit 0
		done
		exit 1
	' >/dev/null 2>&1
}

# The VM lock is held, so no other run is using the VM being restarted.
restart_vm() {
	vm_attached=0
	tart stop "$vm_name" >/dev/null 2>&1 || true
	start_vm
	wait_for_guest
	# A failed stop leaves the old VM answering; never run against its share.
	if ! guest_shares_artifact_root; then
		printf 'Tart VM %s still does not share %s after a restart. Stop it with `tart stop %s` and rerun.\n' "$vm_name" "$artifact_root" "$vm_name" >&2
		exit 74
	fi
}

if tart list --format json | python3 -c '
import json
import sys

name = sys.argv[1]
for vm in json.load(sys.stdin):
    if vm.get("Name", vm.get("name")) == name and vm.get("Running", vm.get("running", False)):
        raise SystemExit(0)
raise SystemExit(1)
' "$vm_name"; then
	vm_attached=1
	printf 'Reusing already-running Tart VM %s.\n' "$vm_name"
	wait_for_guest
	# Directory shares are fixed at boot. This run's freshly created artifact
	# directory is visible in the guest only if the VM shares this artifact root;
	# otherwise it was booted by an older runner or with a different
	# PLAYHOUSE_UI_TART_ARTIFACTS.
	if ! guest_shares_artifact_root; then
		printf 'Running Tart VM %s does not share %s (booted by another runner); restarting it with this artifact root.\n' "$vm_name" "$artifact_root"
		restart_vm
	elif guest_gpu_restarted_since_boot; then
		printf 'Running Tart VM %s has restarted its GPU since boot (a .gpuRestart report in /Library/Logs/DiagnosticReports), which leaves WebKit hanging; restarting it.\n' "$vm_name"
		restart_vm
	fi
else
	start_vm
	wait_for_guest
fi
vm_attached=1

if (( show_vm == 1 )); then
	if [[ ! -t 0 ]]; then
		printf 'The --show-vm setup pause requires an interactive terminal.\n' >&2
		exit 2
	fi
	printf 'The VM display is open. Configure Accessibility permission in the guest if needed, then press Return to start the UI test (Ctrl-C to cancel).\n'
	read -r
fi

# The guest picks its screen size at boot, and it has come up both 1024 and 2560 points wide.
# Window sizes, layout limits and scroll extents in the UI cases follow from it, so every run
# uses the same screen. The setter is compiled once into the guest and reused.
ui_screen_width="${PLAYHOUSE_UI_SCREEN_WIDTH:-1280}"
ui_screen_height="${PLAYHOUSE_UI_SCREEN_HEIGHT:-960}"
if ! tart exec -i "$vm_name" /bin/bash -c '
	set -e
	tool_dir="$HOME/PlayhouseUITestRuns/bin"
	mkdir -p "$tool_dir"
	source="$tool_dir/set-display-mode.swift"
	cat > "$source.new"
	if ! cmp -s "$source.new" "$source" || [[ ! -x "$tool_dir/set-display-mode" ]]; then
		mv "$source.new" "$source"
		xcrun swiftc -O "$source" -o "$tool_dir/set-display-mode"
	else
		rm -f "$source.new"
	fi
	"$tool_dir/set-display-mode" "$1" "$2"
' _ "$ui_screen_width" "$ui_screen_height" <<'SWIFT'
import CoreGraphics
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3, let width = Int(arguments[1]), let height = Int(arguments[2]) else {
	FileHandle.standardError.write(Data("usage: set-display-mode <width> <height>\n".utf8))
	exit(2)
}
let display = CGMainDisplayID()
if let current = CGDisplayCopyDisplayMode(display), current.width == width, current.height == height {
	exit(0)
}
let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
let modes = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
guard let mode = modes.first(where: { $0.width == width && $0.height == height && $0.isUsableForDesktopGUI() }) else {
	FileHandle.standardError.write(Data("No \(width)x\(height) display mode is available.\n".utf8))
	exit(1)
}
var configuration: CGDisplayConfigRef?
guard CGBeginDisplayConfiguration(&configuration) == .success,
	  CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil) == .success,
	  CGCompleteDisplayConfiguration(configuration, .forSession) == .success else {
	FileHandle.standardError.write(Data("Could not switch the display to \(width)x\(height).\n".utf8))
	exit(1)
}
SWIFT
then
	printf 'Could not set the Tart guest screen to %sx%s points.\n' "$ui_screen_width" "$ui_screen_height" >&2
	exit 1
fi

# The task status sounds the cases trigger would reach the host's speakers through Tart's
# audio pass-through. The guest keeps its output device, so the app's sound playback (and
# the cases asserting it) is unchanged, but its output is muted on every run, including a
# reused VM.
if ! guest_muted="$(tart exec "$vm_name" /usr/bin/osascript \
	-e 'set volume output muted true' -e 'output muted of (get volume settings)' 2>/dev/null)" \
	|| [[ "$guest_muted" != "true" ]]; then
	printf 'Warning: could not mute the Tart guest audio output; task sounds may be audible on the host.\n' >&2
fi

printf 'Running UI tests in VM-local source snapshot...\n'
source_sync_root="${run_artifacts}/source"
mkdir -p "$source_sync_root"
# Git metadata and build outputs are not needed in the VM (the snapshot gets its own
# repository below); copying them through the shared mount exhausted its file handles.
if ! rsync -a --delete --exclude='.git' --exclude='.build/' --exclude='DerivedData/' --exclude='build/' --exclude='*.xcresult/' --exclude='node_modules/' --exclude='.idea/' --exclude='xcuserdata/' --exclude='.tmp-*' --exclude='.e2e.lock' --exclude='*.profraw' --exclude='__pycache__/' --exclude='*.pyc' "${repository_root}/" "${source_sync_root}/"; then
	printf 'Could not synchronize the current checkout into the Tart artifact share.\n' >&2
	exit 74
fi
# The host's load decides how fast every guest step runs: other VMs and builds on
# the host have slowed whole cases past their allowance. Sample it every 20 seconds
# with its busiest processes, so a slow or timed-out case can be matched to it.
host_load_log="${run_artifacts}/host-load.log"
host_runner_pid=$$
(
	while kill -0 "$host_runner_pid" 2>/dev/null; do
		printf '%s load=%s top=%s\n' "$(date -u +%H:%M:%S)" "$(sysctl -n vm.loadavg | awk '{ print $2 }')" \
			"$(ps -Ao pcpu=,pid=,comm= -r | head -3 | awk '{ cpu = $1; pid = $2; sub(/^ *[0-9.]+ +[0-9]+ +/, ""); n = split($0, path, "/"); printf "%s%s[%s]:%s", (NR > 1 ? "," : ""), path[n], pid, cpu }')"
		sleep 20
	done
) > "$host_load_log" 2>/dev/null &
host_load_sampler_pid=$!
set +e
tart exec -i "$vm_name" /bin/bash -s -- "$run_id" "${live_provider:-none}" "$reset_vm_state" "${PLAYHOUSE_UI_BATCH_SIZE:-}" "${PLAYHOUSE_UI_BUILD_TIMEOUT_SECONDS:-}" "${PLAYHOUSE_UI_TEST_TIMEOUT_SECONDS:-}" "${ui_cases[@]}" <<'GUEST_SCRIPT'
set -uo pipefail
run_id="$1"
shift
live_provider="$1"
shift
reset_vm_state="$1"
shift
ui_batch_size="$1"
shift
if [[ -n "$ui_batch_size" ]]; then
	export PLAYHOUSE_UI_BATCH_SIZE="$ui_batch_size"
fi
ui_build_timeout_seconds="$1"
shift
if [[ -n "$ui_build_timeout_seconds" ]]; then
	export PLAYHOUSE_UI_BUILD_TIMEOUT_SECONDS="$ui_build_timeout_seconds"
fi
ui_test_timeout_seconds="$1"
shift
if [[ -n "$ui_test_timeout_seconds" ]]; then
	export PLAYHOUSE_UI_TEST_TIMEOUT_SECONDS="$ui_test_timeout_seconds"
fi
if [[ "$live_provider" == "none" ]]; then
	live_provider=""
fi
reset_failed=0
if [[ "$reset_vm_state" == "1" ]]; then
	pkill -x Playhouse >/dev/null 2>&1 || true
	pkill -x PlayhouseUITests-Runner >/dev/null 2>&1 || true
	pkill -x "Diagnostics Reporter" >/dev/null 2>&1 || true
	pkill -f 'xcodebuild.*Playhouse' >/dev/null 2>&1 || true
	for _ in $(seq 1 40); do
		if ! pgrep -x Playhouse >/dev/null 2>&1 &&
			! pgrep -x PlayhouseUITests-Runner >/dev/null 2>&1 &&
			! pgrep -f 'xcodebuild.*Playhouse' >/dev/null 2>&1; then
			break
		fi
		sleep 0.25
	done
	if pgrep -x Playhouse >/dev/null 2>&1 ||
		pgrep -x PlayhouseUITests-Runner >/dev/null 2>&1 ||
		pgrep -f 'xcodebuild.*Playhouse' >/dev/null 2>&1; then
		reset_failed=1
	fi
fi
if [[ "${1:-}" == "--all-cases" ]]; then
	shift
fi
if [[ ! "$run_id" =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]+$ ]]; then
	printf 'Invalid Tart UI run ID: %s\n' "$run_id" >&2
	exit 2
fi
artifact_root="/Volumes/My Shared Files/artifacts"
source_root="${artifact_root}/${run_id}/source"
snapshot_root="${HOME}/PlayhouseUITestRuns/${run_id}"
# Deliberately a fixed path, not per-run: test-ui.sh keys the guest's reusable
# Xcode DerivedData off this directory, so a per-run path would cold-build every
# time. It is checkout-agnostic, and the host-wide VM lock serializes runs.
source_snapshot_root="${HOME}/PlayhouseUITestRuns/SourceSnapshot"
source_snapshot_owner="${HOME}/PlayhouseUITestRuns/.source-snapshot-owner"
source_snapshot_owner_contents="Playhouse Tart owns this reusable source snapshot (v1)."
guest_tmp="/tmp/playhouse-ui-tart-${run_id}"
guest_log="${snapshot_root}/ui-test.log"
guest_artifacts="${artifact_root}/${run_id}"
daemon_memory_log="${guest_artifacts}/daemon-memory.log"
daemon_sampler_pid=""

# Samples the bridge daemon's resident memory every 20 seconds for the whole run.
# It lives in the run itself, so a VM restart before the run cannot lose it, and
# it ends with the run even when the run is killed without running its traps.
start_daemon_sampler() {
	local runner_pid=$$
	(
		while kill -0 "$runner_pid" 2>/dev/null; do
			for pid in $(pgrep -x playhouse-daemon); do
				rss_kb="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')"
				[[ -n "$rss_kb" ]] && printf '%s pid=%s rss_mb=%s\n' "$(date +%H:%M:%S)" "$pid" "$(( rss_kb / 1024 ))"
			done
			sleep 20
		done
	) > "$daemon_memory_log" 2>/dev/null &
	daemon_sampler_pid=$!
}

stop_daemon_sampler() {
	[[ -n "$daemon_sampler_pid" ]] || return 0
	kill "$daemon_sampler_pid" >/dev/null 2>&1 || true
	wait "$daemon_sampler_pid" 2>/dev/null || true
	daemon_sampler_pid=""
	printf 'Daemon memory peak: %s MB (%s)\n' \
		"$(awk -F'rss_mb=' '$2 + 0 > peak { peak = $2 + 0 } END { print peak + 0 }' "$daemon_memory_log" 2>/dev/null || echo 0)" \
		"$daemon_memory_log"
}

export_early_failure() {
	status=$?
	stop_daemon_sampler >/dev/null 2>&1
	mkdir -p "$snapshot_root" "$guest_tmp" "$guest_artifacts" 2>/dev/null || exit "$status"
	if [[ ! -f "$guest_log" ]]; then
		printf 'Guest UI runner exited before XCTest started (status %s).\n' "$status" > "$guest_log"
	fi
	ditto "$guest_log" "${guest_artifacts}/ui-test.log" >/dev/null 2>&1 || true
	printf '%s\n' "$status" > "${guest_artifacts}/exit-status.txt" 2>/dev/null || true
	exit "$status"
}
trap export_early_failure EXIT
mkdir -p "$snapshot_root" "$guest_tmp"
if ! mkdir -p "$guest_artifacts"; then
	printf 'Cannot create host artifact share path %s; guest run data is retained at %s.\n' "$guest_artifacts" "$snapshot_root" >&2
	exit 74
fi
if [[ ! -d "$source_root/Playhouse.xcodeproj" ]]; then
	printf 'Shared source directory is unavailable or missing Playhouse.xcodeproj: %s\n' "$source_root" >&2
	printf 'The running VM was likely started outside this runner or with a different PLAYHOUSE_UI_TART_ARTIFACTS; stop it with `tart stop` and rerun.\n' >&2
	exit 2
fi
if ! xcode-select -p >/dev/null 2>&1; then
	printf 'Xcode command line tools are not configured in the VM.\n' >&2
	exit 2
fi
if [[ -n "$live_provider" ]] && ! command -v "$live_provider" >/dev/null 2>&1; then
	printf 'Live %s UI execution requires the %s CLI inside the VM. Configure guest access first.\n' "$live_provider" "$live_provider" >&2
	exit 2
fi

if [[ -L "$source_snapshot_owner" ]]; then
	printf 'Refusing to use a symlink as the VM source snapshot ownership marker: %s\n' "$source_snapshot_owner" >&2
	exit 74
fi
if [[ -e "$source_snapshot_owner" ]] && [[ "$(cat "$source_snapshot_owner")" != "$source_snapshot_owner_contents" ]]; then
	printf 'Refusing to replace the VM source snapshot without its ownership marker: %s\n' "$source_snapshot_root" >&2
	exit 74
fi
if [[ -e "$source_snapshot_root" ]]; then
	if [[ ! -f "$source_snapshot_owner" ]]; then
		printf 'Refusing to replace an unowned VM source snapshot: %s\n' "$source_snapshot_root" >&2
		exit 74
	fi
	rm -rf -- "$source_snapshot_root"
fi
mkdir -p "$source_snapshot_root"
printf '%s\n' "$source_snapshot_owner_contents" > "$source_snapshot_owner"
if ! rsync -a --exclude='.git' --exclude='.build/' --exclude='DerivedData/' --exclude='build/' --exclude='*.xcresult/' --exclude='node_modules/' --exclude='.idea/' --exclude='xcuserdata/' --exclude='.tmp-*' --exclude='.e2e.lock' --exclude='*.profraw' --exclude='__pycache__/' --exclude='*.pyc' "${source_root}/" "${source_snapshot_root}/"; then
	printf 'Could not create the VM-local source snapshot; guest run data is retained at %s.\n' "$snapshot_root" >&2
	exit 74
fi
# The host's Git metadata is not copied (a linked worktree's .git file would point
# at an unmounted common directory anyway). The snapshot only needs local repository
# identity for app-profile.sh, so give this disposable copy its own metadata.
if [[ ! -d "${source_snapshot_root}/.git" ]]; then
	rm -f "${source_snapshot_root}/.git"
	git -C "$source_snapshot_root" init --quiet
fi
printf 'VM-local source snapshot: %s\n' "$source_snapshot_root"
printf 'Xcode: %s\n' "$(xcodebuild -version | tr '\n' ' ')"

# The base image restores a large Terminal window over newly launched apps.
# Close it so macOS UI automation sees the app's visible window consistently.
osascript -e 'tell application "Terminal" to quit' >/dev/null 2>&1 || true
# XCTest intentionally exercises process failures. Keep macOS crash reports in
# artifacts/logs instead of letting Diagnostics Reporter block later UI actions.
defaults write com.apple.CrashReporter DialogType none
pkill -x "Diagnostics Reporter" >/dev/null 2>&1 || true
sleep 2

if [[ -n "$live_provider" ]]; then
	printf '%s\n' "$live_provider" > /tmp/playhouse-live-ui-integration
	export PLAYHOUSE_RUN_LIVE_INTEGRATION=1
	export PLAYHOUSE_LIVE_PROVIDER="$live_provider"
fi
if (( reset_failed == 1 )); then
	printf 'Guest reset did not finish: an existing Playhouse or Xcode test process is still running.\n' | tee "$guest_log"
	test_status=74
elif [[ "${1:-}" == "--transcript-benchmark" || "${1:-}" == "--transcript-check" ]]; then
	set +e
	(
		set -e
		cd "$source_snapshot_root"
		export TMPDIR="$guest_tmp/"
		results="$guest_tmp/playhouse-ui.transcript"
		if [[ "$1" == "--transcript-benchmark" ]]; then
			scripts/benchmark-transcript.sh --out "$results"
		else
			# docs/transcript-performance.md specifies four real-board scenarios.
			build_flag=()
			for surface in task chat; do
				for turns in 20 200; do
					PLAYHOUSE_TRANSCRIPT_BENCHMARK_ONLY="$surface" PLAYHOUSE_BENCHMARK_TURNS="$turns" PLAYHOUSE_BENCHMARK_SCROLL=1 \
						scripts/benchmark-transcript.sh ${build_flag[@]+"${build_flag[@]}"} --runs 1 --out "$results/$surface-$turns"
					build_flag=(--skip-build)
				done
			done
			python3 scripts/check-transcript-performance.py "$results"
		fi
	) 2>&1 | tee "$guest_log"
	test_status=${PIPESTATUS[0]}
	set -e
elif [[ "${1:-}" == "--electron" ]]; then
	# The Electron parity suite: Playwright drives the Electron app against the same app-bundled
	# CLI and daemon the CLI suite builds, each case in its own isolated real store.
	shift
	electron_cases=()
	electron_atoms=0
	while (($#)); do
		if [[ "$1" == --atoms ]]; then electron_atoms=1; shift; continue; fi
		[[ "$1" == --case && -n "${2:-}" ]] || { printf 'Unexpected Electron argument: %s\n' "$1" >&2; exit 2; }
		electron_cases+=("$2")
		shift 2
	done
	set +e
	(
		set -e
		export PATH="/opt/homebrew/opt/node@24/bin:/opt/homebrew/bin:${PATH}"
		source "${source_snapshot_root}/scripts/app-profile.sh"
		playhouse_load_app_profile "${source_snapshot_root}"
		build_info="$(python3 "${source_snapshot_root}/scripts/prepare-e2e-build.py" --root "${source_snapshot_root}" \
			--profile-bundle-id "${PLAYHOUSE_PROFILE_BUNDLE_ID}" --architecture "$(uname -m)")"
		derived_data="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["derivedData"])' "$build_info")"
		cd "${source_snapshot_root}/electron"
		pnpm install --frozen-lockfile
		# Fetch Electron's binary once, before parallel Playwright workers would each start the
		# package's lazy download into the same folder.
		node node_modules/electron/install.js
		pnpm check
		pnpm test:wire
		grep=()
		if ((${#electron_cases[@]})); then
			pattern="$(IFS='|'; printf '%s' "${electron_cases[*]}")"
			grep=(--grep "\\b(${pattern})\$")
		fi
		bin="${derived_data}/Build/Products/Debug/Playhouse.app/Contents/MacOS"
		# --atoms alone captures only the atom snapshots; with --case (or neither) the cases run.
		# A failed case doesn't stop the atom captures: the run fails with every capture it could make.
		PLAYHOUSE_TEST_BUILD=1 pnpm build
		cases_status=0
		if (( electron_atoms == 0 || ${#electron_cases[@]} > 0 )); then
			# The selected names also reach the tests, so a case that runs only when selected by
			# name (a benchmark) can tell; Playwright's --grep is not visible to a test.
			PLAYHOUSE_BIN="$bin" PLAYHOUSE_ELECTRON_ARTIFACTS="${guest_artifacts}/electron" TMPDIR="$guest_tmp" \
				PLAYHOUSE_ELECTRON_SELECTED_CASES="$(IFS='|'; printf '%s' "${electron_cases[*]-}")" \
				PLAYHOUSE_TEST_BUILD=1 pnpm exec playwright test ${grep[@]+"${grep[@]}"} || cases_status=$?
		fi
		if (( electron_atoms == 1 )); then
			PLAYHOUSE_BIN="$bin" TMPDIR="$guest_tmp" TZ=UTC LANG=en_US.UTF-8 \
				node capture-atoms.mjs "${guest_artifacts}/electron/atom_snapshots"
		fi
		exit "$cases_status"
	) 2>&1 | tee "$guest_log"
	test_status=${PIPESTATUS[0]}
	set -e
elif [[ "${1:-}" == "--atom-references" ]]; then
	# The references are the macOS source of truth for the Linux atom comparison. UTC and
	# en_US match the Docker image, so dates and number formats render the same text.
	# The app's asset catalog is compiled beside the tool, where SwiftUI finds an Icon's `asset`.
	set +e
	(
		set -e
		build=(--package-path "${source_snapshot_root}/Playhouse" --scratch-path "${HOME}/PlayhouseUITestRuns/AtomSnapshotsBuild")
		swift build "${build[@]}" --product playhouse-atom-snapshots
		bin="$(swift build "${build[@]}" --show-bin-path)"
		xcrun actool "${source_snapshot_root}/Playhouse/Assets.xcassets" --compile "$bin" --platform macosx \
			--minimum-deployment-target 14.0 --output-partial-info-plist "${guest_tmp}/assets.plist" >/dev/null
		TZ=UTC LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 TMPDIR="$guest_tmp" "$bin/playhouse-atom-snapshots" \
			"${source_snapshot_root}/scripts/atom-snapshots/catalog-fixtures.json" \
			"${source_snapshot_root}/Playhouse/Resources/PluginRuntime" "${guest_artifacts}/atom-references"
	) 2>&1 | tee "$guest_log"
	test_status=${PIPESTATUS[0]}
	set -e
else
	set +e
	start_daemon_sampler
	PLAYHOUSE_UI_TART_GUEST=1 PLAYHOUSE_UI_TESTS_CONFIRMED=1 PLAYHOUSE_UI_DASHBOARD=0 PLAYHOUSE_UI_TEST_TIMEOUT_SECONDS="${PLAYHOUSE_UI_TEST_TIMEOUT_SECONDS:-180}" TMPDIR="$guest_tmp" "${source_snapshot_root}/scripts/test-ui.sh" "$@" 2>&1 | tee "$guest_log"
	test_status=${PIPESTATUS[0]}
	# Not in a pipeline: a subshell could neither wait for the sampler nor clear its PID.
	stop_daemon_sampler > "${guest_tmp}/daemon-memory-peak.txt"
	tee -a "$guest_log" < "${guest_tmp}/daemon-memory-peak.txt"
	set -e
fi
if [[ -n "$live_provider" ]]; then
	rm -f /tmp/playhouse-live-ui-integration
fi

artifact_copy_status=0
trap - EXIT
if ! ditto "$guest_log" "${guest_artifacts}/ui-test.log"; then
	printf 'Failed to copy the UI test log to the host artifact share.\n' >&2
	artifact_copy_status=1
fi
if [[ -n "${guest_tmp:-}" && -d "$guest_tmp" ]]; then
	while IFS= read -r -d '' test_output; do
		if ! ditto "$test_output" "${guest_artifacts}/$(basename "$test_output")"; then
			printf 'Failed to copy test output %s to the host artifact share.\n' "$test_output" >&2
			artifact_copy_status=1
		fi
	done < <(find "$guest_tmp" -maxdepth 1 -type d -name 'playhouse-ui.*' -print0)
fi
if ! printf '%s\n' "$test_status" > "${guest_artifacts}/exit-status.txt"; then
	printf 'Failed to write the UI test exit status to the host artifact share.\n' >&2
	artifact_copy_status=1
fi
if (( artifact_copy_status != 0 )); then
	printf 'Artifact export was incomplete; guest run data is retained at %s.\n' "$snapshot_root" >&2
	exit 74
fi
printf 'Host artifacts: %s\n' "$guest_artifacts"
if (( test_status != 0 )); then
	printf 'Failure diagnostics are attached in the xcresult bundles under %s.\n' "$guest_artifacts"
fi
rm -rf -- "$snapshot_root"
if [[ -n "${guest_tmp:-}" ]]; then
	rm -rf -- "$guest_tmp"
fi
exit "$test_status"
GUEST_SCRIPT
test_status=$?
set -e
kill "$host_load_sampler_pid" >/dev/null 2>&1 || true
wait "$host_load_sampler_pid" 2>/dev/null || true
printf 'Host load (1-minute average): median %s, peak %s (%s)\n' \
	"$(awk -F'load=' '{ split($2, value, " "); print value[1] + 0 }' "$host_load_log" | sort -n | awk '{ v[NR] = $1 } END { print (NR ? v[int((NR + 1) / 2)] : 0) }')" \
	"$(awk -F'load=' '{ split($2, value, " "); if (value[1] + 0 > peak) peak = value[1] + 0 } END { print peak + 0 }' "$host_load_log")" \
	"$host_load_log"
# `tart exec` can report success for a guest script that failed (a reference render that
# crashed left the old references in place), so the status the guest recorded decides.
if (( test_status == 0 )) && [[ -s "${run_artifacts}/exit-status.txt" ]]; then
	test_status="$(tr -dc '0-9' < "${run_artifacts}/exit-status.txt")"
	test_status="${test_status:-1}"
fi

if (( electron == 1 )) && [[ -d "${run_artifacts}/electron" ]]; then
	# Pixel diffs need Pillow, which the host has and the guest does not.
	set +e
	python3 "${repository_root}/electron/parity/compare.py" "${run_artifacts}/electron"
	compare_status=$?
	set -e
	if (( test_status == 0 && compare_status != 0 )); then
		test_status=$compare_status
	fi
	printf 'Electron comparison: %s\n' "${run_artifacts}/electron/comparison/report.html"
fi
if (( atom_references == 1 && test_status == 0 )); then
	references="${repository_root}/scripts/atom-snapshots/macos"
	find "$references" -maxdepth 1 -name '*.png' -delete
	cp "${run_artifacts}/atom-references/"*.png "${run_artifacts}/atom-references/environment.json" "$references/"
	printf 'Updated the macOS atom references in %s\n' "$references"
fi
printf 'Tart UI run artifacts: %s\n' "$run_artifacts"
exit "$test_status"
