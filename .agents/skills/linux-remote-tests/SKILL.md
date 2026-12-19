---
name: linux-remote-tests
description: Run Playhouse Linux tests on the dedicated remote machine. Choose headless Core and bridge tests, graphical home X11 cases and screenshots, or software and GPU performance fixtures.
---

# Run Playhouse Linux tests

Use `scripts/test-linux-remote.sh` from the task worktree. It streams that worktree's source, queues on the shared remote lock, and returns artifacts to a fresh output directory. On 100.127.106.16, always run GTK UI cases and screen comparisons through the graphical home account. Use scripts/test-linux-remote.sh ui OUTPUT --case ID, screens OUTPUT or home-perf OUTPUT. The desktop-* aliases use the same home X11 seat in rootless Podman. Reserve the display for trusted tests. Both SSH accounts are required for the shared lock. Never choose playhouse-test for graphical work or fall back to Xvfb. Core, bridge, atom snapshots and the explicit CI-like perf baseline remain isolated.

| Need | Command after `scripts/test-linux-remote.sh` |
| --- | --- |
| Runner availability | `status` |
| Headless Core tests | `core` |
| Headless CLI and real bridge persistence | `bridge --case ID` or `bridge --ported` |
| GTK UI on home X11 | `ui OUTPUT --case ID` |
| Home screen comparisons or isolated atom fixtures | `screens OUTPUT` or `atoms OUTPUT` |
| Software-rendered benchmark | `perf OUTPUT --sizes small` or `perf OUTPUT --sizes large` |
| GTK cases on the dedicated graphical seat | `desktop-ui OUTPUT --case ID` |
| Screen parity on the dedicated graphical seat | `desktop-screens OUTPUT` |
| Native hardware-rendered benchmark | `desktop-perf OUTPUT --sizes small` or `desktop-perf OUTPUT --sizes large` |

Repeat `--case ID` for multiple focused cases. Use case IDs from `Playhouse/BridgeTests/BridgeTestContracts.json`. The full graphical GTK suite uses `ui OUTPUT --all` and requires an explicit request. Use `clean` to reap the remote container after an interrupted job. Keep warm caches and shared locks intact.

## Unattended execution

Follow the [unattended preflight](../../../docs/linux-remote-runner.md#unattended-desktop-preflight) for home. Verify the current session owner before activation or unlock. Queue on the wrapper lock and never clean another job. Report missing prerequisites together. Desktop runs measure container GTK with the host GPU and compositor. Installed package checks are separate.

Both benchmark modes default to both sizes, five runs, a ten-minute soak and 30-second idle samples. To prove launch and artifact capture quickly, use `--sizes small --runs 1 --soak-minutes 0 --only cold_start`. Preserve `conditions.txt`, raw JSON, frame and app logs, and the budget report. Keep the Xvfb/Cairo baseline separate from native X11/GL. Check errors and timeouts before using a result for sign-off. See [metrics and macOS reference](../../../docs/linux-performance.md).

Shipping installed-package checks require a provisioned ARM64 target. Use the amd64 test package only for integration on a disposable native amd64 installation. Report the blocked check if its required architecture, seat or acceleration is unavailable.
