# Playhouse board and conversation sketch

On the Mac with both conversations, use Node 22.15+, pnpm 10, Python 3 and SQLite with JSON support. From this directory run

```sh
pnpm install --frozen-lockfile && pnpm export
pnpm start
```

Without pnpm, substitute `npx --yes pnpm@10` for each `pnpm`. Open **Standalone chat** for the long thread or **Plan Linux Porting Workflow and Parity Strategy** for a shorter one. Use **← Board** or Escape to return. Columns illustrate placement only. This sketch cannot change tasks.

Export reads the two IDs in export.py via sqlite3 -readonly in sequence order. Only role and text go to ignored fixtures/conversation.json and fixtures/linux.json. The credential filter removes suspicious assignments, common token patterns and long opaque strings. It can miss secrets or remove innocent code. Keep these snapshots local and delete them when finished. Launch reads only these files. Links are inert and images disabled.

Fling upward, drag the scrollbar and try Command-Up/Down. The overlay shows half-second animation cadence, mounted and total counts and milliseconds from opening the reader through two animation callbacks. Use `pnpm bench` for a direct launch into the long thread, 600 sweep frames and 120 endpoint jumps. It prints working sets in MiB and exits. Use `pnpm check` for types. In the Tart guest with built output, dependencies and fixtures, `node navigation.mjs` runs the Playwright navigation check and saves private screenshots under out/.
