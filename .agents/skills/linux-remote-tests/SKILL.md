---
name: linux-remote-tests
description: Run Playhouse Linux tests on the dedicated remote machine. Choose headless Core and bridge tests, isolated GTK/Xvfb, native graphical-seat cases and screenshots, or software and GPU performance fixtures.
---

# Run Playhouse Linux tests

Use `scripts/test-linux-remote.sh` from the task worktree. It streams that worktree's source, queues on the shared remote lock, and returns artifacts to a fresh output directory. The default SSH target is the dedicated `playhouse-test` account on the Linux runner. Set `PLAYHOUSE_LINUX_REMOTE_HOST` for an administrator-provisioned spare host using the same account and directory layout.

| Need | Command after `scripts/test-linux-remote.sh` |
| --- | --- |
| Runner availability | `status` |
| Headless Core tests | `core` |
| Headless CLI and real bridge persistence | `bridge --case ID` or `bridge --ported` |
| GTK UI without a physical GUI login | `ui OUTPUT --case ID` |
| Isolated Xvfb visual fixtures | `screens OUTPUT` or `atoms OUTPUT` |
| Software-rendered benchmark | `perf OUTPUT --sizes small` or `perf OUTPUT --sizes large` |
| GTK cases on the dedicated graphical seat | `desktop-ui OUTPUT --case ID` |
| Screen parity on the dedicated graphical seat | `desktop-screens OUTPUT` |
| Native hardware-rendered benchmark | `desktop-perf OUTPUT --sizes small` or `desktop-perf OUTPUT --sizes large` |

Repeat `--case ID` for multiple focused cases. Use case IDs from `Playhouse/BridgeTests/BridgeTestContracts.json`. The full isolated GTK suite uses `ui OUTPUT --all` and requires an explicit request. Use `clean` to reap the remote container after an interrupted job. Keep warm caches and shared locks intact.

## Unattended execution

1. For routine tests, run the requested container command directly. No physical display, native Swift or desktop unlock is needed, including for GTK under Xvfb. If `status` is busy, queue through the wrapper. Never clean another job. Use a unique output path per run.
2. For explicitly requested desktop work, follow the [noninteractive preflight](../../../docs/linux-remote-runner.md#unattended-desktop-preflight) first. Check the account, native dependencies and graphical login before touching a lock screen. Never reuse a session ID from an earlier run. On the designated host, recover an eligible locked session without asking again under AGENTS.md. Verify the active seat and lock state afterward.
3. Use `home-perf OUTPUT` for an explicitly reserved home X11 seat with Podman on the designated host. This requires both SSH accounts and uses real pointer input. Only `playhouse-test` runs the uncontainerized desktop snapshot. Keep the shared wrapper for all runs. If prerequisites are missing, report them together and continue independent requested container work. Never substitute its results for desktop evidence.
4. After provisioning, prove the path with the short desktop benchmark below before collecting full measurements. See [native requirements and package checks](../../../docs/linux-remote-runner.md#provisioned-native-x11-session).

Both benchmark modes default to both sizes, five runs, a ten-minute soak and 30-second idle samples. To prove launch and artifact capture quickly, use `--sizes small --runs 1 --soak-minutes 0 --only cold_start`. Preserve `conditions.txt`, raw JSON, frame and app logs, and the budget report. Keep the Xvfb/Cairo baseline separate from native X11/GL. Check errors and timeouts before using a result for sign-off. See [metrics and macOS reference](../../../docs/linux-performance.md).

Shipping installed-package checks require a provisioned ARM64 target. Use the amd64 test package only for integration on a disposable native amd64 installation. Report the blocked check if its required architecture, seat or acceleration is unavailable.
