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

## Real desktop runs

Reserve the unlocked Cinnamon X11 desktop for the duration. These commands
can move the pointer, type, change the clipboard and capture visible content.
Close private windows and use only trusted code. X11 clients can access the
whole session. SSH keys for both accounts are required.

```sh
scripts/test-linux-remote.sh desktop-ui /tmp/desktop-case --case test_task_progress_reports_publish_persist_and_clear
scripts/test-linux-remote.sh desktop-screens /tmp/desktop-screens
scripts/test-linux-remote.sh desktop-perf /tmp/desktop-perf
```

The client holds the same playhouse-test lock while home runs a separate
rootless Podman cache under ~/playhouse-desktop-runner. It requires seat0,
~/.Xauthority and renderD128. The Ubuntu container uses the host X server
and Mesa GL with a private session bus. desktop.txt records CPU, GTK and GL
details. Desktop screens uses the normal fixture comparison. Performance
runs both optimized fixtures with five repetitions, ten-minute soak and
30-second idle measurement. Budget up to two hours for the container.
No desktop login, package installation or display settings are changed.
Use ordinary ui and screens for the isolated Cairo baseline.
