# Electron feasibility · Playhouse

## What moves

The repository has 171 Swift files under Core, 52 under UI, 39 under Atoms, 73 under Views and 14 under App. The [Linux experiment](../linux-ui/REPORT.md) budgeted 2.5–3 engineer-months just for a usable board with roughly 30 atoms. Its improved SwiftCrossUI fork preserved declarative state and identity, while Adwaita needed GTK layout, CSS and an observation bridge. Electron can reuse the atom contracts, catalog, styling decisions and lessons about granular updates and lazy lists. Swift view implementations and Observation bindings stop at the process boundary.

Keep Swift Core and the Unix socket daemon. Keep playhouse-cli as a peer client. Use Electron main as another versioned client with narrow preload methods for history pages, commands and resumable event subscriptions. Keep GRDB the sole owner of board, standalone chat, transcript, archive and usage stores. Leave Git worktree isolation, branches, PRs, schedules, monitor polling and process recovery there too. Codex app-server threads, Claude CLI sessions and OpenCode server streams each carry distinct cancellation, resume and event semantics. Moving these into Node would duplicate the riskiest state machines.

## Incremental parity budget

One experienced engineer, full-time person-weeks, Mac and Linux, existing daemon retained. Planning ranges based on surface inventory, not measured delivery rates.

| Area | Weeks |
|---|---:|
| Shell, signed sidecar lifecycle, IPC snapshots, subscriptions and reconnect | 3–5 |
| Atom kit, themes, menus, keyboard navigation and accessibility | 4–6 |
| Board drag/drop, epics, dependencies, archive, repositories and PR flows | 4–7 |
| Streaming chat, composer, mentions, plans, approvals, side chats, images and artifacts | 6–10 |
| Native editor replacement, terminal PTY and Monaco diff integration | 3–6 |
| Workspace settings, agent usage, skills, rules, MCP, schedules and monitors | 4–7 |
| Plugin catalog, validated atom trees, action routing and isolation | 3–5 |
| Tray/menu bar, notifications, login item, clipboard, file dialogs and updater | 2–4 |
| UI automation, packaging, signing, upgrade/rollback and parity hardening | 5–9 |
| **Total** | **34–59** |

Run alongside native in read-only mode first. Compare ordered history and reconnect after daemon restarts. Then enable one workflow at a time through shared managers, with one scheduler and one run owner. Test on backed-up store copies, pin compatible schema versions, defer destructive migrations and keep native fallback until rollback works. Avoid a big-bang replacement. Biggest risks are missed or duplicated stream events, plugin trust boundaries, terminal lifecycle and maintaining desktop parity through upgrades.

## Selected stack for the port

Replace the UI incrementally. Keep the Swift daemon, CLI and stores as the source of truth. These choices supersede the initial React and Forge proposal.

- **Build** — One pnpm package, strict TypeScript, electron-vite and electron-builder. Run tsc and svelte-check. Skip ESLint and Prettier.
- **Data** — Electron main speaks the versioned Unix socket protocol. Expose typed, validated operations through an isolated preload with a sandboxed renderer. Use TanStack Query for daemon snapshots, update from events and reconcile on reconnect, missed events and periodic refresh. Use Svelte 5 runes for local state.
- **Design** — Preserve Playhouse atoms and PHIcon (SF Symbols on macOS, existing SVGs on Linux). Use Bits UI for accessible primitives and scoped CSS. Define semantic CSS custom properties for colors, typography, spacing and motion. Follow the system by default, with light and dark overrides on the document root. Share timing across CSS and Svelte transitions and respect reduced motion.
- **Interaction** — Keep the board mounted and live behind the conversation, inert while covered. Use state-based navigation, Electron app shortcuts and focus-scoped view shortcuts. Wrap native HTML drag and drop in Svelte actions.
- **Conversation** — Use TanStack Virtual with custom bottom anchoring, prepend handling and height correction. Cache markdown-it HTML with raw HTML disabled and use Svelte atoms for interactive blocks. Lazy-load Shiki in a worker with a bounded cache. Show plain code while waiting.
- **Tools** — CodeMirror 6 for composition, lazy Monaco for diffs and xterm.js with node-pty outside the renderer.
- **Verification** — Keep the existing CLI suite and use Playwright for Electron UI parity. Repeat the long transcript benchmark with the production renderer before expanding the port.

## Historical baseline · original DOM prototype

The original spike used Electron, TypeScript, esbuild and plain DOM. Its measurements exclude Svelte, TanStack Virtual and Shiki.

Use markdown-it to generate cached HTML without per-token React components. Raw HTML and images are disabled, links styled but inert, and CSP blocks external loads. Use highlight.js common grammars for known fences without language detection or Shiki grammar startup. The export includes 577 user and 1,045 assistant messages (483 commentary, 557 final answers, five subagent reports). No separate tool role appeared. Exclude attachments and provider metadata. The 1,736,030 payload characters became 1,348,305 JSON bytes after projection and 1,089 conservative redactions.

Choose a small custom virtualizer for this static fixture. Parse and measure in detached-from-view batches of 80, discard measurement nodes and cache cumulative heights. Set the full scrollbar extent once, start at the bottom and mount older rows on demand within 1,100 px overscan. Fixed 800 px typography avoids estimate corrections. Startup still scales with all history. For live content, use TanStack Virtual with a bottom-aligned latest page, stable IDs, prepend anchoring and resize observation before supporting streaming or expanding attachments. Main reads one ignored file over sandboxed IPC here. Production should request bounded pages from Swift to avoid a second SQLite owner.

## Measurements and decision

**Conditional go for an incremental trial.** Validate real trackpad and thumb dragging on target hardware before committing to the rewrite. The warm runs have ample headroom. A first-run stall and the desktop memory cost warrant attention.

Apple M2 Pro, Electron 45.7.0, 1060 × 820 window, three launches during a native build. Times end at the second animation callback after bottom mount. Window timing begins before BrowserWindow construction, renderer timing at navigation. Neither includes process launch or proves display presentation.

| Run | Window / renderer ms | Sweep fps | p95 / worst ms | Endpoint fps | Renderer / summed MiB |
|---|---:|---:|---:|---:|---:|
| 1 | 883 / 611 | 104.4 | 9.3 / 316.9 | 120.0 | 238 / 520 |
| 2 | 550 / 452 | 119.9 | 9.3 / 16.6 | 120.8 | 237 / 510 |
| 3 | 559 / 470 | 120.1 | 9.3 / 9.4 | 120.1 | 227 / 488 |

Each run checked the initial bottom, swept 630,620 px upward over 600 animation frames and alternated endpoints for 120 more. Peak 22 mounted messages in scrolling. Zero missing articles in 6,480 top/middle/bottom hit tests. The 317 ms outlier did not repeat. FPS measures callback cadence. DOM sampling cannot rule out compositor flashes, small jumps or input latency. No physical gestures were measured. Working sets from Electron app metrics at completion include browser, GPU, utility and renderer and can double-count shared pages. Budget about half a GiB for this single window pending longer soak and multi-window testing.

## Svelte board trial

The read-only board stays mounted while a keyed conversation opens. Column assignments are illustrative. Returning destroys the reader and its virtualizer. Both snapshots travel over a narrow preload API. No daemon integration, agent execution or board mutations are in this trial.

Svelte 5 renders keyed articles from TanStack Virtual Core with five extra items on each side. The fixed 800 px column still requires synchronous markdown parsing and layout of every message on each open. This avoids height corrections during scrolling but blocks input during startup. Before connecting live history, mount the latest page first and anchor the visible message while older pages are measured.

Shiki loads on demand during idle time and caches token markup by language and source. Token colors preserve the measured font metrics. The trial supports TypeScript, JavaScript, Python, Swift, Bash and JSON. Unknown fences and blocks over 12,000 characters remain plain. The frame probe does not wait for idle highlighting.

| Run | Window / reader ms | Sweep fps | p95 / worst ms | Endpoint fps | Renderer / summed MiB |
|---|---:|---:|---:|---:|---:|
| 1 | 734 / 388 | 56.6 | 17.4 / 283.5 | 59.9 | 276 / 548 |
| 2 | 473 / 319 | 59.5 | 17.4 / 50.1 | 59.9 | 268 / 519 |
| 3 | 511 / 309 | 59.7 | 17.4 / 50.0 | 60.0 | 269 / 521 |

Three direct benchmark launches on the Mac used 1,622 messages, 630,678 px of travel, 600 sweep frames and 120 jumps each. The reader timer starts at component mount. Peak 17 mounted, zero gaps in 6,480 samples. The endpoint cadence was near 60 Hz versus 120 in the earlier trial, so these runs do not establish equal throughput at 120 Hz. The 284 ms stall did not recur. Memory was slightly higher than the baseline.

Playwright in Tart separately opened both cards (1,622 and 654 messages), checked bottom alignment, bounded rendering, changed visible content at the top and board identity after both return actions. The first VM card took 1,393 ms. No production Swift workflows changed.

**Continue the sketch.** Window-to-frame met the one-second target on this Mac. Profile cold stalls and verify physical trackpad and scrollbar behavior before committing to the full port.
