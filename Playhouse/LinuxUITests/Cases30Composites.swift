import Foundation

// Linux ports of the composite and presentation atom cases in PlayhouseUITests/PlayhouseUITests+Cases30.swift.
extension LinuxUIFixture {
    // case-contract: test_plugin_task_item_renders_from_atoms_like_native | The Plugin Catalog's Task Item page shows the task item composed in JavaScript from atoms beside the native SwiftUI task item built from the same atoms and sample data: both show the same title, progress report, status message and token counter with the same sizes, and the JavaScript tree uses only atoms with the native card's identifiers and context menu; neither shows a pull-request mode pill, pull-request link, create button or conflicts button, which are task card plugins and not part of the task item. Blocking the JavaScript item changes only its status message and the toggle's label (one commit: text, update, text on three nodes) while the native item keeps its own state, clicking the JavaScript card runs its onPress handler (Opened 1 times, one text op) without re-rendering the title or the card, and right-clicking the JavaScript card offers the native card's menu, whose Move to Done runs onMenu with its id (Last: menu done). The time row is one flat row: the clock, the created time and the token counter are siblings in one stack, so the time shows in full (Nov 8, 2026), as wide in the JavaScript item as in the native one and left of the counter. The sample task is not working and has run 2h 5m, so its time row reads its date followed by that total running time (Nov 8, 2026 · 2h 5m total) in both items, whatever its status.
    func test_plugin_task_item_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try c30OpenCatalogExample("plugin-catalog-task-item")
        let jsSide = "plugin-catalog-js-task-item", nativeSide = "plugin-catalog-native-task-item"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript task item renders without errors.")

        let id = "C0FFEE00-0000-4000-8000-000000000001"
        func jsID(_ prefix: String, _ suffix: String = "") -> String { "\(prefix)\(id)\(suffix)" }
        func nativeID(_ prefix: String, _ suffix: String = "") -> String { "\(prefix)native-\(id)\(suffix)" }
        func js(_ prefix: String, _ suffix: String = "") throws -> AccessibleElement { try waitFor(jsID(prefix, suffix)) }
        func native(_ prefix: String, _ suffix: String = "") throws -> AccessibleElement { try waitFor(nativeID(prefix, suffix)) }
        for prefix in ["task-card-", "task-title-", "task-progress-report-", "task-progress-label-",
                       "task-status-message-", "task-token-usage-counter-"] {
            let a = try js(prefix), b = try native(prefix)
            try assert(abs(a.width - b.width) <= 1, "\(prefix) has the same width in both: \(a.bounds) vs \(b.bounds)")
            try assert(abs(a.height - b.height) <= 1, "\(prefix) has the same height in both: \(a.bounds) vs \(b.bounds)")
        }
        try assert(pluginText(try js("task-title-")) == "Add a React renderer for plugins", "The JavaScript item shows its title.")
        try assert(pluginText(try js("task-title-")) == pluginText(try native("task-title-")), "Both show the same title.")
        try assert(pluginText(try js("task-progress-label-")) == "Building", "The progress label reads Building.")
        for prefix in ["task-pr-mode-", "task-create-pr-"] {
            try assert(try query(jsID(prefix)) == nil && query(nativeID(prefix)) == nil,
                       "The pull request controls (\(prefix)…) are task card plugins, not part of the task item.")
        }
        try assert(try query(jsID("task-pr-link-", "-193")) == nil && query(nativeID("task-pr-link-", "-193")) == nil,
                   "The pull request link is the pull-requests plugin's, not part of the task item.")
        try assert(pluginText(try js("task-status-message-")) == "Waiting on CI checks", "The JavaScript status message.")
        try assert(pluginText(try native("task-status-message-")) == "Waiting on CI checks", "The native status message.")
        // Squeezed by the atoms' empty frames, the time wrapped or showed "…"; it must show in full.
        let createdWidth = Int(try renderedTextWidth("Nov 8, 2026 · 2h 5m total", size: 10).rounded(.up))
        for (time, counter) in [(try js("task-created-time-"), try js("task-token-usage-counter-")),
                                (try native("task-created-time-"), try native("task-token-usage-counter-"))] {
            try assert(pluginText(time) == "Nov 8, 2026 · 2h 5m total", "The item shows its created time: \(pluginText(time))")
            try assert(time.width >= createdWidth - 1, "The created time shows in full, not truncated: \(time.width) vs \(createdWidth)")
            try assert(time.right <= counter.midX, "The time sits left of the token counter.")
        }
        try assert(abs(try js("task-created-time-").width - native("task-created-time-").width) <= 1,
                   "The time is as wide in the JavaScript item as in the native one.")
        try attach("Task item- JavaScript beside native")

        func commit() -> String { pluginText(try? c30Inside(jsSide, "plugin-last-commit")) }
        func status(_ element: String) -> String { pluginText(try? query(element)) }
        try click(waitFor("js-toggle-blocked"))
        try waitUntil(timeout: .seconds(5), "Block ran the JavaScript handler.") {
            status(jsID("task-status-message-")) == "Blocked: 2 checks failing"
        }
        try assert(status(nativeID("task-status-message-")) == "Waiting on CI checks", "The native item keeps its own state.")
        try waitUntil(timeout: .seconds(5), "Blocking changed only the status message and the toggle's label: \(commit())") {
            commit().hasPrefix("Commit 2: text, update, text → nodes ")
        }
        try assert(pluginText(try waitFor("js-toggle-blocked")) == "Unblock", "The toggle now reads Unblock.")
        try attach("Task item- JavaScript item blocked")

        try click(waitFor("native-toggle-blocked"))
        try waitUntil(timeout: .seconds(5), "The native toggle blocks the native item.") {
            status(nativeID("task-status-message-")) == "Blocked: 2 checks failing"
        }
        try assert(abs(try js("task-status-message-").height - native("task-status-message-").height) <= 1,
                   "Both blocked messages lay out the same.")

        try click(try js("task-card-"), atX: 0.5, y: 0.1)
        try waitUntil(timeout: .seconds(5), "Clicking the card ran its onPress handler.") {
            status("js-opened-count") == "Opened 1 times"
        }
        try waitUntil(timeout: .seconds(5), "One text op: \(commit())") { commit().hasPrefix("Commit 3: text → node ") }
        try attach("Task item- both blocked")

        try click(try js("task-card-"), atX: 0.5, y: 0.1, button: 3)
        let moveToDone = try waitFor("move-task-to-done-menu-item", timeout: .seconds(5))
        try assert(try query("rename-task-menu-item") != nil && query("delete-task-menu-item") != nil,
                   "It has the native card's menu items.")
        try click(moveToDone)
        try waitUntil(timeout: .seconds(5), "The menu item ran onMenu with its id.") { status("js-last-action") == "Last: menu done" }
        try waitUntil(timeout: .seconds(5), "One text op: \(commit())") { commit().hasPrefix("Commit 4: text → node ") }
    }

    // case-contract: test_plugin_agents_info_renders_from_atoms_like_native | The Plugin Catalog's Agents Info page shows the Agents info section composed in JavaScript from atoms beside the native SwiftUI section the board uses, built from the same atoms and sample data: both show the Agents info title button (Expanded), a Claude block above a Codex block with the same account and plan rows, window rows (label, percent, usage bar and reset time), Codex's credits, its Near limit status and the updated hints, each at the same size in both, and the JavaScript tree uses only atoms (Disclosure, Panel, Meter, Stack, Text, Icon, Button, Spacer) with the board section's identifiers. Collapsing is the Disclosure atom's own: clicking the JavaScript title runs onToggle, whose state change is one commit that updates only the Disclosure's props and the readout (Last: collapse) while the blocks stay in the tree, the JavaScript blocks go away and its title reads Collapsed while the native section stays open, the native title collapses its own section to the same size, and expanding brings the blocks back (Last: expand). Signing Claude out in the JavaScript example replaces its window rows with a Log in button the same size as the native one, whose onPress runs in JavaScript (Last: login claude) and brings the rows back, and Codex's switch-account button runs its JavaScript handler with its provider (Last: switch codex) without re-rendering any block.
    func test_plugin_agents_info_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try c30OpenCatalogExample("plugin-catalog-agents-info")
        let jsSide = "plugin-catalog-js-agents-info", nativeSide = "plugin-catalog-native-agents-info"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript section renders without errors.")

        // The board window behind the catalog shows the real Agents info section with the same
        // identifiers as the JavaScript copy, so every lookup is scoped to its catalog column.
        func js(_ identifier: String) throws -> AccessibleElement? { try c30Inside(jsSide, identifier) }
        func native(_ identifier: String) throws -> AccessibleElement? { try c30Inside(nativeSide, identifier) }
        func waitJS(_ identifier: String) throws -> AccessibleElement { try c30WaitInside(jsSide, identifier) }
        func waitNative(_ identifier: String) throws -> AccessibleElement { try c30WaitInside(nativeSide, identifier) }
        func assertSameSize(_ suffix: String) throws {
            let a = try waitJS("agents-info\(suffix)"), b = try waitNative("native-agents-info\(suffix)")
            try assert(abs(a.width - b.width) <= 1, "agents-info\(suffix) has the same width in both: \(a.bounds) vs \(b.bounds)")
            try assert(abs(a.height - b.height) <= 1, "agents-info\(suffix) has the same height in both: \(a.bounds) vs \(b.bounds)")
        }
        for suffix in ["", "-toggle", "-claude", "-codex", "-claude-account", "-codex-account", "-switch-claude", "-switch-codex",
                       "-claude-window-five_hour", "-claude-window-seven_day", "-codex-window-overage",
                       "-codex-credits", "-codex-status", "-claude-updated", "-codex-updated"] {
            try assertSameSize(suffix)
        }
        try assert(try waitJS("agents-info-toggle").value == "Expanded", "The section is open by default.")
        try assert(try waitNative("native-agents-info-toggle").value == "Expanded", "The native section is open by default.")
        try assert(try waitJS("agents-info-claude").bottom <= waitJS("agents-info-codex").top, "Claude's block sits above Codex's.")
        for (side, section) in [(jsSide, "agents-info"), (nativeSide, "native-agents-info")] {
            _ = try c30WaitInside(side, section)
            try assert(try queryInside(section).contains { $0.label.lowercased() == "agents info" }, "The \(side) title reads Agents info.")
        }
        for suffix in ["-claude-account", "-codex-status", "-codex-credits", "-claude-updated"] {
            try assert(pluginText(try waitJS("agents-info\(suffix)")) == pluginText(try waitNative("native-agents-info\(suffix)")),
                       "Both show the same text for \(suffix).")
        }
        try assert(pluginText(try waitJS("agents-info-claude-account")) == "claude@example.com Team",
                   "The account and plan share the row below the name.")
        try assert(pluginText(try waitJS("agents-info-codex-status")) == "Near limit", "Codex is near its limit.")
        try assert(pluginText(try waitJS("agents-info-codex-credits")) == "Credits available", "Codex shows its credits.")
        let fiveHour = accessibleLabelOrValue(of: try waitJS("agents-info-claude-window-five_hour"))
        try assert(fiveHour.contains("5h") && fiveHour.contains("5%") && fiveHour.contains("Resets in 3h 24m"),
                   "A window row reads as one element: \(fiveHour)")
        try assert(fiveHour == accessibleLabelOrValue(of: try waitNative("native-agents-info-claude-window-five_hour")),
                   "Both window rows read the same.")
        try attach("Agents info- JavaScript beside native")

        // Collapsing is the Disclosure atom's own; each side keeps its own state.
        func commit() -> String { pluginText(try? js("plugin-last-commit")) }
        func lastAction() -> String { pluginText(try? js("js-last-action")) }
        let expandedHeight = try waitJS("agents-info").height
        try click(waitJS("agents-info-toggle"))
        try waitUntil(timeout: .seconds(5), "Collapsing hides the JavaScript blocks.") {
            try js("agents-info-claude") == nil && js("agents-info-codex") == nil
        }
        try assert(try waitJS("agents-info-toggle").value == "Collapsed", "The JavaScript title reads Collapsed.")
        try assert(try waitJS("agents-info").height < expandedHeight, "The collapsed section is only its title.")
        try assert(try native("native-agents-info-claude") != nil, "The native section stays open.")
        try assert(try waitNative("native-agents-info-toggle").value == "Expanded", "The native title still reads Expanded.")
        try waitUntil(timeout: .seconds(5), "The title ran onToggle.") { lastAction() == "Last: collapse" }
        try waitUntil(timeout: .seconds(5), "Collapsing changed only the Disclosure's props and the readout: \(commit())") {
            commit().hasPrefix("Commit 2: update, text → nodes ")
        }
        try attach("Agents info- JavaScript section collapsed, native open")
        try click(waitNative("native-agents-info-toggle"))
        try waitUntil(timeout: .seconds(5), "The native title collapses its own section.") { try native("native-agents-info-claude") == nil }
        try assert(try waitNative("native-agents-info-toggle").value == "Collapsed", "The native title reads Collapsed.")
        try assertSameSize("")
        try attach("Agents info- both sections collapsed")
        try click(waitJS("agents-info-toggle"))
        try click(waitNative("native-agents-info-toggle"))
        _ = try waitJS("agents-info-claude")
        _ = try waitNative("native-agents-info-claude")
        try assert(try waitJS("agents-info-toggle").value == "Expanded", "The JavaScript title reads Expanded again.")
        try waitUntil(timeout: .seconds(5), "Expanding ran onToggle.") { lastAction() == "Last: expand" }
        try waitUntil(timeout: .seconds(5), commit()) { commit().hasPrefix("Commit 3: update, text → nodes ") }
        try assert(abs(try waitJS("agents-info").height - expandedHeight) <= 1, "Expanded again, the section is its full height.")

        // A signed-out agent shows Log in instead of its usage.
        try click(waitJS("js-toggle-signed-out"))
        try click(waitNative("native-toggle-signed-out"))
        _ = try waitJS("agents-info-login-claude")
        _ = try waitNative("native-agents-info-login-claude")
        try assert(try js("agents-info-claude-window-five_hour") == nil, "A signed-out agent shows no usage.")
        try assertSameSize("-login-claude")
        try assertSameSize("-claude")
        try attach("Agents info- Claude signed out in both")
        try click(waitJS("agents-info-login-claude"))
        try waitUntil(timeout: .seconds(5), "Log in ran its JavaScript handler.") { lastAction() == "Last: login claude" }
        _ = try waitJS("agents-info-claude-window-five_hour")
        try assert(try js("agents-info-login-claude") == nil, "Logged in again, Log in goes away.")
        try waitUntil(timeout: .seconds(5), "Log in is one commit: \(commit())") { commit().hasPrefix("Commit 5: ") }
        try attach("Agents info- Claude logged in again in JavaScript")

        try click(waitJS("agents-info-switch-codex"))
        try waitUntil(timeout: .seconds(5), "The switch-account button ran its JavaScript handler with its provider.") {
            lastAction() == "Last: switch codex"
        }
        try waitUntil(timeout: .seconds(5), "Switching changed only the readout: \(commit())") { commit().hasPrefix("Commit 6: text → node ") }
        try assert(pluginText(try waitNative("native-last-action")) == "Last: expand", "The native section keeps its own state.")
    }

    // case-contract: test_plugin_kanban_column_renders_from_atoms_like_native | The Plugin Catalog's Kanban Column page shows the board's columns composed in JavaScript from atoms beside the native SwiftUI columns the board uses, built from the same atoms and sample models (a column's cards are native and not part of the page): each side shows an empty Backlog column whose empty state holds its Add button (a prominent New Task button, without a pulsing ring, beside the No tasks yet message, the empty state one container labeled by that message) and whose header has none, an In Progress column with a count of 2 and no empty state, a Blocked column with the Waiting for user intervention notice and its empty state, a Waiting Response column washed in its purple accent (a tint Panel filling the column with a soft fill and hairline border in the accent, its pixels visibly purple beside the other columns, and its count in the accent) and its empty state, and a Done column with its empty state, with the board's identifiers (column-heading, column-count, add-backlog-task-button, empty-state, blocked-waiting-indicator), and every one is the same size in both and reads the same text (the uppercased title, the count, No tasks yet with Create a task to get started or Drop a task here). The JavaScript tree uses only atoms (Panel, Stack, Text, Icon, Label, Button, Spacer): each column is a Panel holding the header (a status dot Panel, the title, a Spacer, the count Panel, and for a Backlog with tasks the Add button), then the notice and the empty state, which is a dashed Panel with centered content (for the empty Backlog its message Stack and the prominent Add Button, which has no pulse prop); only the tinted column nests that content in its tint Panel. Pressing the JavaScript Add button runs its onPress in JavaScript (Last: add) as one commit that changes only the readout, and the native Add button runs its own handler without touching the JavaScript side. Rendered with a Backlog that has tasks, the JavaScript Backlog has no empty state and its header ends with the plain bordered small Add button, whose onPress still runs. On the board itself, every column keeps its column-<status>, column-heading-<status> and empty-state-<status> identifiers, the Backlog its Add button and the Blocked column its notice, now built from the same atoms.
    func test_plugin_kanban_column_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try c30OpenCatalogExample("plugin-catalog-kanban-column")
        let jsSide = "plugin-catalog-js-kanban-column", nativeSide = "plugin-catalog-native-kanban-column"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript columns render without errors.")

        // The board window behind the catalog has the same identifiers, so every lookup is
        // scoped to its catalog column.
        func js(_ identifier: String) throws -> AccessibleElement { try c30WaitInside(jsSide, identifier) }
        func native(_ identifier: String) throws -> AccessibleElement { try c30WaitInside(nativeSide, identifier) }
        func side(_ prefix: String, _ identifier: String) throws -> AccessibleElement {
            prefix.isEmpty ? try js(identifier) : try native(prefix + identifier)
        }
        func assertSameSize(_ identifier: String) throws {
            let a = try js(identifier), b = try native("native-\(identifier)")
            try assert(abs(a.width - b.width) <= 1, "\(identifier) has the same width in both: \(a.bounds) vs \(b.bounds)")
            try assert(abs(a.height - b.height) <= 1, "\(identifier) has the same height in both: \(a.bounds) vs \(b.bounds)")
        }
        for key in ["backlog", "in-progress", "blocked", "waiting-response", "done"] {
            for identifier in ["column-\(key)", "column-heading-\(key)", "column-count-\(key)"] {
                try assertSameSize(identifier)
            }
        }
        for identifier in ["add-backlog-task-button", "empty-state-backlog", "blocked-waiting-indicator", "empty-state-blocked",
                           "empty-state-waiting-response", "empty-state-done"] {
            try assertSameSize(identifier)
        }
        // Only the Waiting Response column is washed purple, on both sides. It is second in the
        // sample, so its top and its neighbours' sit in the window.
        let catalogPage = try waitFor("plugin-catalog-scroll")
        for prefix in ["", "native-"] {
            let waitingTint = try c30Purpleness(side(prefix, "column-waiting-response"), visibleIn: catalogPage)
            for key in ["backlog", "in-progress"] {
                let neutral = try c30Purpleness(side(prefix, "column-\(key)"), visibleIn: catalogPage)
                try assert(waitingTint > neutral + 0.012,
                           "\(prefix)column-waiting-response reads purple beside \(key) (\(waitingTint) vs \(neutral)).")
            }
        }
        try assert(try c30Inside(jsSide, "empty-state-in-progress") == nil, "A column with tasks has no empty state.")
        try assert(try c30Inside(nativeSide, "native-empty-state-in-progress") == nil, "A native column with tasks has no empty state.")
        try assert(pluginText(try js("column-heading-in-progress")) == "IN PROGRESS", "The title is uppercased.")
        try assert(pluginText(try js("column-heading-in-progress")) == pluginText(try native("native-column-heading-in-progress")),
                   "Both show the same title.")
        for key in ["backlog", "in-progress", "blocked", "waiting-response", "done"] {
            try assert(pluginText(try js("column-count-\(key)")) == pluginText(try native("native-column-count-\(key)")),
                       "Both show the same count for \(key).")
        }
        try assert(pluginText(try js("column-count-in-progress")) == "2", "In Progress counts 2.")
        for key in ["backlog", "blocked", "waiting-response", "done"] {
            let label = accessibleLabelOrValue(of: try js("empty-state-\(key)"))
            try assert(label.contains("No tasks yet"), "The \(key) empty state reads No tasks yet: \(label)")
        }
        try assert(accessibleLabelOrValue(of: try js("empty-state-backlog")).contains("Create a task to get started"),
                   "The Backlog empty state invites creating a task.")
        try assert(accessibleLabelOrValue(of: try js("empty-state-done")).contains("Drop a task here"),
                   "The Done empty state invites dropping a task.")
        // The empty Backlog's Add button sits in its empty state, below its header, on both sides.
        for prefix in ["", "native-"] {
            let add = try side(prefix, "add-backlog-task-button"), empty = try side(prefix, "empty-state-backlog")
            try assert(add.left >= empty.left && add.right <= empty.right && add.top >= empty.top && add.bottom <= empty.bottom,
                       "\(prefix)add-backlog-task-button \(add.bounds) sits inside the empty state \(empty.bounds).")
            try assert(add.top > side(prefix, "column-heading-backlog").bottom, "\(prefix)add-backlog-task-button is below the header.")
            try assert(accessibleLabelOrValue(of: empty).contains("Create a task to get started"), "\(prefix)empty-state-backlog reads its message.")
        }
        for container in [jsSide, nativeSide] {
            try assert(try queryInside(container).contains { $0.label == "Waiting for user intervention" },
                       "The \(container) Blocked column shows its notice.")
        }
        try assert(try js("column-backlog").bottom <= js("column-in-progress").top, "The columns stack in the order of the sample.")
        try attach("Kanban columns- JavaScript beside native")

        // Pressing Add runs the pressed side's own handler.
        func commit() -> String { pluginText(try? c30Inside(jsSide, "plugin-last-commit")) }
        try click(js("add-backlog-task-button"))
        try waitUntil(timeout: .seconds(5), "Add ran its JavaScript handler.") { pluginText(try? js("js-last-action")) == "Last: add" }
        try waitUntil(timeout: .seconds(5), "Pressing Add changed only the readout: \(commit())") { commit().hasPrefix("Commit 2: text → node ") }
        try assert(pluginText(try native("native-last-action")) == "Last: none", "The native columns keep their own state.")
        try click(native("native-add-backlog-task-button"))
        try waitUntil(timeout: .seconds(5), "The native Add button ran its handler.") {
            pluginText(try? native("native-last-action")) == "Last: add"
        }
        try attach("Kanban columns- Add pressed in both")
    }

    // case-contract: test_plugin_card_uses_default_content_padding | The Plugin Catalog's Card page gives a Card with no padding prop its 14-point default, while `padding: 0` removes it. `plugin render --page Card` omits the default common padding but keeps the explicit zero override on the second Card, and in the UI two otherwise identical cards have the same width while the default-padded card is 28 points taller; each card keeps its own content inside the surface. The Card raises onHover without taking the clicks that press it: `plugin render` lists onPress, onMenu and onHover on the first Card, whose readout starts at Hover: idle; an onHover true event turns it to Hover: hovering and false back to Hover: idle, each one commit, and a press between them still runs onPress (Pressed 1 times). In the UI the pointer in the Card's padding shows Hover: hovering, a click on its content while hovered runs onPress (Pressed 1 times), and moving the pointer away shows Hover: idle.
    func test_plugin_card_uses_default_content_padding() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try c30OpenCatalogExample("plugin-catalog-atom-Card")
        let defaultCard = try waitFor("card-demo"), zeroCard = try waitFor("card-zero-padding")
        try assert(abs(defaultCard.width - zeroCard.width) <= 1,
                   "Both Cards have the same width and one-line content: \(defaultCard.bounds) vs \(zeroCard.bounds)")
        try assert(abs(defaultCard.height - zeroCard.height - 28) <= 2,
                   "With identical one-line content, the default Card adds 14 points on each vertical edge: \(defaultCard.bounds) vs \(zeroCard.bounds)")
        try attachRegionScreenshot([defaultCard], named: "Card atom- default 14-point content padding", padding: 0)
        try attachRegionScreenshot([zeroCard], named: "Card atom- explicit zero padding", padding: 0)

        // The pointer over the Card, its padding included, runs onHover, and a click on its content
        // still runs onPress.
        try moveMouseAway()
        try waitUntil(timeout: .seconds(5), "The Card starts idle") { pluginText(try? query("card-hover")) == "Hover: idle" }
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(defaultCard.left + 3), String(defaultCard.midY)])
        try waitUntil(timeout: .seconds(5), "The pointer in the Card's padding runs onHover") { pluginText(try? query("card-hover")) == "Hover: hovering" }
        try click(defaultCard)
        try waitUntil(timeout: .seconds(5), "A click on the hovered Card's content runs onPress") { pluginText(try? query("card-pressed")) == "Pressed 1 times" }
        try attachRegionScreenshot([defaultCard], named: "Card atom- hovered and pressed", padding: 0)
        try moveMouseAway()
        try waitUntil(timeout: .seconds(5), "Leaving the Card runs onHover again") { pluginText(try? query("card-hover")) == "Hover: idle" }
    }

    // case-contract: test_plugin_presentation_atoms_open_modal_page_and_side_panel | Plugins present UI the three ways the board does, each a controlled atom whose first child is what it is presented from and stays laid out as usual. On the Plugin Catalog's Modal page, the Open modal button runs onPress (Last: open) and opens a 320-point sheet over the window that starts with the standard header its title props describe (its icon, the Modal title and its subtitle, and a close button) above content that brings no padding of its own yet sits 24 points in from the sheet's edges (the default inset) and a default spacing below the header, with a Done button; Done closes it (Last: done), the header's close button closes it through onDismiss (Last: dismiss), and Escape closes it again through onDismiss. A Required choice Modal on the same page sets dismissible false (`plugin render` reports it, and omits dismissible on the first Modal): opened (Last: required open), its header has no close button and Escape leaves it open without running onDismiss, and only its own Choose button closes it (Last: required choose). On the Popover page the anchor opens a popover whose content, again with no padding of its own, is inset 14 points by default and spaced apart, and Escape dismisses it; a titled Modal and a second Popover each override inset to 0 and spacing to 4, which the UI geometry and `plugin render` tree both confirm. On the Page page, Open page (Last: open) slides a page over the whole 420 by 220 point view below it, covering that view's frame and showing its title, and its Back button closes it (Last: back), uncovering the view. On the same page, a Page with replace true takes the place of the 420 by 120 point view it replaces: Replace with page (Last: replace) shows the 360 by 100 point page at the same origin, with the replaced view absent from accessible controls and a click at its old opener leaving Last: replace, and the page's Back button closes it (Last: replace back), bringing the view back. On the SidePanel page, Open trailing (Last: open trailing) slides a 200-point panel as tall as the 480 by 240 point view below it in over that view's trailing edge, Open leading (Last: open leading) over its leading edge, and the panel's close button closes it (Last: close). `plugin render` keeps each atom's presented content in the tree after its first child, and opening or closing is one commit that updates only the presentation atom's props and the readout. `plugin render` reports the Modal's title, subtitle and icon with no inset or spacing set and the Popover's content with no Stack of its own, and an explicit inset and spacing override the defaults with no errors. Only a Modal raises onDismiss: a Page or SidePanel given an onDismiss handler, or a Modal, Page or SidePanel without isPresented or with a mistyped width or edge, or a mistyped Modal title or inset, Page replace or Popover spacing, is reported in errors.
    func test_plugin_presentation_atoms_open_modal_page_and_side_panel() throws {
        try launchApp(defaultParent: fixture.parent.path)
        func open(_ atom: String) throws {
            try c30OpenCatalogExample("plugin-catalog-atom-\(atom)")
            _ = try waitFor("plugin-catalog-title") { $0.text == atom }
            try assert(try query("plugin-error") == nil, "The \(atom) page renders without errors.")
        }
        func text(_ id: String) -> String { pluginText(try? query(id)) }

        // Modal: a sheet over the window with the standard header and padded content, closed by
        // its Done button, its close button or Escape.
        try open("Modal")
        try assert(try query("modal-demo-title") == nil, "The modal starts closed.")
        try assert(try waitFor("modal-open").width < 200, "The Modal's width sizes its sheet, not the button it is presented from.")
        let catalogWindow = try c30ActiveWindow()
        try click(waitFor("modal-open"))
        let modalTitle = try waitFor("modal-demo-title", timeout: .seconds(5))
        try assert(text("modal-last") == "Last: open", "Open modal ran onPress.")
        try assert(pluginText(modalTitle) == "Modal title", "The header shows the Modal's title.")
        let sheetWindow = try c30SheetBounds(over: catalogWindow)
        // The window manager reports GTK's dialog window with a 1-pixel frame around its content,
        // so the sheet is the Modal's content frame (`modal-demo`), which fills that separate window.
        let sheetContent = try waitFor("modal-demo")
        let sheet = sheetContent.bounds
        try assert(zip(sheet, sheetWindow).allSatisfy { abs($0 - $1) <= 2 },
                   "The modal is a sheet window over the catalog, filled by its content: \(sheet) in \(sheetWindow)")
        let modalBody = try waitFor("modal-body"), modalClose = try waitFor("modal-demo-close"), done = try waitFor("modal-done")
        try assert(abs(sheet[2] - 320) <= 1, "The sheet is the modal's 320-point width: \(sheet)")
        try assert(done.left >= sheet[0] && done.right <= sheet[0] + sheet[2] && done.top >= sheet[1] && done.bottom <= sheet[1] + sheet[3],
                   "The Done button is in the sheet.")
        let modalSubtitle = try waitFor("name:A standard header over padded content")
        try assert(abs(modalBody.left - sheet[0] - 24) <= 1, "The content is inset 24 points by default: \(modalBody.bounds) in \(sheet)")
        try assert(abs(modalTitle.top - sheet[1] - 24) <= 4, "The header is inset from the top too: \(modalTitle.bounds) in \(sheet)")
        try assert(modalTitle.left > modalBody.left + 20, "The header's icon sits before the title.")
        try assert(abs(modalBody.top - modalSubtitle.bottom - 16) <= 2,
                   "The content follows the subtitle by the default 16-point spacing: \(modalBody.bounds) after \(modalSubtitle.bounds)")
        try assert(abs(sheet[0] + sheet[2] - modalClose.right - 24) <= 8,
                   "The close button sits at the header's trailing inset: \(modalClose.bounds) in \(sheet)")
        try attach("Modal atom- standard header over padded content")
        try attach("Modal atom- sheet content", elementID: "modal-demo")
        try click(done)
        try waitUntil(timeout: .seconds(5), "Done closes the sheet through its handler.") {
            try query("modal-demo-title") == nil && text("modal-last") == "Last: done"
        }
        try c30WaitForActive(catalogWindow)
        try click(waitFor("modal-open"))
        _ = try waitFor("modal-demo-title", timeout: .seconds(5))
        try click(waitFor("modal-demo-close"))
        try waitUntil(timeout: .seconds(5), "The header's close button runs onDismiss, which closes the sheet.") {
            try query("modal-demo-title") == nil && text("modal-last") == "Last: dismiss"
        }
        try c30WaitForActive(catalogWindow)
        try click(waitFor("modal-open"))
        _ = try waitFor("modal-demo-title", timeout: .seconds(5))
        try assert(text("modal-last") == "Last: open", "The modal opens again.")
        try keys("Escape")
        try waitUntil(timeout: .seconds(5), "Escape runs onDismiss, which closes the sheet.") {
            try query("modal-demo-title") == nil && text("modal-last") == "Last: dismiss"
        }
        try c30WaitForActive(catalogWindow)
        try click(waitFor("modal-override-open"))
        let compactTitle = try waitFor("modal-override-title", timeout: .seconds(5))
        let compactBody = try waitFor("modal-override-body")
        // As above, the sheet is its content frame inside the dialog window's 1-pixel frame.
        _ = try c30SheetBounds(over: catalogWindow)
        let compactSheet = try waitFor("modal-override").bounds
        // macOS measures 13.5 and 15 points from the title text: a zero inset leaves only the
        // sheet's native margin, which GTK's dialog doesn't have. The header row is as tall as its
        // close button, so the zero inset puts that row at the sheet's top edge and the 4-point
        // spacing override is the gap between the row and the body.
        let compactClose = try waitFor("modal-override-close")
        let headerTop = min(compactTitle.top, compactClose.top), headerBottom = max(compactTitle.bottom, compactClose.bottom)
        try assert(abs(headerTop - compactSheet[1]) <= 2,
                   "The zero inset puts the header at the sheet's top: \(headerTop) vs \(compactSheet)")
        try assert(abs(compactBody.top - headerBottom - 4) <= 2,
                   "The 4-point spacing override separates the header from the body: \(compactBody.top - headerBottom)")
        try attachRegionScreenshot([compactTitle, compactBody], named: "Modal atom- explicit inset and spacing overrides", padding: 12)
        try click(waitFor("modal-override-close"))
        try waitForAbsence("modal-override-title", timeout: .seconds(5))
        try c30WaitForActive(catalogWindow)
        // A Modal with dismissible false: no close button, Escape leaves it open, and only its own
        // Choose button closes it.
        try click(waitFor("modal-required-open"))
        _ = try waitFor("modal-required-title", timeout: .seconds(5))
        try assert(text("modal-last") == "Last: required open", "The required Modal opened through onPress.")
        try assert(try query("modal-required-close") == nil, "A Modal that isn't dismissible has no close button.")
        try attach("Modal atom- dismissible false, no close button", elementID: "modal-required")
        try keys("Escape")
        Thread.sleep(forTimeInterval: 1)
        try assert(try query("modal-required-title") != nil, "Escape leaves a Modal that isn't dismissible open.")
        try assert(text("modal-last") == "Last: required open", "Escape doesn't run its onDismiss.")
        try click(waitFor("modal-required-choose"))
        try waitUntil(timeout: .seconds(5), "Its own Choose button closes it.") {
            try query("modal-required-title") == nil && text("modal-last") == "Last: required choose"
        }
        try c30WaitForActive(catalogWindow)

        // Popover: its content padded and spaced by default.
        try open("Popover")
        try click(waitFor("popover-anchor"))
        let popoverTitle = try waitFor("popover-title", timeout: .seconds(5)), popoverBody = try waitFor("popover-body")
        let popover = try unwrap(try popoverWindowBounds(containing: popoverTitle), "the popover's window")
        try assert(abs(popoverBody.top - popoverTitle.bottom - 10) <= 2, "The popover's children use the 10-point default spacing.")
        let defaultPopoverHeight = popover[3]
        try attach("Popover atom- padded content")
        try attachRegionScreenshot([popoverTitle, popoverBody], named: "Popover atom- content inset 14 points", padding: 14)
        try keys("Escape")
        try waitUntil(timeout: .seconds(5), "Escape dismisses the popover.") {
            try query("popover-title") == nil && text("popover-last") == "Last: dismiss"
        }
        try click(waitFor("popover-override-anchor"))
        let overrideTitle = try waitFor("popover-override-title", timeout: .seconds(5)), overrideBody = try waitFor("popover-override-body")
        let overridePopover = try unwrap(try popoverWindowBounds(containing: overrideTitle), "the second popover's window")
        try assert(abs(defaultPopoverHeight - overridePopover[3] - 34) <= 3,
                   "Matching content and arrow edges isolate 28 points of default inset plus the 6-point spacing difference: \(popover) vs \(overridePopover)")
        try assert(abs(overrideBody.top - overrideTitle.bottom - 4) <= 2, "The explicit spacing override is applied.")
        try attachRegionScreenshot([overrideTitle, overrideBody], named: "Popover atom- explicit inset and spacing overrides", padding: 4)
        try keys("Escape")
        try waitForAbsence("popover-override-title", timeout: .seconds(5))

        // Page: slides over all of the view below it, closed by its Back button.
        try open("Page")
        let pageBase = try waitFor("page-base", timeout: .seconds(5))
        try assert(abs(pageBase.width - 420) <= 1 && abs(pageBase.height - 220) <= 1, "The view below is 420×220: \(pageBase.bounds)")
        try assert(try query("page-demo") == nil, "The page starts closed.")
        try click(waitFor("page-open"))
        _ = try waitFor("page-title", timeout: .seconds(5))
        try assert(text("page-last") == "Last: open", "Open page ran onPress.")
        let page = try waitFor("page-demo") { abs($0.left - pageBase.left) < 1 }
        try assert(abs(page.width - pageBase.width) <= 1 && abs(page.height - pageBase.height) <= 1 && abs(page.top - pageBase.top) <= 1,
                   "The page covers the view: \(page.bounds) over \(pageBase.bounds)")
        try attach("Page atom- page over its view")
        try click(waitFor("page-back"))
        try waitUntil(timeout: .seconds(5), "Back closes the page.") { try query("page-demo") == nil && text("page-last") == "Last: back" }
        try assert(try waitFor("page-open").enabled, "The view is uncovered again.")

        // A replacing Page takes its view's place at once (an open task over the board), and Back brings the view back.
        let replaceBase = try waitFor("page-replace-base", timeout: .seconds(5))
        try assert(try query("page-replace-surface") == nil, "The replacing page starts closed.")
        let opener = try waitFor("page-replace-open")
        try click(opener)
        _ = try waitFor("page-replace-title", timeout: .seconds(5))
        try assert(text("page-last") == "Last: replace", "Replace with page ran onPress.")
        // GTK keeps the replaced view built but hidden, which leaves the accessibility tree.
        try waitForAbsence("page-replace-base", timeout: .seconds(5))
        let replacing = try waitFor("page-replace-surface")
        try assert(abs(replacing.left - replaceBase.left) <= 1 && abs(replacing.top - replaceBase.top) <= 1
                   && abs(replacing.width - 360) <= 1 && abs(replacing.height - 100) <= 1,
                   "The page sits where the view was: \(replacing.bounds) for \(replaceBase.bounds)")
        try click(opener)
        try assert(text("page-last") == "Last: replace", "The previous opener location takes no input.")
        try attach("Page atom- page replacing its view")
        try attach("Replacing Page detail", elementID: "page-replace-surface")
        try click(waitFor("page-replace-back"))
        try waitUntil(timeout: .seconds(5), "Back closes the replacing page.") {
            try query("page-replace-surface") == nil && text("page-last") == "Last: replace back"
        }
        try assert(try waitFor("page-replace-open").enabled, "The replaced view is back.")

        // SidePanel: slides in over either edge of the view below it; its controls are reachable.
        func pressPanelClose() throws { try click(waitFor("side-panel-close", timeout: .seconds(5))) }
        try open("SidePanel")
        let panelBase = try waitFor("side-panel-base", timeout: .seconds(5))
        try assert(try query("side-panel-demo") == nil, "The panel starts closed.")
        try click(waitFor("side-panel-open-trailing"))
        _ = try waitFor("side-panel-title", timeout: .seconds(5))
        try assert(text("side-panel-last") == "Last: open trailing", "Open trailing ran onPress.")
        var panel = try waitFor("side-panel-demo") { abs($0.right - panelBase.right) < 1 }
        try assert(abs(panel.width - 200) <= 1, "The panel is its 200-point width: \(panel.bounds)")
        try assert(abs(panel.height - panelBase.height) <= 1 && abs(panel.top - panelBase.top) <= 1,
                   "The panel is as tall as the view: \(panel.bounds) over \(panelBase.bounds)")
        try attach("SidePanel atom- trailing panel")
        try pressPanelClose()
        try waitUntil(timeout: .seconds(5), "The close button closes the panel.") {
            try query("side-panel-demo") == nil && text("side-panel-last") == "Last: close"
        }
        try click(waitFor("side-panel-open-leading"))
        _ = try waitFor("side-panel-title", timeout: .seconds(5))
        try assert(text("side-panel-last") == "Last: open leading", "Open leading ran onPress.")
        panel = try waitFor("side-panel-demo") { abs($0.left - panelBase.left) < 1 }
        try assert(abs(panel.width - 200) <= 1, "The leading panel is 200 points wide: \(panel.bounds)")
        try attach("SidePanel atom- leading panel")
        try pressPanelClose()
        try waitForAbsence("side-panel-demo", timeout: .seconds(5))
    }

    // MARK: - Helpers for these cases

    /// Opens the Plugin Catalog when it isn't open, then selects the sidebar row `identifier`,
    /// scrolling the sidebar until it is on screen (the macOS `catalogSidebarRow`).
    private func c30OpenCatalogExample(_ identifier: String) throws {
        if try query("plugin-catalog-atom-Stack") == nil {
            try click(waitFor("plugins-menu"))
            try click(waitFor("open-plugin-catalog"))
        }
        let anchor = try waitFor("plugin-catalog-atom-*", timeout: .seconds(15))
        let window = try c30WindowGeometry(c30ActiveWindow())
        // A GTK row scrolled out of the sidebar still reports its bounds, so it is on screen once
        // it lies inside the catalog window below its header bar.
        func onScreen() throws -> AccessibleElement? {
            guard let row = try query(identifier), row.width > 0, row.height > 0,
                  row.top >= window[1] + 48, row.bottom <= window[1] + window[3] - 4 else { return nil }
            return row
        }
        var scrolls = 0
        while try onScreen() == nil, scrolls < 30 {
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(anchor.midX), String(window[1] + window[3] / 2),
                                                 "click", "--repeat", "3", "--delay", "30", scrolls < 15 ? "5" : "4"])
            Thread.sleep(forTimeInterval: 0.2)
            scrolls += 1
        }
        let row = try unwrap(try onScreen(), "\(identifier) on screen in the catalog sidebar")
        try click(waitFor(identifier) { $0.bounds == row.bounds })
    }

    /// The first visible element `identifier` inside the first visible element `container`.
    private func c30Inside(_ container: String, _ identifier: String) throws -> AccessibleElement? {
        try queryInside(container, id: identifier).first { $0.width > 0 && $0.height > 0 }
    }

    /// Waits for `identifier` inside `container`, and for its bounds to settle.
    private func c30WaitInside(_ container: String, _ identifier: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
        var previous: AccessibleElement?
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "\(container) should show \(identifier).") {
            let current = try c30Inside(container, identifier)
            defer { previous = current }
            if let current, current == previous { found = current; return true }
            return false
        }
        return try unwrap(found, identifier)
    }

    private func c30WindowGeometry(_ id: String) throws -> [Int] {
        let shape = String(decoding: try command("/usr/bin/xdotool", ["getwindowgeometry", "--shell", id], status: nil), as: UTF8.self)
        var values: [String: Int] = [:]
        for line in shape.split(separator: "\n") {
            let parts = line.split(separator: "=")
            if parts.count == 2 { values[String(parts[0])] = Int(parts[1]) }
        }
        return [values["X"] ?? 0, values["Y"] ?? 0, values["WIDTH"] ?? 0, values["HEIGHT"] ?? 0]
    }

    private func c30ActiveWindow() throws -> String {
        String(decoding: try command("/usr/bin/xdotool", ["getactivewindow"], status: nil), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The bounds of the sheet window the Modal opened over `parent`, as the macOS `app.sheets.firstMatch.frame`.
    private func c30SheetBounds(over parent: String) throws -> [Int] {
        var sheet: String?
        try waitUntil(timeout: .seconds(5), "The modal opens as a sheet window over the catalog.") {
            let active = try c30ActiveWindow()
            if active != parent && !active.isEmpty { sheet = active; return true }
            return false
        }
        return try c30WindowGeometry(unwrap(sheet, "the sheet window"))
    }

    /// Waits for `window` to get the keyboard back once a sheet closes, so the next click or key
    /// reaches it (see "Known pitfalls" in docs/linux-ui-porting.md).
    private func c30WaitForActive(_ window: String) throws {
        try waitUntil(timeout: .seconds(10), "The catalog window gets the keyboard back once the sheet closes.") {
            try c30ActiveWindow() == window
        }
    }

    /// The macOS `columnPurpleness`: the mean of (blue + red) / 2 - green over a strip along the
    /// column's top, read from the screen.
    private func c30Purpleness(_ column: AccessibleElement, visibleIn container: AccessibleElement) throws -> Double {
        let x0 = column.left + column.width / 5, y0 = column.top + 4, x1 = column.left + column.width * 4 / 5, y1 = column.top + 10
        try assert(x0 >= container.left && x1 <= container.right && y0 >= container.top && y1 <= container.bottom,
                   "\(column.id ?? "")'s sampled strip should be visible in \(container.bounds).")
        let script = """
            import sys
            from PIL import ImageGrab
            x0, y0, x1, y1 = map(int, sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x0, y0, x1, y1)).convert('RGB')
            values = [((b + r) / 2 - g) / 255 for (r, g, b) in image.getdata()]
            print(sum(values) / len(values))
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + [x0, y0, x1, y1].map(String.init)), as: UTF8.self)
        return try unwrap(Double(output.trimmingCharacters(in: .whitespacesAndNewlines)), "the column's purpleness")
    }
}

extension LinuxUIFixture {
    static let cases30Composites: [String: LinuxUICase] = [
        "test_plugin_task_item_renders_from_atoms_like_native": { try $0.test_plugin_task_item_renders_from_atoms_like_native() },
        "test_plugin_agents_info_renders_from_atoms_like_native": { try $0.test_plugin_agents_info_renders_from_atoms_like_native() },
        "test_plugin_kanban_column_renders_from_atoms_like_native": { try $0.test_plugin_kanban_column_renders_from_atoms_like_native() },
        "test_plugin_card_uses_default_content_padding": { try $0.test_plugin_card_uses_default_content_padding() },
        "test_plugin_presentation_atoms_open_modal_page_and_side_panel": { try $0.test_plugin_presentation_atoms_open_modal_page_and_side_panel() },
    ]
}
