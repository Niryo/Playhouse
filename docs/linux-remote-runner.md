# Home Linux runner

> **Paused.** Linux testing is paused while the app is migrated to Electron on macOS (see "Linux tests are paused" in `AGENTS.md`). `scripts/test-linux-remote.sh` refuses every mode except `status` and `clean` unless `PLAYHOUSE_ALLOW_LINUX_TESTS=1` is set, which only an explicit request from the user authorizes.

Run from the checkout with SSH key access to home and playhouse-test on 100.127.106.16
over Tailscale. Use the repository client instead of the old pilot in ~/.local/bin.

```sh
scripts/test-linux-remote.sh status
scripts/test-linux-remote.sh core
scripts/test-linux-remote.sh bridge --case test_task_progress_reports_publish_persist_and_clear
scripts/test-linux-remote.sh ui /tmp/gtk-results --case test_task_progress_reports_publish_persist_and_clear
scripts/test-linux-remote.sh clean
```

Repeat --case for a batch. Use a new directory for each artifact run.
Bridge supports --ported. Only use ui OUTPUT --all with explicit authorization.
screens OUTPUT and atoms OUTPUT run snapshot checks. For native amd64 test
packages use installed, electron-installed, update or electron-update with a fresh
OUTPUT. See [package evidence](../electron/parity/README.md#native-x86_64-package-evidence).
Shipping verification still requires ARM64. Never
substitute a local run or modify the personal desktop for VMware tests.

The client sends its worker over SSH and uses rsync to upload a compressed snapshot of tracked and
nonignored files under Playhouse, Vendor, scripts and LICENSE. Keep secrets out
of these paths. Symlinks are rejected. No Git history or remote Git writes.
Install rsync on the client and both runner accounts. Each account retains
one private archive in its runner's state/upload directory for incremental
transfers. The client makes up to three attempts within a 30-minute upload
window. If the controlling SSH session drops, rerun the command with a fresh
output path to reuse partial data. The worker verifies SHA-256 before extraction.
The dedicated account needs Bash, flock, Python 3, GNU tar, rootless Podman
and ~/playhouse-runner. No permanent script installation is needed.

All jobs share the pilot's state/lock under that directory. They queue for
up to one hour (exit 75 on contention), including clean. Status reports busy
immediately. Four CPUs, 7.5 GiB RAM, swap pressure and one writable SwiftPM
tree favor one job and one Swift build worker. GTK cases run sequentially.
The lock covers source replacement, build, test, result transfer and teardown.
Tests run in a disposable container with a read-only source mount. GTK UI cases
and screen comparisons run there on a private virtual screen (see below), so they
need no monitor, desktop login or home account. Logs stream to stderr. Artifacts return even on test failure.

## Virtual screen for GTK UI and screen comparisons

`ui` and `screens` run as playhouse-test, under the same shared lock as `core`,
`bridge` and `atoms`. `scripts/linux/test-visible.sh` gives every case its own
display and session:

| Setting | Value |
| --- | --- |
| X server | Xvfb, one per case (`xvfb-run -a`) |
| Screen | 1920 × 1200, 24-bit color, 96 DPI |
| GTK scale | 1 (`GDK_SCALE=1`), X11 backend, Cairo renderer |
| Window manager | Openbox (as the CI-like `perf` baseline) |
| Compositor | none |
| Session bus | a private `dbus-run-session` per case |

1920 × 1200 at scale 1 matches the guest display the macOS screen references are
captured at in Tart, and the exporter normalizes those references to one pixel per
point, so the 1680 × 900 app window is compared pixel for pixel. Openbox gives the
window manager behavior the cases rely on (focus, stacking, `_NET_*` hints). No
compositor runs: the GTK shims already draw popups square and arrowless with
their windows filled on a display without one (see
[Linux UI porting](linux-ui-porting.md)), and earlier isolated `screens` runs
passed every gated comparison on this setup
([screen comparisons](../scripts/screen-snapshots/README.md)). A compositor adds
window shadows and `_GTK_FRAME_EXTENTS` margins to captures, which shrank the
window crops below 1680 × 900 on the real seat; the real-seat modes cover it.

The virtual screen can't be turned off, takes no human input and is not shared
with other applications. It does not exercise GPU rendering, a real compositor,
vsync or 4K/200% scaling; use the real-seat modes below for those.

The worker reaps the named test container and run directory before tests
and on exit. A host that goes away (killed, timed out, interrupted) does not
end the remote SSH session, so the host keeps the worker's stdin open for the
whole run and the worker treats stdin ending as abandonment: it removes the
container, stops its build and exits, which frees the shared lock within
seconds and logs `playhouse-runner` to the account's journal. A worker still
queued for the lock leaves the queue the same way. `test-linux-remote.sh`
stops its SSH client when it gets INT, TERM or HUP, so signalling the script
alone is enough; an orphaned client would keep the run alive. After a hard
kill of the worker itself use clean or the next run. The container has
a 45-minute timeout per invocation, so batch long suites. The latest mirror,
image and Swift cache persist. A Dockerfile or lockfile change or a cache
over 12 GiB replaces the build tree before reuse. Builds require 15 GiB free.
These thresholds are not hard quotas. Podman metadata and base layers may
persist. Status lists storage and containers. Clean preserves warm caches.
If a Swift build was interrupted or failed, the next job removes compiler
output (pilot out directory, native target tree and build database) while
retaining dependency checkouts. The pinned toolchain uses its native SwiftPM
backend without debug symbols, with one job and batches of up to three files. Podman limits the
container to 5 GiB with no additional swap.

## Performance and real desktop checks

Run the CI-like baseline under the existing remote account lock:

```sh
scripts/test-linux-remote.sh perf /tmp/playhouse-perf-small --sizes small
scripts/test-linux-remote.sh perf /tmp/playhouse-perf-large --sizes large
```

Both sizes are selected by default, with five repetitions, a ten-minute soak and
30-second idle samples. Each invocation builds an optimized, isolation-enabled
snapshot and starts a private 1920×1200 Xvfb display with Openbox and Cairo per
size. Cairo builds use per-file release optimization within the runner’s 5 GiB
container limit. The native build uses SwiftPM’s default release optimization. The budget is three hours per container, including the build. Preserve
each fresh output directory, including `conditions.txt`, raw metrics and logs.
GTK UI cases and screen comparisons use the virtual screen above by default. The
real home X11 seat on 100.127.106.16 is only for explicit real-desktop and
performance checks: `desktop-ui OUTPUT --case ID`, `desktop-screens OUTPUT`,
`desktop-perf OUTPUT` and `home-perf OUTPUT`. These run in rootless Podman on
that seat. Reserve the display for trusted tests. Both SSH accounts are required
for the shared lock. Core, bridge, atom snapshots and the explicit CI-like perf
baseline remain isolated.

Before using the seat, the worker checks that home owns the active, unlocked X11
session on seat0 and :0, that `xrandr --listmonitors` on :0 reports at least one
monitor, and that GL is accelerated. With every output disconnected (the screen
turned off, on another input or unplugged) it stops at once with "No monitor is
connected to the home seat (all outputs disconnected); turn on the screen or use
the virtual-screen modes (ui, screens)." Report the real-desktop check as blocked
then; a virtual-screen run is not real-desktop evidence.

### Unattended desktop preflight

Use SSH with BatchMode to check both accounts. This preflight applies only to the real-seat modes. On home, check loginctl list-sessions, podman info, DISPLAY=:0 xrandr --listmonitors (at least one monitor) and DISPLAY=:0 glxinfo -B. Verify the local home X11 session on seat0 and :0. Never switch during another job. Activation and unlock of that existing session are authorized on this runner. Set sid to its current ID in the home shell.

```sh
(
  set -eu
  : "${sid:?select the current graphical session}"
  prop() { loginctl show-session "$sid" -p "$1" --value; }
  case "$(id -un)" in home) ;; *) exit 1 ;; esac
  test "$(prop User)" = "$(id -u)"
  test "$(prop Remote)" = no
  test "$(prop Seat)" = seat0
  test "$(prop Type)" = x11
  active() { loginctl show-seat seat0 -p ActiveSession --value; }
  recover() {
    loginctl --no-ask-password "$1" "$sid" || sudo -n loginctl "$1" "$sid"
  }
  test "$(active)" = "$sid" || recover activate
  test "$(prop LockedHint)" = no || recover unlock-session
  test "$(active)" = "$sid"
  test "$(prop Active)" = yes
  test "$(prop LockedHint)" = no
)
```

Check the exit status. LightDM may own the seat despite an unlocked hint.
If recovery requires authentication, an administrator can provision a
root-owned helper restricted to the dedicated account's own local X11 seat,
validating ownership at each invocation and allowing only activation and unlock.
Do not grant unrestricted sudo or wildcard access to loginctl, store passwords,
disable authentication or change lock settings. Verify recovery from a locked
test session before relying on it. After logout or reboot a new graphical
login may still be necessary.

### Native package and visual evidence

On an administrator-provisioned disposable amd64 installation, build the native
test package from a writable snapshot with the pinned SwiftPM lockfile copied
to Playhouse/Package.resolved. Run from the Playhouse subdirectory:

```sh
PLAYHOUSE_LINUX_AMD64_DESKTOP_TEST=1 bash ../scripts/linux/build-deb.sh \
  0.0.0+desktoptest /tmp/playhouse-package-build /tmp/playhouse-test-debs \
  development 0 "$(git rev-parse HEAD)"
```

Record `dpkg-deb --info`, the SHA-256 and install output. Have the administrator
install only on the disposable test installation. Package registration,
dependencies and systemd units affect the machine. Check the app menu launcher
and icon, decorations, header actions, rounded corners and window controls.
Exercise board navigation, task creation, conversations, menus and Settings in
both theme variants at 100% and 200% when the desktop supports those settings.
Capture the app window and record the actual GTK theme, monitor mode, desktop
scale, session protocol and GPU for each setting. Switch themes and scale only
in the provisioned session. Record Wayland and fractional-scale results
separately if offered. XTest timings require X11.

Retain a separately provisioned arm64 desktop for installing and checking the
shipping package. The supported arm64 procedure is documented in
[Linux port readiness](linux-port-readiness.md#package-and-installed-smoke-test). The normal packaging command remains arm64-only. Collect the equivalent launcher and workflow
evidence there and record the exact package build and commit.

### Real-desktop tests and benchmark on the home seat

Reserve the entire desktop for trusted test code. X11 gives the container access
to the live display and input. The container isolates stores and dependencies,
but other applications on this display can affect or receive input. Close them
before testing. On 100.127.106.16 use SSH keys for both accounts. Verify home
owns the active unlocked X11 seat on :0 and has rootless Podman and GPU access.
Run `scripts/test-linux-remote.sh home-perf OUTPUT --sizes small` or replace
small with large. Omit --sizes for both. `desktop-ui` and `desktop-screens` run
the GTK cases and screen comparisons on the same seat. The wrapper links the shared lock into
a temporary directory, uses ~/playhouse-seat-runner under home for its separate
cache, and passes a temporary X cookie and render node to the container.
These results measure container GTK on the host compositor. They do not verify
the installed desktop package or host GTK.

The home worker requests a temporary org.freedesktop.ScreenSaver inhibitor
over the user bus using host Python GI. Disconnecting releases it. A manual
lock or user switch still interrupts measurement.
