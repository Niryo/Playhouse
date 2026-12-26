#!/usr/bin/env bash
# Installs the provider, gh, git and installer fixtures the visible UI suites use into a
# prepared fixture root (prepare-e2e-fixture.py), under the names the cases launch them by.
# The macOS suite (test-ui.sh) and the Linux suite (linux/test-visible.sh) share it.
#
# Usage: scripts/install-ui-provider-fixtures.sh <fixture-root>
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture_root="$1"
if [[ "$(cat "${fixture_root}/.playhouse-bridge-fixture" 2>/dev/null || true)" != "Playhouse bridge tests own this deterministic fixture (v1)." ]]; then
  printf 'Refusing to install UI fixtures without the owned fixture root marker.\n' >&2
  exit 1
fi
for fixture_module in "${repository_root}"/scripts/fixtures/*_fixture_*.py; do
  cp "${fixture_module}" "${fixture_root}/"
done
codex_fixtures=(
  ui empty nonblocking slow plan-slow question-isolation-plan-slow interrupted abort success unique-turns-success goal-success single-server-goal-success single-server-stall-listen-success single-server-stall-listen-always-success
  title-success title-failure title-success-wait navigation-title-success-wait title-archive-ui hold
  hold-interrupt hold-reject-interrupt reattach
  progress-hold-release progress-hold-release-failed progress-hold-release-interrupted unique-turns-progress-hold-release unique-turns-goal-continuation
  outcome-recovery-hold-release outcome-blocked-hold-release outcome-unanswered-hold-release outcome-stop-hold-release outcome-queue-hold-release
  unique-turns-background-pass unique-turns-background-retry unique-turns-background-fail unique-turns-background-vanish unique-turns-background-stop unique-turns-background-server unique-turns-background-timeout unique-turns-background-retry-daemon unique-turns-background-queue
  progress-question progress-user-question success-wait store-write-success-wait concurrent-serial-success-wait restart-question restart-question-no-secret unassociated-restart-question
  status-transition-ui nonblocking-slow nonblocking-restart-question async-question async-question-queued async-question-pair subagent context-compaction tool-activity long-history-success long-history-lazy-success long-history-with-prompt-success markdown steer-queue-serial-success-wait draft-serial-success-wait
)
for fixture in "${codex_fixtures[@]}"; do
  fixture_path="${fixture_root}/codex-fixture-${fixture}"
  cp "${repository_root}/scripts/fixtures/codex-app-server-fixture.py" "${fixture_path}"
  chmod 755 "${fixture_path}"
done
mkdir -p "${fixture_root}/gh-fixture"
cp "${repository_root}/scripts/fixtures/gh-fixture.sh" "${fixture_root}/gh-fixture/gh"
chmod 755 "${fixture_root}/gh-fixture/gh"
cp "${repository_root}/scripts/fixtures/provider-installer-fixture.sh" "${fixture_root}/provider-installer-fixture"
chmod 755 "${fixture_root}/provider-installer-fixture"
mkdir -p "${fixture_root}/git-hold"
cp "${repository_root}/scripts/fixtures/git-hold.sh" "${fixture_root}/git-hold/git"
chmod 755 "${fixture_root}/git-hold/git"
rm -f "${fixture_root}/git-hold/hold" "${fixture_root}/git-hold/hold.waiting"
cp "${repository_root}/scripts/fixtures/claude-code-fixture.py" "${fixture_root}/claude-fixture-ui"
chmod 755 "${fixture_root}/claude-fixture-ui"
cp "${repository_root}/scripts/fixtures/opencode-serve-fixture.py" "${fixture_root}/opencode-fixture-ui"
chmod 755 "${fixture_root}/opencode-fixture-ui"
cp "${repository_root}/scripts/fixtures/claude-code-fixture.py" "${fixture_root}/claude-fixture-hold-reject-interrupt"
chmod 755 "${fixture_root}/claude-fixture-hold-reject-interrupt"
cp "${repository_root}/scripts/fixtures/claude-code-fixture.py" "${fixture_root}/claude-fixture-ui-aliases-only"
chmod 755 "${fixture_root}/claude-fixture-ui-aliases-only"
cp "${repository_root}/scripts/fixtures/claude-code-fixture.py" "${fixture_root}/claude-fixture-reattach"
chmod 755 "${fixture_root}/claude-fixture-reattach"
for fixture in subagent context-compaction tool-activity long-history-success long-history-lazy-success long-history-with-prompt-success markdown async-question async-question-queued async-question-pair goal-success; do
  fixture_path="${fixture_root}/codex-fixture-${fixture}"
  xattr -d com.apple.quarantine "${fixture_path}" 2>/dev/null || true
  xattr -d com.apple.provenance "${fixture_path}" 2>/dev/null || true
done

cp "${repository_root}/scripts/fixtures/monitor-provider-fixture.py" "${fixture_root}/monitor-provider-fixture.py"
cp "${repository_root}/scripts/fixtures/artifact-preview.pdf" "${repository_root}/scripts/fixtures/artifact-preview.mp4" "${fixture_root}/"
