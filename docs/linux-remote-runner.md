# Home Linux runner

Run from the checkout with SSH key access to playhouse-test@100.127.106.16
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
screens OUTPUT and atoms OUTPUT run snapshot checks. Installed-package fixtures
require ARM64 and cannot run on this x86_64 host. Report this blocker. Never
substitute a local run or modify the personal desktop for VMware tests.

The client streams its worker and a compressed snapshot of tracked and
nonignored files under Playhouse, Vendor, scripts and LICENSE. Keep secrets out
of these paths. Symlinks are rejected. No Git history or remote Git writes.
The dedicated account needs Bash, flock, Python 3, GNU tar, rootless Podman
and ~/playhouse-runner. No permanent script installation is needed.

All jobs share the pilot's state/lock under that directory. They queue for
up to one hour (exit 75 on contention), including clean. Status reports busy
immediately. Four CPUs, 7.5 GiB RAM, swap pressure and one writable SwiftPM
tree favor one job and one Swift build worker. GTK cases run sequentially.
The lock covers source replacement, build, test, result transfer and teardown.
Tests run in a disposable container with a read-only source mount and private
display for GTK. Logs stream to stderr. Artifacts return even on test failure.

The worker reaps the named test container and run directory before tests
and on exit. After a hard kill use clean or the next run. The container has
a 45-minute timeout per invocation, so batch long suites. The latest mirror,
image and Swift cache persist. A Dockerfile or lockfile change or a cache
over 12 GiB replaces the build tree before reuse. Builds require 15 GiB free.
These thresholds are not hard quotas. Podman metadata and base layers may
persist. Status lists storage and containers. Clean preserves warm caches.
If a Swift build was interrupted or failed, the next job removes compiler
output (pilot out directory, native target tree and build database) while
retaining dependency checkouts. The pinned toolchain uses its native SwiftPM
backend without debug symbols, with one job and batches of up to eight files. Podman limits the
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
The desktop commands now use only the dedicated test account.

### Provisioned native X11 session

Have the administrator arrange a dedicated `playhouse-test` graphical login on
an isolated X11 seat or a supported Ubuntu Desktop 26.04 LTS spare machine (GTK 4.22 or later). Provide a compositor, direct
render-node access for that account, and a screen large enough for the fixture
columns. On a spare machine provide the same dedicated runner state directory
(`~/playhouse-runner/state`) and install the pinned Swift toolchain and native
GTK, WebKitGTK, VTE, Poppler, SQLite and audio build dependencies. See
`scripts/linux/Dockerfile` for build dependencies. The host also needs its
session's X11 tools, `gtk4-query-settings`, `glxinfo`, Python 3 with Pillow,
GDK 4 introspection for system Python, a systemd user manager, and the fixture tools from the Dockerfile. Use a trusted
checkout at the recorded master revision in the dedicated account.

### Unattended desktop preflight

Routine container jobs need only the configured runner and SSH key. A busy
`status` does not indicate a login failure. For native jobs check the target
over the same noninteractive SSH connection that the runner uses.

```sh
ssh -o BatchMode=yes playhouse-test@100.127.106.16 '
  id
  loginctl list-sessions
  command -v swift && swift --version
  pkg-config --modversion gtk4
  pkg-config --atleast-version=4.22 gtk4 || echo "Need GTK 4.22+ development files"
  test -r "$HOME/.Xauthority" || echo "Missing readable Xauthority"
  for node in /dev/dri/renderD*; do
    test -r "$node" && test -w "$node" || echo "No usable access to $node"
  done
'
```

A missing local X11 login requires provisioning. An SSH shell cannot unlock a
login that does not exist. Fix missing build dependencies before switching
seats. Device ACLs may become available only after activation, so recheck them.
For a spare host use its actual address and separately authorized seat policy.

On 100.127.106.16 agents may activate and unlock an existing graphical session
for `home` or `playhouse-test` for desktop verification without further approval.
This exposes the desktop to people nearby. Use only the account needed for
the requested work. The snapshot and native helper both require `playhouse-test`.
Do not switch away from another running test. Connect as the verified owner,
then set `sid` to the current ID from logind in that remote shell.

```sh
(
  set -eu
  : "${sid:?select the current graphical session}"
  prop() { loginctl show-session "$sid" -p "$1" --value; }
  case "$(id -un)" in home|playhouse-test) ;; *) exit 1 ;; esac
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

### Native runs

Keep the dedicated screen reserved for testing with only test windows open.
Benchmarks and screen captures require one monitor at 100% GTK scale and at
least 1920×1200. Run 200% and fractional-scale package checks manually.

```sh
scripts/test-linux-remote.sh desktop-perf ~/native-small --sizes small
scripts/test-linux-remote.sh desktop-perf ~/native-large --sizes large
```

The remote entry points stream the source snapshot and return artifacts. They
discover the active X11 seat owned by `playhouse-test` through logind. Provision
standard SSH key access, an Xauthority file at the dedicated account's
`~/.Xauthority`, and put the native Swift toolchain on its noninteractive PATH.
Use `PLAYHOUSE_LINUX_REMOTE_HOST` to select the provisioned spare host.

```sh
scripts/test-linux-remote.sh desktop-ui /tmp/native-case --case test_task_progress_reports_publish_persist_and_clear
scripts/test-linux-remote.sh desktop-screens /tmp/native-screens
scripts/test-linux-remote.sh desktop-perf /tmp/native-small --sizes small
```

A smoke run can use `--sizes small --runs 1 --soak-minutes 0 --only cold_start`.
Preflight records the session, CPU, GTK settings, display modes, compositor and
GL capabilities in `conditions.txt`. It requires hardware GL, a readable and
writable render node, and a live compositor on the account's X11 screen. It
builds against the host libraries and uses a transient user service with a
private D-Bus session and a fresh store per fixture. The build has a 90-minute
timeout and each fixture has its own 90-minute timeout. The shared lock covers
build, measurement, artifact collection and cleanup. Check the raw metrics for
errors and timeouts independently of budget misses.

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
[Linux port readiness](linux-port-readiness.md#package-and-installed-smoke-test). The normal packaging command and installed-case architecture
requirements remain arm64. Collect the equivalent launcher and workflow
evidence there and record the exact package build and commit.

### Container benchmark on the home seat

Reserve the entire desktop for trusted test code. X11 gives the container access
to the live display and input. The container isolates stores and dependencies,
but other applications on this display can affect or receive input. Close them
before testing. On 100.127.106.16 use SSH keys for both accounts. Verify home
owns the active unlocked X11 seat on :0 and has rootless Podman and GPU access.
Run `scripts/test-linux-remote.sh home-perf OUTPUT --sizes small` or replace
small with large. Omit --sizes for both. The wrapper links the shared lock into
a temporary directory, uses ~/playhouse-seat-runner under home for its separate
cache, and passes a temporary X cookie and render node to the container.
These results measure container GTK on the host compositor. They do not verify
the installed desktop package or host GTK.

The home worker requests a temporary org.freedesktop.ScreenSaver inhibitor
over the user bus using host Python GI. Disconnecting releases it. A manual
lock or user switch still interrupts measurement.
