# Playhouse development rules

Read Swift with the `swift-nav` skill in `.agents/skills/swift-nav` (mirrored in `.claude/skills`). Start with `outline`, then use `show` for symbols and `refs` for references. Read narrow ranges only if navigation fails or context is essential.

## App operations through the bridge

- Use `scripts/playhouse.sh` for semantic actions and state reads. The bundled JavaScript CLI connects to the matching Electron profile and launches the app on demand. “CLI/XPC” now uses versioned JSON over a Unix socket.
- GUI and CLI must share managers in the Electron-owned JavaScript core under `app/src/main`. The core starts and stops with the app. Give every semantic capability a CLI operation and real bridge assertion. Keep focus, sheets and selection local.
- Declare commands once in the shared JavaScript command catalog with usage, description and audiences. The parser rejects undeclared commands. In runtime agent instructions, point to `help --for <audience>` instead of copying usage.
- Inject agent guidance only at runtime. Never install skills, instructions, hooks or config into user homes or repositories.

## Layout

The app package lives in app/. Keep window and process management in src/main, narrow typed IPC in src/preload, and Svelte views and atoms in src/renderer. Keep domain logic and durable storage in the shared core. Preserve existing databases and isolate platform operations and plugin execution behind explicit interfaces.

## Responsiveness

Keep the Electron main thread and renderer free within milliseconds. Offload growing file reads/parsing, directory scans, subprocesses, network and board-wide loops via asynchronous APIs or app-owned workers, cache with correct invalidation or narrow queries before reading. Show conversation history first. Defer competing work until first frame and load composer lists on demand. Never scan the board on main during periodic work. Mark one-time migrations and recovery or run in background. Task and architecture reviewers check this.

## AI provider parity

Trace Claude and Codex from UI and CLI through state, persistence and dispatch for every provider change. Document both paths and differences. Implement both wherever supported. A single-provider feature requires explicit current-conversation approval before implementation or acceptance. Present capability evidence, scope, visible behavior and tests even if only one provider was named.

Share Playhouse-owned behavior. One paired case suffices only when evidence proves selection cannot affect the result. Existing integration coverage can prove reachability. For protocol-dependent behavior assert each applicable path independently, separating cases where protocol, result, failure or resume differs. Each reviewer checks parity in their area and justifies exceptions.

## Verification

Linux testing remains paused until explicitly resumed. Preserve package coverage and static checks.
For documentation, instructions, configuration, data or assets alone skip builds, tests and reviewers unless requested. For source and runner changes follow the code-review skill.
Pair behavior changes in scripts/bridge_test_cases and app/tests with exactly matching case-contract annotations and Playhouse/BridgeTests/BridgeTestContracts.json. Use real isolated CLI, Electron core, stores and Git fixtures. Provider fixtures may simulate protocol responses. Other test doubles require explicit approval.
Use scripts/test-ui-tart.sh --case <id> for focused visible tests. Reserve the full UI suite for explicit requests. Share playhouse-ui under the runner locks. Never remove locks or interrupt holders. Publish legible app screenshots for visible changes, never desktop captures. Run live integrations only on explicit request.
