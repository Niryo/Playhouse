---
name: linux-remote-tests
description: PAUSED (Linux testing is paused until the user resumes it; do not use otherwise). Run Playhouse Linux tests on the dedicated remote machine. Choose headless Core and bridge tests, GTK cases and screen comparisons on a private virtual screen, real-desktop checks on the home X11 seat, or software and GPU performance fixtures.
---

# Run Playhouse Linux tests

> **Paused.** Linux testing is paused while the app is migrated to Electron on macOS (see "Linux tests are paused" in `AGENTS.md`). Do not run anything in this skill unless the user explicitly asks to run Linux tests again in the current conversation; then set `PLAYHOUSE_ALLOW_LINUX_TESTS=1` for `scripts/test-linux-remote.sh`, which refuses to run without it.

Use `scripts/test-linux-remote.sh` from the task worktree. It streams that worktree's source, queues on the shared remote lock, and returns artifacts to a fresh output directory. GTK UI cases (`ui`) and screen comparisons (`screens`) run by default as `playhouse-test` in the isolated container on a private virtual screen (Xvfb 1920×1200, 24-bit, 96 DPI, scale 1, Openbox, no compositor, Cairo). They need no monitor, desktop login or `home` account. The real home X11 seat on 100.127.106.16 is only for explicit real-desktop and performance checks: `desktop-ui`, `desktop-screens`, `desktop-perf` and `home-perf`. These drive the live display in rootless Podman, need both SSH accounts for the shared lock, and fail fast when no monitor is connected. Reserve that display for trusted tests. Core, bridge, atom snapshots and the CI-like perf baseline also run isolated.

| Need | Command after `scripts/test-linux-remote.sh` |
| --- | --- |
| Runner availability | `status` |
| Headless Core tests | `core` |
| Headless CLI and real bridge persistence | `bridge --case ID` or `bridge --ported` |
| GTK UI on the virtual screen | `ui OUTPUT --case ID` |
| Screen comparisons on the virtual screen or isolated atom fixtures | `screens OUTPUT` or `atoms OUTPUT` |
| Software-rendered benchmark | `perf OUTPUT --sizes small` or `perf OUTPUT --sizes large` |
| GTK cases on the real home seat (explicit real-desktop check) | `desktop-ui OUTPUT --case ID` |
| Screen parity on the real home seat (explicit real-desktop check) | `desktop-screens OUTPUT` |
| Native hardware-rendered benchmark | `desktop-perf OUTPUT --sizes small` or `desktop-perf OUTPUT --sizes large` |

When the same step also needs macOS runs (Tart or `scripts/test-e2e.sh`), start the Linux run and the macOS run at the same time, each in the background, as `AGENTS.md` requires. They run on different machines, so never run one platform after the other.

Repeat `--case ID` for multiple focused cases. Use case IDs from `Playhouse/BridgeTests/BridgeTestContracts.json`. The full GTK suite uses `ui OUTPUT --all` and requires an explicit request. Use `clean` to reap the remote container after an interrupted job. Keep warm caches and shared locks intact.

## Unattended execution

`ui`, `screens` and the other isolated modes need no preflight: run them directly and queue on the wrapper lock. For the real-seat modes, follow the [unattended preflight](../../../docs/linux-remote-runner.md#unattended-desktop-preflight) for home. If the worker reports that no monitor is connected, report the real-desktop check as blocked; never substitute a virtual-screen run for real-desktop evidence. Verify the current session owner before activation or unlock. Queue on the wrapper lock and never clean another job. Report missing prerequisites together. Desktop runs measure container GTK with the host GPU and compositor. Installed package checks are separate.

Both benchmark modes default to both sizes, five runs, a ten-minute soak and 30-second idle samples. To prove launch and artifact capture quickly, use `--sizes small --runs 1 --soak-minutes 0 --only cold_start`. Preserve `conditions.txt`, raw JSON, frame and app logs, and the budget report. Keep the Xvfb/Cairo baseline separate from native X11/GL. Check errors and timeouts before using a result for sign-off. See [metrics and macOS reference](../../../docs/linux-performance.md).

Shipping installed-package checks require a provisioned ARM64 target. Use the amd64 test package only for integration on a disposable native amd64 installation. Report the blocked check if its required architecture, seat or acceleration is unavailable.
