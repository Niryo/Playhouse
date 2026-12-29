# case-contract: test_update_restart_now_keeps_codex_turn_running | Restarting to update while a Codex turn is running doesn't wait for it: with the update waiting for the agent, installing now starts the installer, a second install while it runs is refused as busy, and the installer stops the app's own bridge daemon and installs over it; with the window running, the app quits by itself when the installer asks rather than being stopped. The send that was waiting on the stopped daemon fails as unavailable, the shared Codex app-server keeps running, the next daemon is the new version and reconnects to the same server; when that daemon is stopped in turn, it refuses new requests as exiting instead of dropping them and logs each one, gives up its socket before it exits so callers already queued on it are refused rather than dropped, and the daemon that follows starts only once it has exited, the CLI and the window's update check send them again to the daemon that follows (the headless suite runs no window, so only the CLI's are sent), and that daemon takes the same server back; and when the turn finishes its answer is kept once and the task settles through its outcome.
#
# The Electron package's counterpart of installed-cases/: the installer is the package administrator
# authorization, which asks the window to quit (SIGTERM, recording a failure for a window that
# doesn't) and stops the window's own daemon; the update bar's Restart Now is the waiting Restart to
# update button, and its Check for Updates button is the window's update check.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"
source "$(dirname "${BASH_SOURCE[0]}")/restart-now.sh"
assert_restart_now_keeps_turn_running codex
printf 'Electron Linux installed 1/1: test_update_restart_now_keeps_codex_turn_running passed.\n'
