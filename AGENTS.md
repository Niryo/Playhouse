# Playhouse development rules

Read Swift with the `swift-nav` skill in `.agents/skills/swift-nav` (mirrored in `.claude/skills`). Start with `outline`, then use `show` for symbols and `refs` for references. Read narrow ranges only if navigation fails or context is essential.

## App operations through the bridge

- Use `scripts/playhouse.sh` for semantic actions and state reads. It builds the bundled CLI as needed and starts the headless daemon on demand. “CLI/XPC” now uses versioned JSON over a Unix socket.
- GUI and CLI must share managers in `Playhouse/Core/Bridge/BridgeCore.swift`. Give every semantic capability a CLI operation and real bridge assertion. Keep focus, sheets and selection local.
- Declare commands once in `CLICommandCatalog.swift` with usage, description and audiences. The parser rejects undeclared commands. In `CodexTaskInstructions.swift`, point to `help --for <audience>` instead of copying usage.
- Inject agent guidance only at runtime. Never install skills, instructions, hooks or config into user homes or repositories.

## Module layout and plugins

- Dependencies flow from App → Views → Atoms → UI → Core (also used by CLI and daemon). See `Playhouse/Package.swift` and `docs/linux-port-readiness.md`.
- Core uses Foundation, GRDB ModelStore and Observation (`@Observable`). Avoid SwiftData, Combine and ObservableObject. Guard platform frameworks with `#if canImport(...)`. Use POSIX for C calls and `Platform.services` for clipboard, files, URLs, cursors, windows, alerts and login items. Keep plugin core independent of UI and app types. Access JavaScriptCore only via ScriptEngine, including daemon rendering.
- Atoms and composites use PlayhouseUI PH names, PHIcon and NativeViews.factory. Never import SwiftUI or AppKit there. Compose Views and ordinary app UI exclusively from atoms and Swift helpers. Style through atom props only. Native exceptions are allowlisted. After Core or UI edits run `scripts/check-module-boundaries.py` and `scripts/check-atom-composites.py`.
- Expose only atoms to JavaScript. Prefer composing existing primitives, then adding a missing prop. Add an atom only for a native need that composition cannot express. Give it one job, props, view, registry entry and Plugin Catalog page. Common or awkward compositions may have shorthand atoms built from the same plugin-accessible atoms with all capabilities exposed. Document the parts alongside their catalog pages and in `Playhouse/Core/Plugins/README.md`.
- For SwiftCrossUI fixes use a scratch clone of https://github.com/Niryo/swift-cross-ui outside this repo under `scripts/linux/dev/fork-lock.sh`. Keep the pinned fork history fast-forward only on origin/playhouse-port and update both pins in `Playhouse/Package.swift` and `scripts/linux/Package.resolved`.

## Responsiveness

Keep app and daemon main actors free within milliseconds. Offload growing file reads/parsing, directory scans, subprocesses, network and board-wide loops via PlayhouseBackgroundOperation.run or detached tasks, cache with correct invalidation or narrow queries before reading. Show conversation history first. Defer competing work until first frame and load composer lists on demand. Never scan the board on main during periodic work. Mark one-time migrations and recovery or run in background. Task and architecture reviewers check this.

## AI provider parity

Trace Claude and Codex from UI and CLI through state, persistence and dispatch for every provider change. Document both paths and differences. Implement both wherever supported. A single-provider feature requires explicit current-conversation approval before implementation or acceptance. Present capability evidence, scope, visible behavior and tests even if only one provider was named.

Share Playhouse-owned behavior. One paired case suffices only when evidence proves selection cannot affect the result. Existing integration coverage can prove reachability. For protocol-dependent behavior assert each applicable path independently, separating cases where protocol, result, failure or resume differs. Each reviewer checks parity in their area and justifies exceptions.

## Linux tests are paused

Until the user explicitly resumes Linux testing, skip all local, Docker and remote Linux suites and Linux testing skills. Only that request authorizes PLAYHOUSE_ALLOW_LINUX_TESTS=1. No new Linux coverage or reviewer findings for missing Linux runs/cases. Preserve registered expectations. Keep static checks and CI intact. This overrides Linux run instructions elsewhere.

## Verification scope

Classify changes first. For documentation, instructions, skills, configuration, contracts/data or assets alone, skip builds, tests, parity and reviewer agents. Report verification as not applicable. Honor explicit verification requests. Any application, test or executable script change requires all applicable gates below and `.agents/skills/code-review/SKILL.md`.

### Coverage

- Pair every behavior change and fix with focused headless CLI/XPC and visible UI assertions. Extend related cases, separate independent workflows and failures. Cover success, empty states, validation, failures and highest-risk persistence/resume. For coding integrations inspect real files, events, output, changed-file activity and diffs on initial and resumed turns.
- Match IDs and expectation annotations exactly across both suites and `Playhouse/BridgeTests/BridgeTestContracts.json`. Run `scripts/check-test-parity.py`. Reject omissions, extras, duplicates and mismatches. Verify equivalent behavior beyond annotations. After shared case, Linux registration, screen fixture or Electron port changes run `scripts/check-electron-parity.py --write` and include the matrix. Merge a passing focused run of each changed case into `electron/parity/suite-runs.json` with `scripts/run-every-suite.py --suite <suite> --case <case-id>`. CI's `--require-complete --ledger` fails on unported, skipped, failed or unmapped coverage. Explain any weakening precisely in acceptedWeakening per `electron/parity/README.md`.
- Use bundled CLI, real daemon, managers, GRDB, filesystem and settings. Isolate per-case data and deterministic committed Git fixtures under /tmp. Verify ownership before replacement or deletion. Provider fixtures may simulate responses and events. Any other test double requires explaining why real dependencies cannot work and obtaining explicit permission first.
- Default tests require no sign-in and skip no local behavior. Use installed clients for `scripts/test-live-integration.sh` (Claude default, codex, opencode or all for Claude/Codex handoff). `scripts/test-opencode-scripted.sh` uses installed OpenCode with a local model server.

### Task verification gate

1. Scope review with `git status --short` and `git diff`. Include task-related unstaged changes and untracked files only, excluding staged hunks even in mixed files. Keep a ledger of fingerprints, phases, review dependencies and decisions, findings, case IDs and counts, results, durations, screenshot states and published artifacts or skip reasons.
2. After implementation, launch read-only reviewers in parallel with identical fingerprint, context and exact paired UI IDs. Request `task_verifier` in static phase for requirements, CLI, parity and mocks, `ui_verifier` for regression-sensitive visible actions, assertions and screenshot attachments, and `architecture_reviewer` for design and ownership. Keep definitions synchronized in `.codex/agents/*.toml` and `.claude/agents/*.md`. Reviewers never build, run tests or interact with the app.
3. Require task and UI APPROVED and architecture APPROVED or documented CONCERN before runtime. Fix findings, including both suites, contract and missed static checks for coverage gaps. Repeat affected reviews in parallel before testing repairs. Record why retained approvals still apply. Cheap static checks may run during implementation.
4. Main agent alone verifies approvals and fingerprint and runs `scripts/test-e2e.sh` once in full. Even focused discovery must match the entire contract. Require every selected case exactly once with no skips or incomplete results. After failures repair and re-review, retry only failed and affected cases with `--case <case-id>`, then confirm once in full. Retry full directly if setup failed before any case. Stop on full success.
5. Run focused UI cases below. Compare implementation, tests, contracts and runners before and after runtime. Log and discard stale evidence, refresh affected approvals and restart required verification for relevant changes. Documentation alone preserves evidence.
6. Fix every observed failure regardless of origin or intermittency. Skip clean-checkout comparisons. Continue through green gates. Report reviewed scope, workflows, inner case names/counts and wrapper counts, UI IDs and relevance, and screenshot applicability. Never mark completed with missing evidence or failed gates. Use waiting-response for required user decisions and blocked only after exhausting alternatives. Specify the blocker and what would resolve it.

**UI repair exception.** For existing UI failures, run and repair affected Tart cases first. Confirm the full UI suite only if explicitly requested for whole-suite repair or confirmation. Start static reviews only after UI is green. Repeat affected UI and any required full UI run after review-driven changes before repeating affected reviews. Other gates still apply.

### UI cases and screenshots

- Run UI exclusively in Tart via `scripts/test-ui-tart.sh --case <case-id>`. Include added or edited UI cases, partners of edited CLI cases and cases plausibly affected by changed code or helpers. Search identifiers, labels, commands and fixtures in `Playhouse/PlayhouseUITests/PlayhouseUITests.swift`. Minimize runs. Review scripts/run.sh restart coverage statically and execute it only during full UI verification. Electron Playwright uses `--electron --case <case-id>` plus `--atoms` for snapshots. Only live provider UI cases may run on the host, and only when the user asks: `scripts/test-electron-live.sh`, or `scripts/test-ui.sh --case` with PLAYHOUSE_LIVE_UI_ON_HOST=1, both with PLAYHOUSE_RUN_LIVE_INTEGRATION=1.
- Reserve full UI for explicit requests or `$full-ui-verification`, which repairs, confirms and pushes scoped fixes. Host `scripts/test-ui.sh` forwards to Tart. No case filter means full suite. Reserve `scripts/test-full-e2e.sh` for deliberate parity, full CLI and full UI runs.
- Showcase visible changes through paired tests. Use `attachScreenshot(named:)` for each meaningful state and `element.screenshot()` for small details. Export with `xcrun xcresulttool export attachments` from the returned xcresult. Inspect legibility at publication size, recapture if needed and publish selected images via `conversation present-image <task-id> --image <path>`. Never publish desktop captures. Explain concretely when no visual showcase applies.

### Runner coordination

- Background long suites and await completion. Avoid competing suites. Once Linux resumes, start required Linux and macOS runs concurrently, repair independently and rerun affected cases after active runs finish.
- Never wrap headless runs in .e2e.lock. Builds lock per worktree and identical builds serialize on .bridge-run.lock. UI runners own .e2e.lock and the host-wide VM lock. Advisory locks release on exit. Never delete locks or interrupt holders over stale contents. Exit 124 means busy. Raise PLAYHOUSE_UI_LOCK_TIMEOUT_SECONDS for queues (default 120 per lock). Direct launches, screenshots, live integration and playhouse.sh need no UI lock.
- Share only playhouse-ui. Never clone or override the VM. Preserve fixed guest SourceSnapshot, deletion marker and artifact visibility check before reuse. Restart incompatible mounts under lock. If --reset-vm-state cannot repair the VM, stop it, delete playhouse-ui and recreate via scripts/setup-ui-tart-vm.sh.
- Prefer managed Docker scripts. Name caches via PLAYHOUSE_LINUX_CACHE or PLAYHOUSE_LINUX_DEV_VOLUME. Remove all manually created Playhouse containers, images and volumes before finishing. Leave other projects untouched.
