import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases31.swift.
extension LinuxUIFixture {
    // case-contract: test_plugin_done_archive_renders_from_atoms_like_native | The Plugin Catalog's Done Archive page shows the board's Done archive composed in JavaScript from atoms above the native SwiftUI archive the board presents, built from the same atoms and sample model, each opened by the board header's archive button (the bordered Button atom with the archivebox icon, labelled Done tasks) into a 340-point SidePanel over the trailing edge of a 560 by 460 point stand-in for the board, open at first. Both show the Done tasks title and its close button, the search field with its Search tasks and conversations placeholder, and a list of five rows, each a button opening its task with the done checkmark, its title and its date, beside its pull request actions: a #227 link valued merged (its PR's state, which also ends its help), a PR button beside a #228 link, a PRs button, a disabled busy PR button showing a spinner, and nothing for a task without repositories, each at the same size in both and with the board archive's identifiers (done-archive-task, done-archive-create-pr, done-archive-pr-link, done-archive-search, and done-archive-list valued 5 tasks loaded). The JavaScript tree uses only atoms (SidePanel, Stack, Text, Icon, Button, Link, Spinner, Spacer, Divider, TextField, Scroll), its search a plain TextField on a rounded Stack. The list's end is in view, so its onEndReached runs on both sides (End reached). Typing in the JavaScript search runs onChange (Last: search followed by the text), narrows the rows to the matching title and shows the clear button, which clears the search and brings every row back; a search that matches nothing shows No matching tasks instead of the list. A PR button runs its handler with its task (Last: create pr followed by the title), a row runs open (Last: open followed by the title) and slides the panel away, the archive button opens it again (Last: toggle open), and the close button closes it (Last: close), while the native archive keeps its own state. The list raises no onPress, so pressing it is refused as invalid_argument.
    func test_plugin_done_archive_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try openCatalogComposite("plugin-catalog-done-archive")
        let jsSide = "plugin-catalog-js-done-archive", nativeSide = "plugin-catalog-native-done-archive"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript archive renders without errors.")

        func js(_ id: String) -> AccessibleElement? { inside(jsSide, id) }
        func native(_ id: String) -> AccessibleElement? { inside(nativeSide, id) }
        let ids = (1...5).map { "4F3A2C10-0000-4000-8000-00000000000\($0)" }
        let titles = ["Fix Skills page tab row layout", "Purple tint for the Waiting Response column", "Update the clean-mac AMI and monitoring",
                      "Investigate and fix a task error", "Plan the next release notes"]
        for (side, prefix) in [(jsSide, ""), (nativeSide, "native-")] {
            let panel = try waitInside(side, "\(prefix)done-archive-panel")
            let board = try waitInside(side, "\(prefix)done-archive-board")
            try assert(abs(board.width - 560) <= 1 && abs(board.height - 460) <= 1, "The board stand-in is 560×460: \(board.bounds)")
            try waitUntil(timeout: .seconds(5), "The panel rests along the board's trailing edge.") {
                guard let panel = inside(side, "\(prefix)done-archive-panel") else { return false }
                return abs(panel.right - board.right) <= 1
            }
            try assert(abs(panel.width - 340) <= 1, "The archive's side panel is 340 points wide: \(panel.width)")
            try assert(abs(panel.height - board.height) <= 1, "The side panel is as tall as the board.")
            let button = try waitInside(side, "\(prefix)done-archive-button")
            try assert(button.name == "Done tasks", "The archive button is labelled Done tasks: \(button.name)")
        }
        for identifier in ["done-archive-button", "done-archive-panel", "done-archive-title", "close-done-archive-button", "done-archive-search", "done-archive-list",
                           "done-archive-pr-link-\(ids[0])-227", "done-archive-create-pr-\(ids[1])", "done-archive-pr-link-\(ids[1])-228",
                           "done-archive-create-pr-\(ids[2])", "done-archive-create-pr-\(ids[3])"] + ids.map({ "done-archive-task-\($0)" }) {
            try assertSameSize(jsSide, identifier, nativeSide, "native-\(identifier)")
        }
        try assert(pluginText(js("done-archive-title")) == "Done tasks", "The title reads Done tasks.")
        try assert(js("done-archive-search")?.placeholder == "Search tasks and conversations", "The search has its placeholder.")
        try assert(js("done-archive-list")?.value == "5 tasks loaded", "The JavaScript list is valued 5 tasks loaded.")
        try assert(native("native-done-archive-list")?.value == "5 tasks loaded", "The native list is valued 5 tasks loaded.")
        try assert(js("done-archive-pr-link-\(ids[0])-227")?.value == "merged", "A PR link's value is its PR's state.")
        try assert(native("native-done-archive-pr-link-\(ids[0])-227")?.value == "merged", "The native PR link is valued merged.")
        for (id, title) in zip(ids, titles) {
            try assert(shows(jsSide, "done-archive-task-\(id)", title), "The JavaScript row shows \(title).")
            try assert(shows(nativeSide, "native-done-archive-task-\(id)", title), "The native row shows \(title).")
        }
        try assert(shows(jsSide, "done-archive-task-\(ids[0])", "10 November 2026"), "A row shows its task's date.")
        try assert(shows(nativeSide, "native-done-archive-task-\(ids[0])", "10 November 2026"), "The native row shows its date.")
        try assert(js("done-archive-create-pr-\(ids[3])")?.enabled == false, "The busy PR button is disabled.")
        try assert(native("native-done-archive-create-pr-\(ids[3])")?.enabled == false, "The native busy PR button is disabled.")
        try assert(js("done-archive-create-pr-\(ids[4])") == nil, "A task without repositories has no pull request actions.")
        try assert(js("clear-archive-search-button") == nil, "An empty search has no clear button.")
        try waitUntil(timeout: .seconds(5), "The JavaScript list's end is in view, so onEndReached ran.") { pluginText(js("js-end-reached")) == "End reached" }
        try waitUntil(timeout: .seconds(5), "The native list's end is in view too.") { pluginText(native("native-end-reached")) == "End reached" }
        try attach("Done archive: JavaScript above native")

        // Searching narrows the rows; clearing brings them back.
        try press(jsSide, "done-archive-search")
        try type("release")
        try waitUntil(timeout: .seconds(5), "Typing runs onChange.") { pluginText(js("js-last-action")) == "Last: search release" }
        try waitUntil(timeout: .seconds(5), "The search narrows the rows.") {
            js("done-archive-task-\(ids[0])") == nil && js("done-archive-task-\(ids[4])") != nil
        }
        try assert(native("native-done-archive-task-\(ids[0])") != nil, "The native archive keeps its own search.")
        try assert(js("clear-archive-search-button") != nil, "A search shows the clear button.")
        try attach("Done archive: search narrows the JavaScript rows")
        try press(jsSide, "clear-archive-search-button")
        try waitUntil(timeout: .seconds(5), "Clear brings every row back.") {
            js("done-archive-task-\(ids[0])") != nil && (js("done-archive-search")?.text ?? "").isEmpty
        }
        try press(jsSide, "done-archive-search")
        try type("nothing-matches")
        _ = try waitInside(jsSide, "done-archive-empty-state", timeout: .seconds(5))
        try assert(pluginText(js("done-archive-empty-state")) == "No matching tasks", "The empty state reads No matching tasks.")
        try assert(js("done-archive-list") == nil, "No list while nothing matches.")
        try attach("Done archive: no matching tasks")
        try press(jsSide, "clear-archive-search-button")
        _ = try waitInside(jsSide, "done-archive-list", timeout: .seconds(5))

        // Each control runs its own side's handler.
        try press(jsSide, "done-archive-create-pr-\(ids[1])")
        try waitUntil(timeout: .seconds(5), "A PR button runs its handler with its task.") { pluginText(js("js-last-action")) == "Last: create pr \(titles[1])" }
        try press(jsSide, "done-archive-task-\(ids[0])")
        try waitUntil(timeout: .seconds(5), "A row runs open with its task.") { pluginText(js("js-last-action")) == "Last: open \(titles[0])" }
        try waitUntil(timeout: .seconds(5), "Opening a task slides the panel away.") { js("done-archive-panel") == nil }
        try assert(native("native-done-archive-panel") != nil, "The native archive stays open.")
        try attach("Done archive: JavaScript panel closed after opening a task")
        try press(jsSide, "done-archive-button")
        _ = try waitInside(jsSide, "done-archive-panel", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The archive button opens it again.") { pluginText(js("js-last-action")) == "Last: toggle open" }
        try press(jsSide, "close-done-archive-button")
        try waitUntil(timeout: .seconds(5), "The close button closes it.") {
            js("done-archive-panel") == nil && pluginText(js("js-last-action")) == "Last: close"
        }
        try assert(pluginText(native("native-last-action")) == "Last: none", "The native archive keeps its own state.")
    }

    // case-contract: test_plugin_token_stats_renders_from_atoms_like_native | The Plugin Catalog's Token Stats page shows the Token Stats modal composed in JavaScript from atoms above the native SwiftUI modal the board presents, built from the same atoms and sample data, each opened by the task item's token counter (the same overhanging Button atom, labelled with its description and hinted Open Token Stats). Both show the title and the task's title, the View raw input… button, a section bar of Overview, Wasters, Tools & MCP and Overhead with Overview selected, the call headlines (Final transcript size, Total sent (incl. subagents), Excluding cache reads (incl. subagents)), the main-agent and subagent split, the call and output lines, the total, the four buckets, the context compaction and resume cache miss lines, the per-tool rollup and the per-turn rows, each at the same size in both, and the JavaScript tree uses only atoms (Panel, Stack, Text, Label, Button, Spacer, ChoiceBar, Divider, Scroll, Meter) with the board modal's identifiers. Choosing Wasters in the JavaScript section bar runs onChange with its value (Last: section wasters) and shows the largest items, each with a 72-point share bar, its kind, the removed-by-compaction flag, its request count and a small Show button, then the repeated result and the cache miss, while the native modal stays on Overview until its own bar moves it, after which both show the same rows at the same size. Show runs its JavaScript handler with the item's raw input target (Last: raw input claude #14) and View raw input… with the final transcript (Last: raw input final transcript), without re-rendering any row. Tools & MCP lists each tool's bar, calls and total and the MCP server, and Overhead lists what every request carries and each agent. The overview scrolls within at most 320 points and each map section within a fixed 420. Done closes the JavaScript modal (Last: done) and leaves the native one open, and the counter opens it again (Last: open). The section bar raises no onPress, so pressing it is refused as invalid_argument.
    func test_plugin_token_stats_renders_from_atoms_like_native() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try openCatalogComposite("plugin-catalog-token-stats")
        let jsSide = "plugin-catalog-js-token-stats", nativeSide = "plugin-catalog-native-token-stats"
        _ = try waitFor(jsSide)
        _ = try waitFor(nativeSide)
        try assert(try query("plugin-error") == nil, "The JavaScript modal renders without errors.")

        func js(_ id: String) -> AccessibleElement? { inside(jsSide, id) }
        func native(_ id: String) -> AccessibleElement? { inside(nativeSide, id) }
        func same(_ suffix: String) throws { try assertSameSize(jsSide, "token-stats\(suffix)", nativeSide, "native-token-stats\(suffix)") }
        func reveal(_ side: String, _ id: String) throws -> AccessibleElement { try revealInCatalog(side, id) }
        let lastAction = "js-last-action"

        // The task item's token counter opens the modal: the same Button atom as on the card.
        try assertSameSize(jsSide, "token-stats-counter", nativeSide, "native-token-stats-counter")
        let jsCounter = try waitInside(jsSide, "token-stats-counter"), nativeCounter = try waitInside(nativeSide, "native-token-stats-counter")
        try assert(jsCounter.name == "3.7K tokens sent · 8 calls · 650 final transcript", "The counter is labelled with its description: \(jsCounter.name)")
        try assert(jsCounter.name == nativeCounter.name, "Both counters carry the same label.")
        try assert(jsCounter.height >= 20, "The counter's hit area is taller than its small text: \(jsCounter.height)")
        try assertHoverEmphasis(for: "token-stats-counter")

        // The catalog frames each modal in a Panel; the frame carries the modal's size.
        for suffix in ["-modal", "-title", "-task-title", "-raw-input-button", "-sections", "-section-overview", "-section-wasters", "-section-tools",
                       "-section-overhead", "-final-transcript", "-total-sent", "-excluding-cache", "-excluding-cache-split", "-total-calls",
                       "-output", "-total", "-compaction-0", "-resume-cache-miss-0", "-overview", "-tool-Bash", "-tool-Read", "-turn-turn-1", "-turn-turn-2"] {
            try same(suffix)
        }
        try assertSameSize(jsSide, "close-token-stats-button", nativeSide, "close-native-token-stats-button")
        for (suffix, text) in [("-title", "Token stats"), ("-task-title", "Refactor the login flow"), ("-final-transcript", "650"), ("-total-sent", "3,680"),
                               ("-excluding-cache", "1,710"), ("-excluding-cache-split", "Excluding cache reads: 720 main agent · 990 subagents"),
                               ("-total-calls", "8 model calls · 4 main, 4 across 2 subagents"), ("-output", "Output 170"), ("-total", "3,200"),
                               ("-compaction-0", "Requested with /compact · 2,900 → 900 tokens"),
                               ("-resume-cache-miss-0", "Resume cache miss · Cache read 0 tokens · cache rewritten with 390 tokens")] {
            try assert(pluginText(js("token-stats\(suffix)")) == text, "token-stats\(suffix) reads \(text): \(pluginText(js("token-stats\(suffix)")))")
            try assert(pluginText(native("native-token-stats\(suffix)")) == text, "native-token-stats\(suffix) reads \(text).")
        }
        try assert(js("token-stats-section-overview")?.selected == true, "Token Stats opens on its Overview section.")
        try assert(js("token-stats-section-wasters")?.selected == false, "Wasters starts unselected.")
        try assert(js("token-stats-raw-input-button")?.enabled == true, "The sample has a token map, so its raw input opens.")
        let jsModal = try waitInside(jsSide, "token-stats-modal"), nativeModal = try waitInside(nativeSide, "native-token-stats-modal")
        try assert(jsModal.bottom <= nativeModal.top, "The JavaScript modal sits above the native one.")
        try assert(abs(jsModal.width - 720) <= 1, "The modal is 720 points wide, as on the board: \(jsModal.width)")
        for overview in [js("token-stats-overview"), native("native-token-stats-overview")] {
            let height = overview?.height ?? 0
            try assert(height > 80, "The overview's rollups show in its scroll view: \(height)")
            try assert(height <= 321, "The overview scrolls within at most 320 points: \(height)")
        }
        try attach("Token Stats: JavaScript above native, both on Overview")

        // Each side keeps its own section; the ChoiceBar is controlled.
        try click(reveal(jsSide, "token-stats-section-wasters"))
        _ = try waitInside(jsSide, "token-stats-waster-0", timeout: .seconds(5))
        try assert(js("token-stats-total") == nil, "Wasters replaces the overview.")
        try waitUntil(timeout: .seconds(5), "The section bar ran onChange with its value.") { pluginText(js(lastAction)) == "Last: section wasters" }
        try waitUntil(timeout: .seconds(5), "Wasters is selected instead of Overview.") {
            js("token-stats-section-wasters")?.selected == true && js("token-stats-section-overview")?.selected == false
        }
        try assert(native("native-token-stats-total") != nil, "The native modal stays on Overview.")
        try assert(native("native-token-stats-section-overview")?.selected == true, "The native bar stays on Overview.")
        try assert(pluginText(js("token-stats-waster-0-label")) == "fixturelogs/query_logs", "The largest item's label.")
        try assert(pluginText(js("token-stats-waster-0-removed")) == "removed by compaction", "The largest item is flagged removed.")
        try assert(pluginText(js("token-stats-waster-0-requests")) == "×63", "The largest item's request count.")
        try assert(pluginText(js("token-stats-waster-0-tokens")) == "18,000", "The largest item's tokens.")
        try assert(js("token-stats-waster-1-removed") == nil, "An item still in the final transcript isn't flagged.")
        try assert(pluginText(js("token-stats-duplicate-0-copies")) == "2 copies of 2,400", "The repeated result's copies.")
        try assert(pluginText(js("token-stats-cache-miss-0-request")) == "Request 34", "The cache miss's request.")
        try attach("Token Stats: JavaScript on Wasters, native still on Overview")
        try click(reveal(nativeSide, "native-token-stats-section-wasters"))
        _ = try waitInside(nativeSide, "native-token-stats-waster-0", timeout: .seconds(5))
        for map in [js("token-stats-map"), native("native-token-stats-map")] {
            try assert(abs((map?.height ?? 0) - 420) <= 1, "Each map section scrolls within a fixed 420 points: \(map?.height ?? 0)")
        }
        for suffix in ["-map", "-waster-0", "-waster-1", "-waster-2", "-waster-0-label", "-waster-0-removed", "-waster-0-requests", "-waster-0-tokens",
                       "-waster-0-show", "-duplicate-0", "-cache-miss-0"] {
            try same(suffix)
        }
        try attach("Token Stats: both on Wasters")

        // Show and View raw input… run their JavaScript handlers with their targets.
        try click(reveal(jsSide, "token-stats-waster-0-show"))
        try waitUntil(timeout: .seconds(5), "Show passes the item's raw input target.") { pluginText(js(lastAction)) == "Last: raw input claude #14" }
        try waitUntil(timeout: .seconds(5), "Show changed only the readout: \(pluginText(js("plugin-last-commit")))") {
            pluginText(js("plugin-last-commit")).hasPrefix("Commit 3: text → node ")
        }
        try click(reveal(jsSide, "token-stats-raw-input-button"))
        try waitUntil(timeout: .seconds(5), "View raw input… opens the final transcript.") { pluginText(js(lastAction)) == "Last: raw input final transcript" }

        try click(reveal(jsSide, "token-stats-section-tools"))
        _ = try waitInside(jsSide, "token-stats-measured-tool-Bash", timeout: .seconds(5))
        try click(reveal(nativeSide, "native-token-stats-section-tools"))
        for suffix in ["-measured-tool-fixturelogs/query_logs", "-measured-tool-Read", "-measured-tool-Bash", "-measured-tool-Read-calls", "-server-fixturelogs"] {
            try same(suffix)
        }
        try assert(pluginText(js("token-stats-measured-tool-fixturelogs/query_logs-total")) == "18,000", "The MCP tool's total.")
        try assert(pluginText(js("token-stats-server-fixturelogs-detail")) == "2 tools · 1 calls · definitions 1,200", "The MCP server's detail.")
        _ = try reveal(jsSide, "token-stats-section-tools")
        try attach("Token Stats: Tools & MCP")

        try click(reveal(jsSide, "token-stats-section-overhead"))
        _ = try waitInside(jsSide, "token-stats-overhead-0", timeout: .seconds(5))
        try click(reveal(nativeSide, "native-token-stats-section-overhead"))
        for suffix in ["-overhead-0", "-overhead-1", "-overhead-2", "-agent-claude", "-agent-claude/fxw"] {
            try same(suffix)
        }
        try assert(pluginText(js("token-stats-overhead-0-requests")) == "× every request", "Overhead rides on every request.")
        try assert(pluginText(js("token-stats-agent-claude/fxw-sent")) == "31,200", "The subagent's sent tokens.")
        _ = try reveal(jsSide, "token-stats-section-overhead")
        try attach("Token Stats: Overhead and agents")

        // Done closes the JavaScript modal; the counter opens it again.
        try click(reveal(jsSide, "close-token-stats-button"))
        try waitUntil(timeout: .seconds(5), "Done closed the JavaScript modal.") { js("token-stats-modal") == nil }
        try waitUntil(timeout: .seconds(5), "Done ran its handler.") { pluginText(js(lastAction)) == "Last: done" }
        try assert(native("native-token-stats-modal") != nil, "The native modal stays open.")
        try attach("Token Stats: JavaScript modal closed by Done, native open")
        try click(reveal(jsSide, "token-stats-counter"))
        _ = try waitInside(jsSide, "token-stats-modal", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The counter opened the modal again.") { pluginText(js(lastAction)) == "Last: open" }
        try assert(pluginText(native("native-last-action")) == "Last: section overhead", "The native modal keeps its own state.")
        try attach("Token Stats: the counter reopened the JavaScript modal")
    }

    // case-contract: test_plugin_add_mode_toggles_and_shows_placeholders | Add Plugin mode is off by default; the Plugins menu's Add Plugin Mode item and `plugin mode --on` turn it on, `plugin mode` reports the saved state to a fresh CLI process, `--off` turns it off, and any other option is refused as invalid_argument. While it is on, a bar across the top of the window explains the mode and its Close button turns it off; the board's sidebar shows a labeled Add here button below Scheduled Tasks and each task card's bottom row shows an Add here icon (on a Backlog card in a repository, on a row of its own below the time with the mode pill, which returns to the time row once the mode is off), which Close removes; an open task shows its sidebar expanded even when the sidebar was collapsed, with a labeled Add here button as the sidebar's first section, above Changes, an Add here icon before the sidebar's Skills and Terminal buttons and an Add here icon at the start of the composer's toolbar, which has no Skills button in a task; and the standalone chat shows only the composer's Add here icon. Turning the mode off from the CLI removes every placeholder live and returns the sidebar to its saved collapsed state.
    func test_plugin_add_mode_toggles_and_shows_placeholders() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["task", "create", "--title", "Plugin mode task", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path])
        // In a repository, so its Backlog card shows the mode pill, which goes on the time row while the mode is off.
        try cli(["task", "create", "--title", "Repository card in add mode", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path])
        let scheduled = try waitFor("plugin-entry-scheduled-tasks", timeout: .seconds(15))
        try assert(try !pluginMode(), "Add Plugin mode starts off.")
        try assert(try query("plugin-mode-banner") == nil, "No bar shows while the mode is off.")
        try assert(try query("plugin-add-here-mainSidebar") == nil, "No placeholder shows while the mode is off.")

        try clickPluginsMenuItem("Add Plugin Mode")
        _ = try waitFor("plugin-mode-banner", timeout: .seconds(10))
        try assert(pluginText(try waitFor("plugin-mode-banner-text")).contains("Add here"), "The bar explains the mode.")
        try waitUntil(timeout: .seconds(5), "The menu item turns the mode on for the CLI too.") { try pluginMode() }
        let boardPlaceholder = try waitForStableFrame("plugin-add-here-mainSidebar")
        let scheduledNow = try waitForStableFrame("plugin-entry-scheduled-tasks")
        _ = scheduled
        try assert(boardPlaceholder.name == "Add here", "The sidebar placeholder is labelled Add here: \(boardPlaceholder.name)")
        try assert(boardPlaceholder.width > 120, "The sidebar placeholder is a labeled button as wide as the sidebar.")
        try assert(boardPlaceholder.top >= scheduledNow.bottom - 1, "The placeholder sits below Scheduled Tasks.")
        try assert(abs(boardPlaceholder.left - scheduledNow.left) < 2, "The placeholder lines up with Scheduled Tasks.")
        let modeTaskID = try taskID(named: "Plugin mode task")
        var cardPlaceholder: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "Each task card's bottom row shows its placeholder.") {
            cardPlaceholder = try queryInside("task-card-plugins-\(modeTaskID)", id: "plugin-add-here-taskItem").first
            return cardPlaceholder != nil
        }
        try assert(cardPlaceholder?.name == "Add here", "The card placeholder is labelled Add here.")
        try assert((cardPlaceholder?.width ?? 99) < 40, "The task card placeholder is only an icon.")
        // On a Backlog card in a repository, the placeholder and the mode pill keep a row of their own below the time.
        let repoTaskID = try taskID(named: "Repository card in add mode")
        let repoRowID = "task-card-plugins-\(repoTaskID)", repoTimeID = "task-created-time-\(repoTaskID)", repoPillID = "task-pr-mode-\(repoTaskID)"
        var repoPlaceholder: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The repository card shows its placeholder.") {
            repoPlaceholder = try queryInside(repoRowID, id: "plugin-add-here-taskItem").first
            return repoPlaceholder != nil
        }
        let repoTime = try waitFor(repoTimeID)
        let repoPill = try unwrap(try queryInside(repoRowID, id: repoPillID).first, "the repository card's pill")
        let placedHolder = try unwrap(repoPlaceholder, "the card placeholder")
        try assert(placedHolder.top >= repoTime.bottom, "On a Backlog card the placeholder keeps a row of its own below the time: placeholder \(placedHolder.bounds), time \(repoTime.bounds)")
        try assert(repoPill.top >= repoTime.bottom, "In Add Plugin mode the Backlog card's pill stays on the placeholder's row, below the time: pill \(repoPill.bounds), time \(repoTime.bounds)")
        try attach("Add Plugin mode on the board: the bar and the sidebar's Add here")
        try attach("Add Plugin mode: the task card's Add here", elementID: "task-card-\(modeTaskID)")

        try click(waitForStableFrame("plugin-mode-close"))
        try waitUntil(timeout: .seconds(10), "The bar's Close turns the mode off.") { try !self.pluginMode() }
        try waitForAbsence("plugin-mode-banner")
        try waitForAbsence("plugin-add-here-mainSidebar")
        try waitForAbsence("plugin-add-here-taskItem")
        try assert(try !pluginMode(), "Close turns the mode off.")
        // Back on the time row, the pill shows only while the pointer is over its card.
        try hover(waitFor("task-card-\(repoTaskID)"))
        try waitUntil(timeout: .seconds(5), "Out of the mode, the repository card's pill returns to its time row.") {
            guard let pill = try self.query(repoPillID), let time = try self.query(repoTimeID) else { return false }
            return abs(pill.midY - time.midY) < 6
        }

        // A collapsed task sidebar shows expanded while the mode is on, without changing the saved state.
        try openTask(named: "Plugin mode task")
        try click(waitFor("hide-task-sidebar-button", timeout: .seconds(10)))
        _ = try waitFor("task-sidebar-collapsed", timeout: .seconds(5))
        try cli(["plugin", "mode", "--on"])
        _ = try waitFor("task-sidebar", timeout: .seconds(10))
        try assert(try query("task-sidebar-collapsed") == nil, "Add Plugin mode shows the sidebar expanded.")
        let ids = ["plugin-add-here-conversationSidebar", "plugin-add-here-conversationToolbar", "plugin-add-here-composerActions"]
        for id in ids {
            let placeholder = try waitFor(id, timeout: .seconds(10))
            try assert(placeholder.name == "Add here", "\(id) is labelled Add here: \(placeholder.name)")
        }
        let sidebarPlaceholder = try waitForStableFrame(ids[0]), toolbarPlaceholder = try waitForStableFrame(ids[1]), composerPlaceholder = try waitForStableFrame(ids[2])
        try assert(sidebarPlaceholder.width > 120, "The sidebar placeholder is a labeled button.")
        try assert(toolbarPlaceholder.width < 40, "The toolbar placeholder is only an icon.")
        try assert(composerPlaceholder.width < 40, "The composer placeholder is only an icon.")
        try assert(try query("plugin-mode-banner") != nil, "The bar shows in the task too.")
        let terminal = try waitFor("toggle-terminal-button")
        try assert(toolbarPlaceholder.right <= terminal.left + 1, "The toolbar placeholder sits beside the Terminal button.")
        try assert(toolbarPlaceholder.right <= (try waitFor("open-skills-button")).left + 1, "It sits before the Skills button too.")
        try assert(abs(toolbarPlaceholder.midY - terminal.midY) < 4, "It shares the Terminal button's row.")
        // A task keeps its Skills button in the sidebar, so the composer's toolbar puts the
        // placeholder right after its attach button.
        let planButton = try waitFor("conversation-plan-button")
        try assert(try waitFor("composer-attach-button").right <= composerPlaceholder.left + 1, "The composer placeholder follows the attach button.")
        try assert(composerPlaceholder.right <= planButton.left + 1, "The composer placeholder sits before the Plan button.")
        try assert(abs(composerPlaceholder.midY - planButton.midY) < 4, "It shares the Plan button's row.")
        try assert(sidebarPlaceholder.top > (try waitFor("hide-task-sidebar-button")).bottom, "The sidebar placeholder is a section below the header.")
        try assert(sidebarPlaceholder.bottom < terminal.top, "It sits above the command row.")
        let changesTitle = try waitFor("workspace-changes-title", timeout: .seconds(5))
        try assert(sidebarPlaceholder.bottom <= changesTitle.top + 1, "The sidebar placeholder is the first section, above Changes.")
        try attach("Add Plugin mode in a task: sidebar, toolbar and composer placeholders")

        try cli(["plugin", "mode", "--off"])
        for id in ids { try waitForAbsence(id, timeout: .seconds(10)) }
        _ = try waitFor("task-sidebar-collapsed", timeout: .seconds(5))
        try assert(try query("plugin-mode-banner") == nil, "The bar goes away.")
        try attach("Add Plugin mode off: the sidebar collapsed again")
        try click(waitFor("show-task-sidebar-button"))
        _ = try waitFor("task-sidebar", timeout: .seconds(5))

        // The standalone chat has only the composer's placement.
        try backToBoardIfNeeded()
        try cli(["plugin", "mode", "--on"])
        _ = try waitFor("plugin-mode-banner", timeout: .seconds(10))
        try click(waitForStableFrame("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The chat's composer shows its placeholder.") {
            try !queryInside("chat-sidebar", id: "plugin-add-here-composerActions").isEmpty
        }
        try assert(try queryInside("chat-sidebar", id: "plugin-add-here-conversationSidebar").isEmpty, "The chat has no task sidebar.")
        try assert(try queryInside("chat-sidebar", id: "plugin-add-here-conversationToolbar").isEmpty, "The chat has no task toolbar.")
        try attach("Add Plugin mode in the standalone chat: only the composer's Add here")
        try cli(["plugin", "mode", "--off"])
        try waitUntil(timeout: .seconds(10), "Leaving the mode removes the chat's placeholder.") {
            try queryInside("chat-sidebar", id: "plugin-add-here-composerActions").isEmpty
        }
    }

    // case-contract: test_plugin_enable_disable_and_builtins | `plugin list` reports the built-in Changes plugin first (builtIn, valid and enabled, at the conversation sidebar with the inline presentation), then the task card's built-in Pull request mode and Pull requests plugins (inline at the taskItem placement), the board sidebar's built-in Agents info (a section at the mainSidebarBottom placement) and its built-in Scheduled Tasks (a popover at the mainSidebar placement), and the composer's built-in Built-in Commands (headless at the composerActions placement, with its / commands), before the installed plugins. A built-in can't be deleted, edited or rendered headlessly (invalid_argument), and an installed folder with a built-in's id is invalid. An inline plugin is valid only at the conversation sidebar or on the task card. `plugin disable --id` and `plugin enable --id` work on built-in and installed plugins, bump the plugins revision and persist across fresh CLI reads. A `plugin refresh` with nothing changed still bumps the revision and lists identical plugins, and in the window it leaves an open plugin submenu open. A disabled plugin is listed with enabled false, is not run when plugins are refreshed, and `plugin render` refuses it as unavailable until it is enabled again. An unknown id is not_found, a malformed or missing one invalid_argument, and a deleted plugin installed again starts enabled with no saved state. An inline conversation sidebar plugin receives `workspace` (its revision and the open diff) and `sidebar` (whether it is on the rail) props, and its Playhouse.ui.refreshWorkspace and openDiff calls are recorded headlessly, while the board's sidebar refuses them as unavailable. In the window, the Plugins menu has a Built-in Plugins section whose Changes submenu offers Disable but no Edit or Delete, and which labels Built-in Commands Headless (slash commands only), its submenu also offering Disable but no Edit or Delete. Disabling Changes removes the task sidebar's Changes section and labels it Disabled, and enabling it brings the section back. An installed plugin's submenu offers Disable beside Edit and Delete, and disabling it removes its button until it is enabled again. An installed inline plugin renders in place in the task sidebar with no entry button: its refreshWorkspace raises the workspace revision, its openDiff opens the window's diff view for a real change and the open diff reaches its props, and on the hidden sidebar's rail it reads that it is on the rail. Each plugin keeps its own saved values: `plugin state --id` reads them and `plugin state --id --key --value <json>` stores one (null removes it) and bumps the plugins revision; `plugin list` reports each plugin's `state`, which an installed plugin gets as `props.state` and stores with Playhouse.setState (recorded headlessly), and the built-in Changes keeps its state the same way. An unknown id is not_found, and an empty key, a missing value or a value that is not JSON is invalid_argument without bumping the revision. A fresh daemon reads the disabled ids and saved states back from settings, and authoring an inline plugin outside the conversation sidebar or the task card is invalid_argument. In the window, the inline plugin's Playhouse.setState comes back as its props.state, and collapsing the Changes section saves its collapsed state as its plugin state. After a relaunch a disabled Changes stays hidden and labeled Disabled while the plugin keeps its saved state, and enabled again, Changes comes back collapsed. An open page plugin receives its newly saved state, and disabling a plugin closes its open surface. A board page can toggle the native chat beside its content with Playhouse.ui.toggleChat, while a conversation sidebar or a board popover cannot (unavailable). The chat survives state updates and closes with the page, which reopens without it. The native chat offers New chat and a History menu listing its chats that shows the chosen one. A Card can supply dragText for a drop into the unsent draft. A page with one full-height root owns its scroll areas, and both inputs stay inside the window beside a long list.
    func test_plugin_enable_disable_and_builtins() throws {
        func listed() throws -> [String: [String: Any]] {
            let plugins = try unwrap((try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
            return Dictionary(plugins.compactMap { plugin in (plugin["id"] as? String).map { ($0, plugin) } }, uniquingKeysWith: { first, _ in first })
        }
        func listedAfterRefresh() throws -> [String: [String: Any]] {
            let plugins = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
            return Dictionary(plugins.compactMap { plugin in (plugin["id"] as? String).map { ($0, plugin) } }, uniquingKeysWith: { first, _ in first })
        }
        func text(_ id: String) -> String { pluginText((try? query(id)) ?? nil) }
        func assertText(_ id: String, equals expected: String) throws {
            try waitUntil(timeout: .seconds(5), "Unexpected text for \(id): \(text(id))") {
                let element = try query(id)
                return element?.label == expected || element?.value == expected || element?.name == expected
            }
        }
        let initial = try unwrap((try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        try assert(initial.map { $0["id"] as? String } == ["changes", "pull-request-mode", "pull-requests", "agents-info", "scheduled-tasks", "built-in-commands"],
                   "Only the built-ins are listed before any plugin is installed.")
        try assert(initial[4]["name"] as? String == "Scheduled Tasks" && initial[4]["placement"] as? String == "mainSidebar"
                   && initial[4]["presentation"] as? String == "popover" && initial[4]["builtIn"] as? Bool == true, "The board sidebar's Scheduled Tasks popover.")
        try assert(initial[3]["placement"] as? String == "mainSidebarBottom" && initial[3]["presentation"] as? String == "section"
                   && initial[3]["builtIn"] as? Bool == true, "Agents info is a section at the board sidebar's bottom.")
        for cardPlugin in initial[1..<3] {
            try assert(cardPlugin["placement"] as? String == "taskItem" && cardPlugin["presentation"] as? String == "inline"
                       && cardPlugin["builtIn"] as? Bool == true && cardPlugin["valid"] as? Bool == true, "\(cardPlugin)")
        }
        let changes = try unwrap(initial.first)
        try assert(changes["builtIn"] as? Bool == true && changes["enabled"] as? Bool == true && changes["valid"] as? Bool == true
                   && changes["placement"] as? String == "conversationSidebar" && changes["presentation"] as? String == "inline", "Changes is the built-in inline sidebar plugin.")

        // A task whose root has one real change.
        let repository = runDirectory.appendingPathComponent("inline-plugin-changes", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try "Baseline.\n".write(to: repository.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try runGit(repository, "init", "--initial-branch=main")
        try runGit(repository, "config", "user.name", "Playhouse UI Test")
        try runGit(repository, "config", "user.email", "playhouse-ui-test@example.invalid")
        try runGit(repository, "add", "notes.txt")
        try runGit(repository, "commit", "-m", "Baseline")
        try "Edited by the fixture.\n".write(to: repository.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try cli(["task", "create", "--title", "Inline plugin task", "--prompt", Self.fixtureTaskPrompt, "--root", repository.path])

        let hello = #"Playhouse.render(h(Text, { testID: "hello" }, "Hello"));"#
        let savedPage = #"function Saved() { var props = Playhouse.useProps(); return h(Stack, { fillHeight: true }, h(Card, { testID: "drag-card", label: "Task reference", dragText: "Task 41", onPress: function () {} }, h(Text, null, "Task reference")), h(Text, { testID: "page-state" }, "page saved " + ((props.state || {}).clicks || 0)), h(Button, { testID: "page-toggle", onPress: function () { return Playhouse.ui.toggleChat(); } }, h(Text, null, "Toggle chat")), h(Scroll, { fillHeight: true, testID: "page-list" }, Array.from({length: 100}, function (_, i) { return h(Text, {key: i, testID: "entry-" + i}, "Entry " + i); })), h(TextField, {testID: "page-draft", text: "", placeholder: "Message", onChange: function () {} })); } Playhouse.render(h(Saved));"#
        try writeInstalledPlugin("hello-board", source: savedPage, placement: "mainSidebar", presentation: "page", name: "Hello Board", icon: "hand.wave")
        try writeInstalledPlugin("workspace-probe", source: Self.pluginWorkspaceSource, placement: "conversationSidebar", presentation: "inline", name: "Workspace Probe", icon: "eye")
        try writeInstalledPlugin("inline-composer", source: hello, placement: "composerActions", presentation: "inline")
        try writeInstalledPlugin("card-badge", source: hello, placement: "taskItem", presentation: "inline")
        try launchApp(defaultParent: fixture.parent.path)
        let refreshed = try listedAfterRefresh()
        try assert(refreshed["workspace-probe"]?["valid"] as? Bool == true, "\(refreshed)")
        try assert(refreshed["card-badge"]?["valid"] as? Bool == true, "An inline plugin is valid on the task card too.")
        try assert(refreshed["inline-composer"]?["valid"] as? Bool == false, "An inline plugin is valid only at the conversation sidebar.")
        try assert((refreshed["inline-composer"]?["errors"] as? [String] ?? []).contains { $0.contains("only in the conversation sidebar") }, "Its error names the rule.")

        // An installed inline plugin renders in place beside the built-in Changes section.
        try openTask(named: "Inline plugin task")
        _ = try waitFor("workspace-changes-title", timeout: .seconds(10))
        _ = try waitFor("workspace-change-unviewed-notes.txt", timeout: .seconds(10))
        _ = try waitFor("plugin-surface-workspace-probe", timeout: .seconds(10))
        try assert(try query("plugin-entry-workspace-probe") == nil, "An inline plugin has no entry button.")
        try assert(try queryInside("plugin-surface-workspace-probe", id: "plugin-surface-title").isEmpty, "An inline plugin has no surface header.")
        try assert(text("probe-rail") == "expanded", "The plugin reads that the sidebar is expanded.")
        try assert(text("probe-open") == "no diff", "No diff is open yet.")
        let revisionText = text("probe-revision")
        let startRevision = try unwrap(Int(revisionText.replacingOccurrences(of: "revision ", with: "")), revisionText)
        try click(waitFor("probe-refresh"))
        try waitUntil(timeout: .seconds(10), "refreshWorkspace answers.") { text("probe-status") == "refresh: ok" }
        try waitUntil(timeout: .seconds(10), "refreshWorkspace raises the workspace revision: \(text("probe-revision"))") {
            (Int(text("probe-revision").replacingOccurrences(of: "revision ", with: "")) ?? 0) > startRevision
        }
        try attach("An installed inline plugin below the built-in Changes section")
        // A plugin's saved values come back as props.state.
        try assertText("probe-state", equals: "saved 0")
        try click(waitFor("probe-chat"))
        try waitUntil(timeout: .seconds(10), "The sidebar cannot open chat.") { text("probe-status") == "chat: unavailable" }
        try click(waitFor("probe-save"))
        try waitUntil(timeout: .seconds(10), "Playhouse.setState comes back as props.state.") { text("probe-state") == "saved 1" }
        try assert(text("probe-status") == "save: ok", "Saving answers ok.")
        let probeState = try unwrap(try runCLI(["plugin", "state", "--id", "workspace-probe"])["result"] as? [String: Any])
        try assert(probeState["state"] as? [String: Int] == ["clicks": 1], "The saved state is stored.")
        try assert(probeState["enabled"] as? Bool == true, "Reading a plugin's state also says whether it is enabled.")
        // Changes keeps whether its section is collapsed in its plugin state.
        try assertText("toggle-workspace-changes-section-button", equals: "Expanded")
        try click(waitFor("toggle-workspace-changes-section-button"))
        try waitForAbsence("workspace-change-unviewed-notes.txt", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Changes saves its collapsed state as its plugin state.") {
            ((try? listed())?["changes"]?["state"] as? [String: Bool]) == ["collapsed": true]
        }
        try click(waitFor("probe-open-diff"))
        _ = try waitFor("workspace-diff-overlay", timeout: .seconds(10))
        try assertText("workspace-diff-title", equals: "notes.txt")
        try waitUntil(timeout: .seconds(10), "The open diff reaches the plugin's props.") { text("probe-open") == "open notes.txt" }
        try assert(text("probe-status") == "openDiff: ok", "openDiff answers ok.")
        try attach("An inline plugin's openDiff opens the diff view")
        try keys("Escape")
        try waitForAbsence("workspace-diff-overlay", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Closing the diff reaches the plugin.") { text("probe-open") == "no diff" }
        try click(waitFor("hide-task-sidebar-button"))
        _ = try waitFor("task-sidebar-collapsed", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "On the hidden sidebar's rail the plugin reads that it is on the rail.") { text("probe-rail") == "rail" }
        try click(waitFor("show-task-sidebar-button"))
        _ = try waitFor("workspace-changes-title", timeout: .seconds(10))
        try assertText("toggle-workspace-changes-section-button", equals: "Collapsed")
        try click(waitFor("toggle-workspace-changes-section-button"))
        _ = try waitFor("workspace-change-unviewed-notes.txt", timeout: .seconds(10))

        // The Plugins menu: a built-in offers only Disable.
        try openPluginsMenu()
        _ = try pluginsMenuRow("Built-in Plugins")
        // A headless built-in has no placement surface: its row says so.
        try click(pluginsMenuRow("Built-in Commands — Headless (slash commands only)"))
        _ = try pluginsMenuRow("Disable")
        try assert(!pluginsMenuOffers("Delete…") && !pluginsMenuOffers("Edit…"), "A built-in can't be deleted or edited.")
        try attach("The Plugins menu labels Built-in Commands headless")
        let disableChanges = try openPluginSubmenu("Changes — Conversation sidebar", showing: "Disable")
        try assert(!pluginsMenuOffers("Delete…") && !pluginsMenuOffers("Edit…"), "A built-in can't be deleted or edited.")
        try attach("The Built-in Plugins section offers Disable for Changes")
        try click(disableChanges)
        try waitForAbsence("workspace-changes-title", timeout: .seconds(10))
        try assert(try query("plugin-surface-workspace-probe") != nil, "Other inline plugins stay.")
        try assert(try listed()["changes"]?["enabled"] as? Bool == false, "The disabled state is stored.")
        try openPluginsMenu()
        _ = try pluginsMenuRow("Changes — Conversation sidebar (Disabled)")
        try attach("A disabled built-in is labeled in the Plugins menu and its section is gone")
        try keys("Escape")
        try clickInstalledPluginAction("Enable", pluginRow: "Changes — Conversation sidebar (Disabled)")
        _ = try waitFor("workspace-changes-title", timeout: .seconds(10))
        _ = try waitFor("workspace-change-unviewed-notes.txt", timeout: .seconds(10))
        try assert(try listed()["changes"]?["enabled"] as? Bool == true, "The enabled state is stored.")

        // An installed plugin offers Disable beside Edit and Delete.
        try clickInstalledPluginAction("Disable", pluginRow: "Workspace Probe — Conversation sidebar")
        try waitForAbsence("plugin-surface-workspace-probe", timeout: .seconds(10))
        try assert(try query("workspace-changes-title") != nil, "Changes stays.")
        let enableProbe = try openPluginSubmenu("Workspace Probe — Conversation sidebar (Disabled)", showing: "Enable")
        try assert(pluginsMenuOffers("Edit…") && pluginsMenuOffers("Delete…"), "An installed plugin keeps Edit and Delete.")
        // A refresh with nothing changed bumps the revision, and the window's reload finds the same
        // plugins: the open submenu stays open instead of being rebuilt shut.
        try cli(["plugin", "refresh"])
        Thread.sleep(forTimeInterval: 2)
        try assert(try queryAll("name:Enable").contains { $0.width > 0 && $0.bounds == enableProbe.bounds }, "An unchanged plugin refresh leaves the open submenu open.")
        try attach("A disabled installed plugin offers Enable beside Edit and Delete")
        try clickInstalledPluginAction("Enable", pluginRow: "Workspace Probe — Conversation sidebar (Disabled)")
        _ = try waitFor("plugin-surface-workspace-probe", timeout: .seconds(10))

        // Disabled plugins and plugin states persist across a relaunch.
        try cli(["plugin", "state", "--id", "changes", "--key", "collapsed", "--value", "true"])
        try clickInstalledPluginAction("Disable", pluginRow: "Changes — Conversation sidebar")
        try waitForAbsence("workspace-changes-title", timeout: .seconds(10))
        try relaunchApp()
        try openTask(named: "Inline plugin task")
        _ = try waitFor("plugin-surface-workspace-probe", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "A plugin's saved state survives a relaunch.") { text("probe-state") == "saved 1" }
        try assert(try query("workspace-changes-title") == nil, "A disabled built-in stays hidden after a relaunch.")
        try openPluginsMenu()
        _ = try pluginsMenuRow("Changes — Conversation sidebar (Disabled)")
        try attach("After a relaunch Changes stays disabled and the plugin keeps its saved state")
        try keys("Escape")
        try clickInstalledPluginAction("Enable", pluginRow: "Changes — Conversation sidebar (Disabled)")
        _ = try waitFor("workspace-changes-title", timeout: .seconds(10))
        try assertText("toggle-workspace-changes-section-button", equals: "Collapsed")
        try assert(try query("workspace-change-unviewed-notes.txt") == nil, "Changes comes back collapsed, as its state saved.")
        try assertText("collapsed-workspace-changes-section-count", equals: "Changes to review: 1")
        try attach("Enabled again after a relaunch, Changes comes back collapsed")
        try click(waitFor("toggle-workspace-changes-section-button"))
        _ = try waitFor("workspace-change-unviewed-notes.txt", timeout: .seconds(10))

        try click(waitFor("back-to-board-button"))
        let pageFixture = try installClaudeFixtureExecutable(named: "claude-fixture-page-chat")
        claudeFixtureExecutable = pageFixture.path
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        let pageChatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "the chat ID")
        _ = try runCLI(["conversation", "send", pageChatID, "--message", "anchor-page:Prior-chat:1"])
        _ = try runCLI(["conversation", "send", pageChatID, "--message", "anchor-page:Latest-chat:24"])
        // An open surface closes when its plugin is disabled.
        try click(waitFor("plugin-entry-hello-board", timeout: .seconds(10)))
        _ = try waitFor("plugin-surface-hello-board", timeout: .seconds(10))
        try assertText("page-state", equals: "page saved 0")
        try click(waitFor("page-toggle"))
        _ = try waitInside("plugin-page-chat", "message-composer", timeout: .seconds(15))
        try click(waitFor("page-toggle"))
        try waitForAbsence("plugin-page-chat")
        try click(waitFor("page-toggle"))
        _ = try waitInside("plugin-page-chat", "message-composer", timeout: .seconds(15))
        let pageComposer = try waitInside("plugin-page-chat", "message-composer")
        try assert(try waitFor("page-state").right <= pageComposer.left, "The composer sits beside the page.")
        let viewport = try windowBounds()
        let pageClose = try waitFor("plugin-surface-close")
        try assert(pageClose.midX > pageComposer.midX && viewport[0] + viewport[2] - pageClose.midX < 80,
                   "The close button belongs at the trailing edge of the entire page.")
        let draft = try waitFor("page-draft")
        for field in [draft, pageComposer] {
            try assert(field.top >= viewport[1] && field.bottom <= viewport[1] + viewport[3], "The input fits inside the window.")
        }
        let entries = try waitFor("page-list")
        func lastEntryVisible() throws -> Bool {
            guard let row = try query("entry-99") else { return false }
            return row.bottom > row.top && row.top >= entries.top && row.bottom <= entries.bottom + 1
        }
        try assert(try !lastEntryVisible(), "The list starts at its first rows.")
        try scroll(over: entries, clicks: 100)
        try waitUntil(timeout: .seconds(8), "Last entry enters the list viewport") { try lastEntryVisible() }
        let afterDraft = try waitFor("page-draft")
        let afterInput = try waitInside("plugin-page-chat", "message-composer")
        try assert(abs(afterDraft.top - draft.top) <= 2 && abs(afterInput.top - pageComposer.top) <= 2, "Both inputs stay in place.")
        try attach("Page with long list and visible composers")
        try click(waitFor("page-new-chat"))
        _ = try waitFor("new-chat-page-separator")
        try click(waitFor("page-chat-history"))
        _ = try openMenuItem("Latest chat")
        try click(openMenuItem("Prior chat"))
        try waitForAbsence("new-chat-page-separator")
        // The newest page's 24 replies push the prior page off screen until History jumps to it.
        try waitUntil(timeout: .seconds(10), "History shows the chosen page.") {
            let panel = try self.waitFor("plugin-page-chat")
            guard let question = try self.queryAll("user-message-*", containing: "anchor-page:Prior-chat:1").first else { return false }
            return question.bottom > question.top && question.top >= panel.top && question.bottom <= panel.bottom
        }
        try click(waitFor("page-new-chat"))
        _ = try waitFor("new-chat-page-separator")
        let sourceCard = try waitFor("drag-card")
        let destination = try waitFor("page-chat-drop")
        try click(waitInside("plugin-page-chat", "message-composer"))
        try type("Draft from the page")
        // Hold over the target as the board's Done drag does: GTK's X11 drop is accepted only once
        // the target has answered the drag's position, which a busy app can take a while to do.
        try drag(from: (sourceCard.midX, sourceCard.midY), to: (destination.midX, destination.midY), press: 0.5, hold: 1.5)
        try waitUntil(timeout: .seconds(8), "Drop adds a task to the draft") {
            let draft = try self.waitInside("plugin-page-chat", "message-composer")
            return (draft.text ?? draft.value ?? "").contains("Task 41")
        }
        try attach("Dragged card text in the unsent draft")
        try cli(["plugin", "state", "--id", "hello-board", "--key", "clicks", "--value", "2"])
        try waitUntil(timeout: .seconds(10), "An open page receives its newly saved state.") { text("page-state") == "page saved 2" }
        try assert(try query("plugin-surface-hello-board") != nil, "Saving state keeps the page open.")
        let savedComposer = try waitInside("plugin-page-chat", "message-composer")
        try assert([savedComposer.text, savedComposer.value].compactMap { $0 }.contains { $0.contains("Draft from the page") && $0.contains("Task 41") }, "The draft survives the page update.")
        try cli(["plugin", "disable", "--id", "hello-board"])
        try waitForAbsence("plugin-page-chat")
        try waitForAbsence("plugin-surface-hello-board", timeout: .seconds(10))
        try waitForAbsence("plugin-entry-hello-board", timeout: .seconds(10))
        try cli(["plugin", "enable", "--id", "hello-board"])
        _ = try waitFor("plugin-entry-hello-board", timeout: .seconds(10))
        // The chat closed with the page: reopening the page doesn't bring it back.
        try click(waitFor("plugin-entry-hello-board"))
        _ = try waitFor("plugin-surface-hello-board", timeout: .seconds(10))
        try assert(try query("plugin-page-chat") == nil, "A reopened page starts without the chat.")
        try click(waitFor("plugin-surface-close"))
        try waitForAbsence("plugin-surface-hello-board", timeout: .seconds(10))

        try assertCLIError(try runCLI(["plugin", "delete", "--id", "changes"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["plugin", "edit", "--id", "changes"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["plugin", "render", "--plugin", "changes"], expectedStatus: 2), code: "invalid_argument")
        try cli(["plugin", "disable", "--id", "workspace-probe"])
        try assertCLIError(try runCLI(["plugin", "render", "--plugin", "workspace-probe"], expectedStatus: 1), code: "unavailable")
        try assertCLIError(try runCLI(["plugin", "disable", "--id", "no-such-plugin"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["plugin", "enable", "--id", "../plugins"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["plugin", "state", "--id", "no-such-plugin"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["plugin", "state", "--id", "workspace-probe", "--key", " ", "--value", "1"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["plugin", "author", "--placement", "composerActions", "--name", "Inline", "--presentation", "inline"], expectedStatus: 2), code: "invalid_argument")
        try cli(["plugin", "delete", "--id", "workspace-probe"])
        try writeInstalledPlugin("workspace-probe", source: Self.pluginWorkspaceSource, placement: "conversationSidebar", presentation: "inline", name: "Workspace Probe", icon: "eye")
        let reinstalled = try unwrap(try listedAfterRefresh()["workspace-probe"])
        try assert(reinstalled["enabled"] as? Bool == true, "A deleted plugin installed again starts enabled.")
        try assert((reinstalled["state"] as? [String: Any])?.isEmpty == true, "A deleted plugin installed again has no saved state.")
    }

    // case-contract: test_plugin_install_refresh_and_delete | Each plugin is a folder in the data directory's plugins folder holding plugin.json (id, name, icon, placement, presentation) and its script. `plugin list` reports only the built-in plugins at first; after plugins are written, `plugin refresh` validates every folder, bumps the plugins revision, and reports the valid plugin beside invalid ones with their errors (an unknown placement or presentation, a manifest id that does not match its folder, a missing manifest or script, and a script that throws or uses an unknown atom when rendered once with sample context), which a fresh `plugin list` reports the same way without bumping the revision. The CLI reports each plugin's name, icon, placement, validity and first validation errors, and deleting through `plugin delete --id` removes only that plugin's folder. In the window, each plugin has its own submenu labeled with its placement, containing Edit, Delete and a disabled Settings placeholder; an invalid plugin's first error is inside its submenu. The Plugins menu visibly lists each plugin with a submenu indicator and opens a submenu with Edit, Delete and disabled Settings actions; an invalid plugin's first error is visible in its submenu. After a refresh the window shows the valid plugin's button at its placement. Deleting a plugin from its submenu after confirming, or with `plugin delete --id`, removes its folder, its button and its menu entry; an unknown id is not_found and an id that is not a plugin folder name is invalid_argument.
    func test_plugin_install_refresh_and_delete() throws {
        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("plugin-entry-scheduled-tasks", timeout: .seconds(15))
        try assert(try installedPluginIDs() == [], "Only the built-in plugins are listed at first.")
        let hello = #"Playhouse.render(h(Text, { testID: "hello" }, "Hello from a plugin"));"#
        try writeInstalledPlugin("hello-board", source: hello, placement: "mainSidebar", presentation: "page", name: "Hello Board", icon: "hand.wave")
        try writeInstalledPlugin("throws", source: #"throw new Error("Plugin exploded");"#)
        try writeInstalledPlugin("bad-placement", source: hello, placement: "titleBar")
        try assert(try query("plugin-entry-hello-board") == nil, "A plugin shows only after a refresh.")

        let refreshed = try unwrap(try runCLI(["plugin", "refresh"])["result"] as? [String: Any])
        try assert(refreshed["revision"] as? Int == 1, "The refresh bumps the plugins revision: \(refreshed["revision"] ?? "nil")")
        let entry = try waitFor("plugin-entry-hello-board", timeout: .seconds(10))
        try assert(entry.name == "Hello Board", "The plugin's button is labelled with its name: \(entry.name)")
        try assert(entry.top >= (try waitFor("plugin-entry-scheduled-tasks")).bottom - 1, "Its button sits below Scheduled Tasks.")
        try assert(try query("plugin-entry-throws") == nil, "An invalid plugin shows no button.")
        try attach("An installed plugin's button in the board's sidebar")

        try openPluginsMenu()
        let helloItem = try pluginsMenuRow("Hello Board — Main sidebar")
        try assert(pluginsMenuOffers("Throws — Chat input actions"), "The Plugins menu lists an invalid plugin too.")
        try assert(pluginsMenuOffers("Bad Placement — titleBar"), "The Plugins menu lists a plugin with an unknown placement.")
        try assert(helloItem.enabled, "The plugin row is an enabled submenu trigger, not a command that runs the plugin.")
        try attach("The Plugins menu lists installed plugins with their placement")
        try click(helloItem)
        _ = try pluginsMenuRow("Edit…")
        _ = try pluginsMenuRow("Delete…")
        let settings = try pluginsMenuRow("Settings…")
        try assert(!settings.enabled, "Plugin Settings is a placeholder until settings are implemented.")
        try attach("A plugin submenu offers Edit, Delete and placeholder Settings")
        try keys("Escape")

        try openPluginSubmenu("Throws — Chat input actions", showing: "Edit…")
        try waitUntil(timeout: .seconds(5), "The invalid plugin's error is visible in its open submenu.") {
            pluginsMenuOffersContaining("Plugin exploded")
        }
        _ = try pluginsMenuRow("Delete…")
        try assert(try !pluginsMenuRow("Settings…").enabled, "Its Settings is a disabled placeholder too.")
        try attach("An invalid plugin submenu shows its error and actions")
        try keys("Escape")

        try click(openPluginSubmenu("Hello Board — Main sidebar", showing: "Delete…"))
        try waitForNativeDialog("Delete the plugin Hello Board?")
        try attach("Deleting a plugin asks for confirmation")
        try pressNativeDialogButton("Delete", closing: "Delete the plugin Hello Board?")
        try waitForAbsence("plugin-entry-hello-board", timeout: .seconds(10))
        try assert(!FileManager.default.fileExists(atPath: pluginsFolder.appendingPathComponent("hello-board").path), "Deleting removes its folder.")
        try assert(try !installedPluginIDs().contains("hello-board"), "The CLI no longer lists it.")

        try cli(["plugin", "delete", "--id", "throws"])
        try openPluginsMenu()
        _ = try pluginsMenuRow("Bad Placement — titleBar")
        try assert(!pluginsMenuOffers("Hello Board — Main sidebar"), "The menu drops deleted plugins.")
        try assert(!pluginsMenuOffers("Throws — Chat input actions"), "CLI deletion also removes the plugin entry.")
        try attach("The Plugins menu after deleting plugins")
        try keys("Escape")
        try assertCLIError(try runCLI(["plugin", "delete", "--id", "throws"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["plugin", "delete", "--id", "../plugins"], expectedStatus: 2), code: "invalid_argument")
    }

    // case-contract: test_plugin_draft_versions_and_restore | Plugin edits persist as an isolated draft, saving publishes a new version and preserves history, discard restores the saved preview, and restoring an older version publishes it as a new revision. A draft with no unpublished changes can't be published: `plugin save` refuses it as invalid_argument and adds no version, and `plugin versions` reports `hasChanges`. In the editor, Publish is disabled and Discard changes is hidden until the draft differs from the published plugin, and both return to that state after publishing or discarding.
    func test_plugin_draft_versions_and_restore() throws {
        try writeInstalledPlugin("versioned", source: Self.pluginContextSource, placement: "mainSidebar", name: "Versioned")
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["plugin", "refresh"])
        try click(openPluginSubmenu("Versioned — Main sidebar", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(15))
        // The button itself, not its label: GTK keeps a disabled button's label sensitive.
        func button(_ title: String) -> AccessibleElement? {
            ((try? queryAll("name:\(title)")) ?? []).filter { $0.width > 0 && $0.id?.isEmpty != false }.max { $0.width * $0.height < $1.width * $1.height }
        }
        func expectPublishable(_ publishable: Bool, _ message: String) throws {
            try waitUntil(timeout: .seconds(10), message) {
                guard let publish = button("Publish") else { return false }
                return publish.enabled == publishable && (button("Discard changes") != nil) == publishable
            }
        }
        func placement() -> String {
            accessibleLabelOrValue(of: ((try? queryInside("plugin-creation-preview", id: "plugin-placement")) ?? []).first)
        }
        func showsVersion(_ version: Int) -> Bool { textShown("Version \(version)") }
        // An unchanged draft can't be published and has nothing to discard.
        try expectPublishable(false, "Publish is disabled and Discard changes hidden while the draft matches the plugin.")
        try attach("Plugin editor without changes: Publish disabled, no Discard changes")
        try attach("Plugin controls without changes", elementID: "plugin-creation-preview")
        let draft = pluginsFolder.appendingPathComponent(".drafts/plugins/versioned/index.js")
        let original = try String(contentsOf: draft, encoding: .utf8)
        let changed = original.replacingOccurrences(of: "props.plugin.placement", with: "\"draft change\"")
        try changed.write(to: draft, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(10), "The preview shows the changed draft.") { placement() == "draft change" }
        try assert(try String(contentsOf: pluginsFolder.appendingPathComponent("versioned/index.js"), encoding: .utf8) == original, "The draft is isolated from the published plugin.")
        try expectPublishable(true, "A changed draft can be published or discarded.")
        try attach("Plugin draft preview")
        try attach("Plugin draft controls", elementID: "plugin-creation-preview")
        try click(waitFor("back-to-board-button"))
        try dismissAlertButton("OK")
        try attach("Plugin draft saved notice")
        try click(openPluginSubmenu("Versioned — Main sidebar", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The reopened draft shows its change.") { placement() == "draft change" }
        try expectPublishable(true, "The reopened draft still has changes.")
        try click(unwrap(button("Publish"), "Publish"))
        try waitUntil(timeout: .seconds(10), "Publishing shows Version 1.") { showsVersion(1) }
        try waitUntil(timeout: .seconds(10), "Publishing writes the plugin.") {
            (try? String(contentsOf: pluginsFolder.appendingPathComponent("versioned/index.js"), encoding: .utf8)) == changed
        }
        try expectPublishable(false, "After publishing, there is nothing left to publish or discard.")
        try attach("Plugin published: Publish disabled again")
        try attach("Plugin controls after publishing", elementID: "plugin-creation-preview")
        try keys("ctrl+s")
        Thread.sleep(forTimeInterval: 2)
        try assert(try query("alert") == nil, "Ctrl-S on a disabled Publish does nothing.")
        try assert(showsVersion(1), "Ctrl-S without changes publishes nothing.")
        let unchanged = try unwrap(try runCLI(["plugin", "versions", "--id", "versioned"])["result"] as? [String: Any])
        try assert(unchanged["versions"] as? [Int] == [0], "Only version 0 is in the history: \(unchanged)")
        try assert(unchanged["hasChanges"] as? Bool == false, "The draft has no changes.")
        try original.write(to: draft, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(10), "The preview shows the edited draft.") { placement() == "mainSidebar" }
        try expectPublishable(true, "Editing the published plugin shows Discard changes again.")
        try click(unwrap(button("Discard changes"), "Discard changes"))
        try assert(try waitForAlert(title: "Discard changes?") == "The preview will be reset to the published plugin.", "A saved plugin's discard only resets its draft.")
        try dismissAlert("Discard")
        try waitUntil(timeout: .seconds(10), "Discarding restores the published draft.") { (try? String(contentsOf: draft, encoding: .utf8)) == changed }
        try expectPublishable(false, "Discarding leaves no unpublished changes.")
        try waitUntil(timeout: .seconds(10), "The preview shows the published plugin.") { placement() == "draft change" }
        try "invalid javascript !".write(to: draft, atomically: true, encoding: .utf8)
        try expectPublishable(true, "An invalid draft is still a change.")
        try click(unwrap(button("Publish"), "Publish"))
        _ = try waitFor("alert", timeout: .seconds(10))
        try attach("Plugin invalid draft error")
        try dismissAlert("OK")
        try click(unwrap(button("Discard changes"), "Discard changes"))
        _ = try waitFor("alert", timeout: .seconds(5))
        try dismissAlert("Discard")
        try waitUntil(timeout: .seconds(10), "Discarding the invalid draft restores the published one.") { (try? String(contentsOf: draft, encoding: .utf8)) == changed }
        let unsaved = original.replacingOccurrences(of: "props.plugin.placement", with: "\"unsaved draft\"")
        try unsaved.write(to: draft, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(10), "The preview shows the unsaved draft.") { placement() == "unsaved draft" }
        try click(unwrap(button("Restore version"), "Restore version"))
        let oldVersion = try popupMenuItem("Version 0")
        try assertMenuRowsUnique(around: "name:Version 0")
        try attach("Plugin version history item")
        try click(oldVersion)
        try waitUntil(timeout: .seconds(10), "Restoring publishes version 0's plugin.") {
            (try? String(contentsOf: pluginsFolder.appendingPathComponent("versioned/index.js"), encoding: .utf8)) == original
        }
        try assert(try String(contentsOf: draft, encoding: .utf8) == unsaved, "Restore preserves the dirty draft.")
        try waitUntil(timeout: .seconds(10), "The preview keeps the dirty draft.") { placement() == "unsaved draft" }
        try expectPublishable(true, "The draft kept through a restore still differs from the restored plugin.")
        try click(unwrap(button("Discard changes"), "Discard changes"))
        _ = try waitFor("alert", timeout: .seconds(5))
        try dismissAlert("Discard")
        try waitUntil(timeout: .seconds(10), "The restore is Version 2.") { showsVersion(2) }
        try waitUntil(timeout: .seconds(10), "The preview shows the restored plugin.") { placement() == "mainSidebar" }
        try attach("Plugin restored version")
        try changed.write(to: draft, atomically: true, encoding: .utf8)
        let draftDirectory = draft.deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: draftDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: draftDirectory.path) }
        try expectPublishable(true, "The changed draft can be published.")
        try click(unwrap(button("Publish"), "Publish"))
        try assert(try waitForAlertMessage() == "The plugin was published, but the draft could not be refreshed. Your existing draft was preserved.",
                   "Publishing warns that the draft could not be refreshed.")
        try attach("Plugin published with draft refresh warning")
        try assert(try String(contentsOf: draft, encoding: .utf8) == changed, "The draft is preserved.")
        let publishedManifest = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: pluginsFolder.appendingPathComponent("versioned/plugin.json"))) as? [String: Any])
        try assert(publishedManifest["version"] as? Int == 3, "The published manifest is version 3.")
        try dismissAlert("OK")
    }

    // case-contract: test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it | A plugin that was never saved is discarded entirely: `plugin discard --id` on a new authoring session, before any prompt and after a turn wrote its draft, removes its draft folder and its editor conversation, so `plugin sessions` no longer lists it, `plugin edit --id` is not_found, and the plugins revision is bumped; `plugin delete --id` removes an unsaved plugin the same way. Discarding or deleting an unknown id is not_found, a saved plugin's discard still only resets its draft and keeps its editor, and when its draft can't be removed an unsaved plugin keeps its editor conversation for a retry. In the window, the Plugins menu lists each unsaved plugin as its own submenu labeled with its name, placement and (Unsaved), offering Edit and Delete, with no Edit item at the menu's root. Discard changes in an unsaved plugin's editor, shown even before it has a draft, asks to discard the plugin, then closes the editor and removes the plugin from the menu; Delete in its submenu, after confirming, removes another one the same way.
    func test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it() throws {
        try launchApp(defaultParent: fixture.parent.path)
        func sessions() throws -> [String] {
            let entries = try unwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
            return entries.compactMap { $0["authoredPluginID"] as? String }
        }
        func button(_ title: String) -> AccessibleElement? { ((try? queryAll("name:\(title)")) ?? []).last { $0.width > 0 } }
        let drafts = pluginsFolder.appendingPathComponent(".drafts/plugins")
        try cli(["plugin", "mode", "--on"])
        try click(waitForStableFrame("plugin-add-here-mainSidebar", timeout: .seconds(15)))
        // Add here leaves Add Plugin mode in the update it makes, not at the window's next settings
        // reconciliation seconds later (Linux Foundation posts no change notification for a write).
        try waitUntil(timeout: .seconds(1), "Add here takes the Add Plugin mode bar away at once.") { try self.query("plugin-mode-banner") == nil }
        _ = try waitFor("plugin-creation-name", timeout: .seconds(10))
        try attach("Plugin setup without the Add Plugin mode bar")
        try click(waitFor("plugin-creation-name", timeout: .seconds(10)))
        try type("Blamos")
        try clickPluginCreationContinue()
        try click(waitFor("plugin-creation-start", timeout: .seconds(5)))
        let preview = try waitFor("plugin-creation-preview", timeout: .seconds(15))
        var emptyPreview: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "A plugin with no draft shows the empty-preview prompt.") {
            emptyPreview = try queryInside("plugin-creation-preview").first { $0.label == "Your plugin preview will appear here" }
            return emptyPreview != nil
        }
        try assert(abs((emptyPreview?.midX ?? 0) - preview.midX) < 4, "The empty-preview prompt is centered across the preview, not pushed to its leading edge.")
        try attach("Empty plugin preview prompt centered")
        let blamosID = try unwrap(try sessions().first)

        // The unsaved plugin is its own submenu, never a root Edit item.
        try openPluginsMenu()
        let row = try pluginsMenuRow("Blamos — Main sidebar (Unsaved)", timeout: .seconds(10))
        try assert(!pluginsMenuOffers("Edit Blamos…"), "No Edit item sits at the menu's root.")
        try assert(!pluginsMenuOffers("Edit…"), "Edit is only inside a plugin's submenu.")
        try attach("Plugins menu lists the unsaved plugin")
        try click(row)
        _ = try pluginsMenuRow("Edit…")
        _ = try pluginsMenuRow("Delete…")
        try attach("Unsaved plugin submenu")
        try keys("Escape")
        try waitForAbsence("open-plugin-catalog", timeout: .seconds(5))

        // Discarding an unsaved plugin removes its draft and conversation and closes its editor.
        let blamosDraft = drafts.appendingPathComponent(blamosID)
        try FileManager.default.createDirectory(at: blamosDraft, withIntermediateDirectories: true)
        try "draft".write(to: blamosDraft.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        try click(unwrap(button("Discard changes"), "Discard changes"))
        try assert(try waitForAlert(title: "Discard plugin?") == "This plugin was never saved. Its draft and this conversation will be deleted.", "The confirmation explains the discard.")
        try attach("Discard unsaved plugin confirmation")
        try dismissAlert("Discard")
        try waitForAbsence("plugin-creation-preview", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Its editor conversation is deleted.") { (try? sessions())?.contains(blamosID) == false }
        try assert(!FileManager.default.fileExists(atPath: blamosDraft.path), "Its draft is removed.")
        try assert(!FileManager.default.fileExists(atPath: pluginsFolder.appendingPathComponent(blamosID).path), "No plugin folder is left.")
        try attach("Editor closed after discarding")
        try openPluginsMenu()
        _ = try pluginsMenuRow("Reload Plugins", timeout: .seconds(10))
        try assert(!pluginsMenuOffers("Blamos — Main sidebar (Unsaved)"), "The discarded plugin leaves the menu.")
        try keys("Escape")

        // Delete in an unsaved plugin's submenu removes it the same way.
        let second = try unwrap((try runCLI(["plugin", "author", "--placement", "mainSidebar", "--name", "Second", "--presentation", "popover"])["result"] as? [String: Any])?["task"] as? [String: Any])
        let secondID = try unwrap(second["authoredPluginID"] as? String)
        try FileManager.default.createDirectory(at: drafts.appendingPathComponent(secondID), withIntermediateDirectories: true)
        try "draft".write(to: drafts.appendingPathComponent(secondID).appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        try click(openPluginSubmenu("Second — Main sidebar (Unsaved)", showing: "Delete…"))
        try assert(try waitForNativeDialog("Delete the plugin Second?", message: "It was never saved. Its draft and editor conversation are removed."), "The confirmation explains the delete.")
        try pressNativeDialogButton("Delete", closing: "Delete the plugin Second?")
        try waitUntil(timeout: .seconds(10), "The deleted plugin's conversation is removed.") { (try? sessions())?.contains(secondID) == false }
        try assert(!FileManager.default.fileExists(atPath: drafts.appendingPathComponent(secondID).path), "Its draft is removed.")
        try openPluginsMenu()
        _ = try pluginsMenuRow("Reload Plugins", timeout: .seconds(10))
        try assert(!pluginsMenuOffers("Second — Main sidebar (Unsaved)"), "The deleted plugin leaves the menu.")
        try keys("Escape")
    }

    // case-contract: test_plugin_authoring_task_starts_with_placement_and_skill | Plugin authoring starts with centered name and presentation setup, then opens a standalone conversation beside a live preview with an empty composer, guidance to describe the plugin, the chosen name, placement and presentation with a note that the user can ask to change any of them, no repository title, no provider turn, and no board card or task header. The editor header shows “Plugin editor” beside its back button. The user can choose a model and write an unsent description; the Plugins menu reopens the same conversation and preview with its draft and history. Name, presentation, placement and generated plugin identity persist in provider instructions, which let the user change any of those choices, even the name; a changed name, placement and presentation names the unsaved draft's editor and is published under the same plugin ID on save; invalid setup is rejected. Claude and Codex receive the setup and bundled skill without installing files in the user’s home.
    func test_plugin_authoring_task_starts_with_placement_and_skill() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-plugin-author")
        let historyURL = URL(fileURLWithPath: try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]) + ".history")
        func turns() -> [[String: Any]] {
            guard let data = try? Data(contentsOf: historyURL),
                  let history = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return (history["turns"] as? [[String: Any]] ?? []).filter { ($0["userText"] as? String)?.isEmpty == false }
        }
        func composerText() -> String { textOf("message-composer") ?? "" }
        func previewText(_ id: String) -> String { accessibleLabelOrValue(of: ((try? queryInside("plugin-creation-preview", id: id)) ?? []).first) }
        func sessions() throws -> [[String: Any]] {
            try unwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
        }
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["settings", "set-default-provider", "claude"])
        try cli(["task", "create", "--title", "Plugin source task", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path])
        let tasksBefore = try boardTaskRecords().count
        try cli(["settings", "clear-parent"])
        try assertCLIError(try runCLI(["plugin", "author", "--placement", "titleBar"], expectedStatus: 2), code: "invalid_argument")
        try assert(try boardTaskRecords().count == tasksBefore, "A refused placement opens no task.")

        // From the board's sidebar, setup is centered until both choices are made.
        try cli(["plugin", "mode", "--on"])
        try click(waitForStableFrame("plugin-add-here-mainSidebar", timeout: .seconds(15)))
        let name = try waitFor("plugin-creation-name", timeout: .seconds(10))
        try assert(try query("plugin-creation-preview") == nil && query("message-composer") == nil, "Setup shows no editor yet.")
        let window = try windowBounds()
        try assert(abs(name.midX - (window[0] + window[2] / 2)) <= 35, "The name field is centered in the window: \(name.bounds) in \(window)")
        try assert(try waitFor("plugin-creation-continue").enabled == false, "Continue waits for a name.")
        try attach("Plugin creation name")
        try click(name)
        try type("Timer")
        try clickPluginCreationContinue()
        _ = try waitFor("plugin-creation-presentation", timeout: .seconds(5))
        try assert(try query("plugin-creation-preview") == nil && query("message-composer") == nil, "Setup still shows no editor.")
        try selectSkillsTab("Modal", picker: "plugin-creation-presentation")
        try attach("Plugin creation presentation")
        try click(waitFor("plugin-creation-start"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(15))
        var editorTitle: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The editor title appears.") {
            // The title's own text: a container holding it can carry the same label.
            editorTitle = try queryAll("*", containing: "Plugin editor").filter { $0.label == "Plugin editor" && $0.width > 0 }.min { $0.width < $1.width }
            return editorTitle != nil
        }
        let editorBackButton = try waitFor("back-to-board-button")
        try assert((editorTitle?.left ?? 0) > editorBackButton.right, "The title sits to the right of the back button: \(editorTitle?.bounds ?? []) vs \(editorBackButton.bounds)")
        try assert(abs((editorTitle?.midY ?? 0) - editorBackButton.midY) <= 8, "The title shares the back button's header row.")
        try attach("Plugin editor full app")
        try attachRegionScreenshot([try unwrap(editorTitle)], named: "Plugin editor title")
        try assert(try !pluginMode(), "Starting the editor leaves Add Plugin mode.")
        let boardTask = try unwrap(try sessions().first { $0["title"] as? String == "Timer" })
        try assert(try boardTaskRecords().count == tasksBefore, "Creating a plugin adds no board card.")
        try assert(try query("task-view-title") == nil, "The editor has no regular task header.")
        try assert(try query("task-status-message") == nil && query("add-conversation-repository-button") == nil, "The editor has no task status or repositories.")
        try assert(try query("task-header-status") == nil, "The editor has no task status in its header.")
        let pluginID = try unwrap(boardTask["authoredPluginID"] as? String)
        try assert(boardTask["pluginPlacement"] as? String == "mainSidebar", "The session records the placement.")
        try assert(try query("empty-conversation-repository-title") == nil, "The plugin editor has no repository title.")
        try assert(accessibleLabelOrValue(of: try waitFor("model-prompt")) == "Describe your plugin in the prompt below.", "The editor asks for a description.")
        try assert(accessibleLabelOrValue(of: try waitFor("plugin-detail-name")) == "Name: Timer", "The empty state shows the chosen name.")
        try assert(accessibleLabelOrValue(of: try waitFor("plugin-detail-placement")) == "Placement: Main sidebar", "The empty state shows the chosen placement.")
        try assert(accessibleLabelOrValue(of: try waitFor("plugin-detail-presentation")) == "Opens as: Modal", "The empty state shows how the plugin opens.")
        try assert(accessibleLabelOrValue(of: try waitFor("plugin-details-change-hint")).contains("even the name"), "The empty state says any detail can change by asking.")
        try attach("Plugin editor chosen details", elementID: "plugin-details")
        try assert(composerText().isEmpty, "The user starts with an empty composer.")
        try assert(try waitFor("send-message-button").enabled == false, "Nothing is sent before the user describes the plugin.")
        try attach("Plugin editor empty state")
        let authoringDraft = "A countdown timer with a start button."
        try click(waitFor("message-composer"))
        try type(authoringDraft)
        try waitUntil(timeout: .seconds(5), "The user can send when ready.") { try waitFor("send-message-button").enabled }
        try click(waitFor("model-picker-menu"))
        try click(waitFor("model-option-claude-opus-5-5", timeout: .seconds(10)))
        // Dismissing the picker commits the staged selection.
        if try query("model-option-claude-opus-5-5") != nil { try click(waitFor("model-picker-menu")) }
        try waitUntil(timeout: .seconds(5), "The selected model changes before the first turn.") { try waitFor("model-picker-menu").name.contains("Opus 5.5") }
        try assert(composerText() == authoringDraft, "Changing models preserves the unsent authoring draft: \(composerText())")
        try assert(turns().isEmpty, "Creating the plugin does not start a provider turn.")
        try attach("Plugin authoring draft ready to review with selected model")
        try click(waitFor("back-to-board-button"))
        try click(openPluginSubmenu("Timer — Main sidebar (Unsaved)", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The user's authoring draft survives reopening unsent.") { composerText() == authoringDraft }
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The user's description reaches the provider after Send.") { turns().contains { $0["userText"] as? String == authoringDraft } }
        let firstTurn = try unwrap(turns().first { $0["userText"] as? String == authoringDraft })
        let arguments = try unwrap(firstTurn["arguments"] as? [String])
        let instructions = arguments[try unwrap(arguments.firstIndex(of: "--append-system-prompt")) + 1]
        try assert(instructions.contains("The chosen plugin name is Timer."), "Claude receives the name.")
        try assert(instructions.contains("The chosen presentation is modal."), "Claude receives the presentation.")
        try assert(instructions.contains(Self.pluginChangeRule), "The agent may change every setup choice, even the name, on request.")
        try assert(instructions.contains(pluginID), "Claude receives the plugin identity.")
        let composer = try waitFor("message-composer"), preview = try waitFor("plugin-creation-preview")
        try assert(composer.width > 0 && preview.width > 0 && composer.right <= preview.left + 2, "The conversation sits beside the live preview.")
        func sendPreviewTurn(_ value: String) throws {
            let payload = try JSONSerialization.data(withJSONObject: ["folder": pluginsFolder.appendingPathComponent(".drafts/plugins").appendingPathComponent(pluginID).path, "text": value])
            let message = "plugin-preview-fixture " + (try unwrap(String(data: payload, encoding: .utf8)))
            // A draft shows Send even while a turn runs, so wait for idle before typing it.
            try waitUntil(timeout: .seconds(20), "The previous preview turn should finish first.") { try noTurnIsRunning() }
            try click(waitFor("message-composer"))
            try keys("ctrl+a")
            try type(message)
            try waitUntil(timeout: .seconds(20), "Send is enabled.") { try waitFor("send-message-button").enabled }
            try click(waitFor("send-message-button"))
            try waitUntil(timeout: .seconds(20), "The preview turn reaches the provider.") { turns().contains { $0["userText"] as? String == message } }
            try waitUntil(timeout: .seconds(20), "The reply reports the preview update.") { textShown("Plugin preview updated: " + value) || transcriptContains("Plugin preview updated: " + value) }
            try waitUntil(timeout: .seconds(20), "The preview shows \(value).") { previewText("preview-content") == value }
        }
        try sendPreviewTurn("First preview")
        try attach("Plugin creation live preview")
        try sendPreviewTurn("Updated preview")
        try click(waitFor("message-composer"))
        try type("A saved draft")
        try click(waitFor("back-to-board-button"))
        try assert(try waitForAlertMessage(timeout: .seconds(5)) == "Your changes are saved as a draft. You can return and continue editing later.", "Leaving says the draft is saved.")
        try dismissAlert("OK")
        try click(openPluginSubmenu("Timer — Main sidebar (Unsaved)", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The reopened editor shows its preview.") { previewText("preview-content") == "Updated preview" }
        try waitUntil(timeout: .seconds(10), "The reopened editor keeps its draft.") { composerText().contains("A saved draft") }
        try waitUntil(timeout: .seconds(10), "The reopened editor keeps its history.") { textShown("Plugin preview updated: Updated preview") || transcriptContains("Plugin preview updated: Updated preview") }
        try attach("Reopened plugin editor")
        try cli(["settings", "set-parent", fixture.parent.path])

        // The same setup opens from a conversation's composer.
        try click(waitFor("back-to-board-button"))
        if (try? waitFor("alert", timeout: .seconds(2))) != nil { try dismissAlert("OK") }
        try openTask(named: "Plugin source task")
        try cli(["plugin", "mode", "--on"])
        try click(waitForStableFrame("plugin-add-here-composerActions", timeout: .seconds(10)))
        try click(waitFor("plugin-creation-name", timeout: .seconds(10)))
        try type("Composer plugin")
        try clickPluginCreationContinue()
        try click(waitFor("plugin-creation-start", timeout: .seconds(5)))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(15))
        let composerTask = try unwrap(try sessions().first { $0["title"] as? String == "Composer plugin" })
        try assert(composerTask["pluginPlacement"] as? String == "composerActions", "The session records the composer placement.")
        let composerPluginID = try unwrap(composerTask["authoredPluginID"] as? String)
        try writeInstalledPlugin(composerPluginID, source: Self.pluginContextSource, placement: "composerActions", name: "Composer plugin")
        try cli(["plugin", "discard", "--id", composerPluginID])
        let previewComposer = try waitFor("plugin-preview-composer", timeout: .seconds(15))
        try click(previewComposer)
        try type("draft")
        try waitUntil(timeout: .seconds(10), "The plugin reads the preview composer's draft.") { previewText("plugin-draft") == "draft" }
        try click(unwrap(try queryInside("plugin-creation-preview", id: "plugin-set-draft").first))
        try waitUntil(timeout: .seconds(10), "setDraft replaces the draft.") { textOf("plugin-preview-composer") == "fresh draft" }
        try click(waitFor("plugin-preview-composer"))
        try keys("ctrl+a")
        try waitUntil(timeout: .seconds(10), "The plugin reads the selection.") { previewText("plugin-selection") == "fresh draft" }
        try click(unwrap(try queryInside("plugin-creation-preview", id: "plugin-upper").first))
        try waitUntil(timeout: .seconds(10), "replaceSelection replaces the selected text.") { textOf("plugin-preview-composer") == "FRESH DRAFT" }
        try click(waitFor("plugin-preview-composer"))
        try keys("ctrl+Home")
        for _ in 0..<5 { try keys("shift+Right") }
        try waitUntil(timeout: .seconds(10), "The plugin reads the new selection.") { previewText("plugin-selection") == "FRESH" }
        try click(unwrap(try queryInside("plugin-creation-preview", id: "plugin-insert").first))
        try waitUntil(timeout: .seconds(10), "insertText inserts after the selection.") { textOf("plugin-preview-composer") == "FRESH! DRAFT" }
        try click(waitFor("message-composer"))
        try type("other")
        try assert(composerText().contains("other"), "The editor's own composer takes typing.")
        try click(unwrap(try queryInside("plugin-creation-preview", id: "plugin-focus").first))
        // The preview composer takes the keyboard on the render after the click; under load a key
        // typed at once reached the editor's own composer.
        Thread.sleep(forTimeInterval: 1)
        try type("?")
        try waitUntil(timeout: .seconds(10), "focus moves typing to the preview composer.") { textOf("plugin-preview-composer")?.contains("?") == true }

        // Every setup choice can change later, even the name: the draft's manifest names its editor and wins on save.
        try click(waitFor("back-to-board-button"))
        if (try? waitFor("alert", timeout: .seconds(2))) != nil { try dismissAlert("OK") }
        let renamedAuthor = try runCLI(["plugin", "author", "--placement", "mainSidebar", "--name", "Countdown", "--presentation", "modal"])
        let renamedPluginID = try unwrap(((renamedAuthor["result"] as? [String: Any])?["task"] as? [String: Any])?["authoredPluginID"] as? String)
        let renamedDraft = pluginsFolder.appendingPathComponent(".drafts/plugins").appendingPathComponent(renamedPluginID)
        try FileManager.default.createDirectory(at: renamedDraft, withIntermediateDirectories: true)
        let renamedManifest: [String: Any] = ["id": renamedPluginID, "name": "Stopwatch", "icon": "stopwatch", "placement": "conversationToolbar", "presentation": "sidebar"]
        try JSONSerialization.data(withJSONObject: renamedManifest).write(to: renamedDraft.appendingPathComponent("plugin.json"))
        try Self.pluginContextSource.write(to: renamedDraft.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)
        try cli(["plugin", "refresh"])
        try waitUntil(timeout: .seconds(15), "An unsaved draft's editor is listed under the name the agent changed it to.") {
            try openPluginsMenu()
            let found = pluginsMenuOffers("Stopwatch — Conversation sidebar toolbar (Unsaved)")
            if found { try attach("Renamed unsaved plugin draft in Plugins menu") }
            try keys("Escape")
            return found
        }
        try cli(["plugin", "save", "--id", renamedPluginID])
        try waitUntil(timeout: .seconds(15), "Saving publishes the changed name and placement.") {
            try openPluginsMenu()
            let found = pluginsMenuOffers("Stopwatch — Conversation sidebar toolbar")
            if found { try attach("Renamed plugin published with its new placement") }
            try keys("Escape")
            return found
        }
        let publishedPlugins = try unwrap((try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        let published = try unwrap(publishedPlugins.first { $0["id"] as? String == renamedPluginID })
        try assert(published["presentation"] as? String == "sidebar", "Saving publishes the changed presentation.")

        // Editing an installed plugin creates its first editor session.
        try writeInstalledPlugin("installed-editor", source: Self.pluginContextSource, placement: "mainSidebar", name: "Installed editor")
        try cli(["plugin", "refresh"])
        try click(openPluginSubmenu("Installed editor — Main sidebar", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try assert(try sessions().contains { $0["authoredPluginID"] as? String == "installed-editor" }, "Editing creates the plugin's editor session.")
        try click(waitFor("back-to-board-button"))
        if (try? waitFor("alert", timeout: .seconds(2))) != nil { try dismissAlert("OK") }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: pluginsFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pluginsFolder.path) }
        try click(openPluginSubmenu("Installed editor — Main sidebar", showing: "Delete…"))
        try waitForNativeDialog("Delete the plugin Installed editor?")
        try pressNativeDialogButton("Delete", closing: "Delete the plugin Installed editor?")
        // The failure's native alert, titled with the error, and its OK.
        let failureOK = try pluginsMenuRow("OK", timeout: .seconds(10))
        try click(failureOK)
        try waitUntil(timeout: .seconds(10), "The failure alert closes.") { !self.pluginsMenuOffers("OK") }
        try assert(try sessions().contains { $0["authoredPluginID"] as? String == "installed-editor" }, "A failed folder removal keeps the editor.")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pluginsFolder.path)
        try click(openPluginSubmenu("Installed editor — Main sidebar", showing: "Delete…"))
        try waitForNativeDialog("Delete the plugin Installed editor?")
        try pressNativeDialogButton("Delete", closing: "Delete the plugin Installed editor?")
        try waitUntil(timeout: .seconds(10), "Deleting removes the editor session.") {
            (try? sessions().contains { $0["authoredPluginID"] as? String == "installed-editor" }) == false
        }
    }

    /// `TaskThreadDeveloperInstructions.pluginChangeRule`: the editor's setup choices are a starting point.
    static let pluginChangeRule = "When the user asks to change the plugin's name, icon, placement or presentation, update plugin.json to match and keep the plugin ID and folder"

    // case-contract: test_plugin_authoring_codex_instructions_resume | A Codex plugin editor sends the user’s description with the chosen name, presentation, placement, generated plugin identity and permission to change any of those choices in thread instructions, points it at the CLI's plugin-editor help for its commands, automatically supplies the bundled plugin skill, and restores the same setup when the thread resumes on a fresh app-server. The composer starts empty and no turn starts until the user sends.
    func test_plugin_authoring_codex_instructions_resume() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: true).path
        let historyURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history")
        let daemonEnvironment = restartServiceEnvironment()
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemonEnvironment)
        let created = try runCLI(["plugin", "author", "--placement", "mainSidebar", "--name", "Codex timer", "--presentation", "modal", "--provider", "codex"], extraEnvironment: daemonEnvironment)
        let task = try unwrap((created["result"] as? [String: Any])?["task"] as? [String: Any])
        let pluginID = try unwrap(task["authoredPluginID"] as? String)
        func history() -> [String: Any] {
            guard let data = try? Data(contentsOf: historyURL) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        try click(openPluginSubmenu("Codex timer — Main sidebar (Unsaved)", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try assert((textOf("message-composer") ?? "").isEmpty, "The composer starts empty.")
        try assert(history().isEmpty, "Creating the editor starts no provider turn.")
        try click(waitFor("message-composer"))
        try type("Build a countdown timer.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The description reaches Codex.") { history()["userMessage"] as? String == "Build a countdown timer." }
        let instructions = try unwrap(history()["threadStartDeveloperInstructions"] as? String)
        try assert(instructions.contains("plugin render"), "Codex validates the persistent draft without publishing it.")
        try assert(instructions.contains("\(cliPath)' help --for plugin-editor"), "The editor finds its commands in its help.")
        for text in ["The chosen plugin name is Codex timer.", "The chosen presentation is modal.", "Main sidebar placement (`mainSidebar`)", Self.pluginChangeRule, pluginID] {
            try assert(instructions.contains(text), "Codex receives \(text) in thread instructions.")
        }
        let turns = try unwrap(history()["turns"] as? [[String: Any]])
        let first = try unwrap(turns.first { $0["userMessage"] as? String == "Build a countdown timer." })
        let skills = try unwrap(first["skillInputs"] as? [[String: Any]])
        try assert(skills.contains { $0["name"] as? String == "playhouse-plugin" }, "Codex is given the bundled plugin skill.")
        try waitUntil(timeout: .seconds(30), "The first turn settles before resuming.") {
            guard let result = try? runCLI(["plugin", "edit", "--id", pluginID], extraEnvironment: daemonEnvironment),
                  let payload = result["result"] as? [String: Any], let task = payload["task"] as? [String: Any],
                  let status = task["status"] as? String else { return false }
            return status != "In Progress"
        }
        try killDaemon(environment: daemonEnvironment)
        try click(waitFor("message-composer"))
        try type("Make it blue.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The follow-up reaches a fresh app-server.") { history()["userMessage"] as? String == "Make it blue." }
        let resumed = try unwrap((history()["threadResumeDeveloperInstructions"] as? [String])?.last)
        for text in ["The chosen plugin name is Codex timer.", "The chosen presentation is modal.", "Main sidebar placement (`mainSidebar`)", Self.pluginChangeRule, pluginID] {
            try assert(resumed.contains(text), "Resumed Codex instructions retain \(text).")
        }
    }

    // case-contract: test_plugin_editor_reattaches_after_daemon_restart | A plugin editor follows a running Claude turn after a daemon restart, restores its answer once alongside the preview, and settles without a task outcome nudge. Claude represents the shared reattachment settlement used by both providers.
    func test_plugin_editor_reattaches_after_daemon_restart() throws {
        let environment = restartServiceEnvironment(try installClaudeFixture(named: "claude-fixture-reattach-plugin"))
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try cli(["settings", "set-default-provider", "claude"], extraEnvironment: environment)
        try cli(["plugin", "author", "--placement", "mainSidebar", "--name", "Restart plugin", "--presentation", "modal", "--provider", "claude"], extraEnvironment: environment)
        try assert(FileManager.default.fileExists(atPath: pluginsFolder.appendingPathComponent(".drafts/plugins").path), "The working folder exists before reopening the editor or sending.")
        try waitUntil(timeout: .seconds(15), "The Plugins menu lists the unsaved plugin.") {
            try openPluginsMenu()
            let found = pluginsMenuOffers("Restart plugin — Main sidebar (Unsaved)")
            try keys("Escape")
            return found
        }
        try click(openPluginSubmenu("Restart plugin — Main sidebar (Unsaved)", showing: "Edit…"))
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try click(waitFor("message-composer"))
        try keys("ctrl+a")
        try keys("BackSpace")
        touch(executable + ".reattach-hold-nudge")
        try startRestartChatTurn(executable, "Continue this plugin after restart.")
        try killDaemon(environment: environment)
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(30), "The recovered answer shows.") { transcriptContains("After restart.") }
        try waitForAbsence("pause-response-button", timeout: .seconds(30))
        try assert(try transcriptBubbles(containing: "After restart.").count == 1, "The recovered answer is shown once.")
        try assert(fileExists(executable + ".reattach-hold-nudge"), "The editor did not request a task outcome.")
        try assert(try query("plugin-creation-preview") != nil, "The preview stays beside the conversation.")
        try waitForAbsence("codex-chat-error", timeout: .seconds(15))
        try click(waitFor("message-composer"))
        try type("Continue working")
        try assert((textOf("message-composer") ?? "").contains("Continue working"), "The composer accepts the next request.")
        try attach("Plugin editor after daemon restart")
    }

    // case-contract: test_plugin_edit_opens_editor_mid_turn | Edit on a plugin whose editor conversation has a turn running opens that conversation at once: while the editor's Claude turn has streamed its first answer and still holds its turn, the editor that sent it shows the turn running, `conversation runtime` lists the editor's task ID in activeTaskIDs (and drops it once the turn ends), and `plugin edit --id` returns within seconds with the same editor ID and the turn keeps running, and in the window the plugin submenu's Edit…, from the board and again with the editor already open, shows the editor with its preview and the running turn's pause button without closing it, the plugin submenu stays open under the pointer while the turn runs, and the output the turn streams next appears live in the reopened editor, as it does for `conversation watch` on the editor. Once the turn finishes its reply follows in the same conversation; `plugin sessions` lists the editor, `plugin discard --id` resets the saved plugin's draft and keeps its editor, and deleting the plugin removes its editor from `plugin sessions`. Opening an editor is Playhouse-owned and provider neutral, so Claude represents both providers.
    func test_plugin_edit_opens_editor_mid_turn() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-plugin-editor-hold")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        func editorIDs() throws -> [String] {
            let sessions = try unwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
            return sessions.filter { $0["authoredPluginID"] as? String == "busy-editor" }.compactMap { $0["id"] as? String }
        }
        func settlePluginsMenu() throws {
            try waitUntil(timeout: .seconds(15), "The Plugins menu lists the installed plugin.") {
                try openPluginsMenu()
                let found = pluginsMenuOffers("Busy editor — Main sidebar")
                try keys("Escape")
                return found
            }
        }
        func assistantMessage(containing text: String) -> AccessibleElement? {
            ((try? queryAll("assistant-message-*", containing: text)) ?? []).first
        }
        func runtimeActiveTaskIDs() -> [String] {
            ((try? runCLI(["conversation", "runtime"]))?["result"] as? [String: Any])?["activeTaskIDs"] as? [String] ?? []
        }
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["settings", "set-default-provider", "claude"])
        try writeInstalledPlugin("busy-editor", source: Self.pluginContextSource, placement: "mainSidebar", name: "Busy editor")
        try cli(["plugin", "refresh"])
        try settlePluginsMenu()
        try clickPluginEdit("Busy editor — Main sidebar")
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        let editorID = try unwrap(try editorIDs().first)

        try sendFromComposer("plugin-editor-hold-fixture")
        try waitUntil(timeout: .seconds(20), "The editor turn streams and keeps running.") { fileExists(executable + ".plugin-editor-turn-ready") }
        try waitUntil(timeout: .seconds(10), "The running turn's streamed answer shows in the editor.") { assistantMessage(containing: "Working on the busy plugin.") != nil }
        try assert(runtimeActiveTaskIDs().contains(editorID), "The runtime reports the editor's turn running by its task ID.")
        _ = try waitFor("pause-response-button", timeout: .seconds(5))

        // The bridge's edit returns at once with the same editor while the turn holds its reservation.
        let started = Date()
        let reopened = try unwrap((try runCLI(["plugin", "edit", "--id", "busy-editor"])["result"] as? [String: Any])?["task"] as? [String: Any])
        try assert(Date().timeIntervalSince(started) < 10, "plugin edit does not wait for the editor's running turn.")
        try assert(reopened["id"] as? String == editorID && reopened["status"] as? String == "In Progress", "plugin edit returns the running editor.")

        // From the board, Edit… opens the editor mid-turn instead of waiting for the turn to end.
        try click(waitFor("back-to-board-button"))
        try waitForAbsence("plugin-creation-preview", timeout: .seconds(5))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try settlePluginsMenu()
        try clickPluginEdit("Busy editor — Main sidebar")
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The reopened editor offers Stop for its running turn.") { try self.query("pause-response-button") != nil }
        // The reopened editor follows the running turn: what it streams next shows live.
        try waitUntil(timeout: .seconds(10), "The reopened editor subscribes to its running turn.") {
            ((try? diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "bridge.request.started" && $0["command"] as? String == "conversation.events.subscribe"
                    && ($0["argument.taskID"] as? String)?.caseInsensitiveCompare(editorID) == .orderedSame
            }
        }
        touch(executable + ".plugin-editor-turn-continue")
        try waitUntil(timeout: .seconds(10), "The reopened editor shows the running turn's live output.") { assistantMessage(containing: "Still building the busy plugin.") != nil }
        try assert(try query("pause-response-button") != nil, "The turn is still running.")
        try attach("Plugin editor opened mid-turn")

        // The window's runtime and CPU feeds keep changing while the turn runs; the menu must not
        // be rebuilt for them, or a plugin submenu open under the pointer closes before its click.
        let openEdit = try openPluginSubmenu("Busy editor — Main sidebar", showing: "Edit…")
        try assert(staysTrue(for: 5) { queryAllContains("name:Edit…", bounds: openEdit.bounds) }, "The plugin submenu stays open under the pointer while the editor's turn runs.")
        try keys("Escape")

        // With the editor already open, Edit… keeps it open on the live turn.
        try clickPluginEdit("Busy editor — Main sidebar")
        try assert(staysTrue(for: 3) { ((try? query("plugin-creation-preview")) ?? nil) != nil && assistantMessage(containing: "Still building the busy plugin.") != nil },
                   "Edit… on the open editor never closes it.")
        try assert(try query("pause-response-button") != nil, "The open editor still shows its running turn.")
        try attach("Open plugin editor after Edit mid-turn")

        touch(executable + ".plugin-editor-turn-release")
        try waitUntil(timeout: .seconds(30), "The reply follows in the same conversation.") { transcriptContains("The busy plugin turn finished.") }
        try waitForAbsence("pause-response-button", timeout: .seconds(30))
        try assert(!runtimeActiveTaskIDs().contains(editorID), "The runtime drops the editor once its turn ends.")
        try assert(try editorIDs() == [editorID], "plugin sessions lists the editor once.")

        let draftScript = pluginsFolder.appendingPathComponent(".drafts/plugins/busy-editor/index.js")
        try Data("Playhouse.render(h(Text, {}, 'Unsaved change'));".utf8).write(to: draftScript)
        try cli(["plugin", "discard", "--id", "busy-editor"])
        try assert(try Data(contentsOf: draftScript) == Data(contentsOf: pluginsFolder.appendingPathComponent("busy-editor/index.js")), "Discard resets the saved plugin's draft.")
        try assert(try editorIDs() == [editorID], "Discarding a saved plugin's draft keeps its editor.")
        try click(openPluginSubmenu("Busy editor — Main sidebar", showing: "Delete…"))
        try waitForNativeDialog("Delete the plugin Busy editor?")
        try pressNativeDialogButton("Delete", closing: "Delete the plugin Busy editor?")
        try waitForAbsence("plugin-creation-preview", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Deleting the plugin removes its editor conversation.") { (try? editorIDs().isEmpty) == true }
    }

    // case-contract: test_plugin_editor_opens_long_conversation_with_loader | A plugin editor whose conversation is long opens at once and shows that it is loading until its history arrives: the editor's sixty settled turns, held in Playhouse's own store, are read as the newest page of 80 messages with the 40 before them counted, ending on the newest question and answer, and `plugin edit --id` returns the same editor. While the editor's operation lock is held, as a Save, Discard or starting turn holds it, that history read waits and returns the same page once the lock is released. In the window, the plugin submenu's Edit… opens the editor with its preview while that read waits, and its transcript shows Loading conversation… in place of the empty plugin prompt; once the lock is released the loader goes away and the newest question and answer show. Opening an editor and its loader are Playhouse-owned and provider neutral, so Claude represents both providers.
    func test_plugin_editor_opens_long_conversation_with_loader() throws {
        _ = try installClaudeFixture(named: "claude-fixture-plugin-long-editor")
        func editorIDs() throws -> [String] {
            let sessions = try unwrap((try runCLI(["plugin", "sessions"])["result"] as? [String: Any])?["sessions"] as? [[String: Any]])
            return sessions.filter { $0["authoredPluginID"] as? String == "long-editor" }.compactMap { $0["id"] as? String }
        }
        func settlePluginsMenu() throws {
            try waitUntil(timeout: .seconds(15), "The Plugins menu lists the installed plugin.") {
                try openPluginsMenu()
                let found = pluginsMenuOffers("Long editor — Main sidebar")
                try keys("Escape")
                return found
            }
        }
        try launchApp(defaultParent: fixture.parent.path)
        try cli(["settings", "set-default-provider", "claude"])
        try writeInstalledPlugin("long-editor", source: Self.pluginContextSource, placement: "mainSidebar", name: "Long editor")
        try cli(["plugin", "refresh"])
        try settlePluginsMenu()
        try clickPluginEdit("Long editor — Main sidebar")
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        try sendFromComposer("Start the long plugin.")
        try waitUntil(timeout: .seconds(30), "The editor's first turn answers.") { transcriptContains("OK.") }
        try waitForAbsence("pause-response-button", timeout: .seconds(30))
        let editorID = try unwrap(try editorIDs().first)

        // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
        try assert(terminateAppAndWait(), "Playhouse must stop before its stored history is seeded.")
        try seedLongHistory(editorID)
        try launchApp(defaultParent: fixture.parent.path)
        try settlePluginsMenu()
        // Opening the editor reads its history behind its operation lock, which a Save, Discard or
        // starting turn holds; held here, the read waits and the editor shows that it is loading.
        let operationLock = try LinuxTaskOperationLockBarrier(fixture: self, taskID: editorID.uppercased())
        try clickPluginEdit("Long editor — Main sidebar")
        _ = try waitFor("plugin-creation-preview", timeout: .seconds(10))
        let loader = try waitFor("conversation-history-loading", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: loader) == "Loading conversation…", "The loader reads Loading conversation…: \(accessibleLabelOrValue(of: loader))")
        try assert(try query("empty-conversation") == nil, "A loading editor does not offer the empty plugin prompt.")
        try assert(try transcriptMessage("Long history assistant 60.") == nil, "The history has not arrived while the lock is held.")
        try attach("Plugin editor loading its long conversation")
        try attach("Loading conversation indicator", elementID: "conversation-scroll-view")

        try operationLock.release()
        try waitUntil(timeout: .seconds(20), "The newest answer shows once the history arrives.") { try transcriptMessage("Long history assistant 60.") != nil }
        try waitUntil(timeout: .seconds(5), "The newest question shows above it.") {
            try queryAll("user-message-*", containing: "Long history user 60.").contains { $0.label.contains("Long history user 60.") || ($0.text ?? "").contains("Long history user 60.") }
        }
        try waitForAbsence("conversation-history-loading", timeout: .seconds(5))
        try assert(try query("empty-conversation") == nil, "No empty prompt once the history shows.")
        let transcript = try waitFor("conversation-scroll-view")
        try assert((transcript.value ?? "").hasSuffix(" of 120 messages"), "The editor holds its whole long conversation; value=\(transcript.value ?? "nil").")
        try attach("Plugin editor showing its long conversation")
    }

    // case-contract: test_plugin_surfaces_receive_context_and_host_access | An installed plugin receives its placement's context in Playhouse.props: the plugin and the appearance everywhere, the task with its repositories and context folders in the conversation placements, and the composer's draft and selected text in the composer placement, while the board's sidebar gets no task. `plugin render --plugin <id> --task <id>` renders it headlessly with that real context. Playhouse.bridge runs any bridge command but plugin render against the real store (a rename is seen by a fresh CLI process) and rejects a failing one with its code; Playhouse.ui close, openTask and the composer's setDraft, insertText, replaceSelection and focus are recorded headlessly; a composer call from the board's sidebar and a plugin render call are refused the same way in both hosts; and --task without --plugin or an unknown plugin is refused. In the window a page plugin from the board's sidebar covers the board, reads the real board, and its openTask opens that task without sending anything, keeping the page open behind it, so going back from the task returns to the page; a composer popover plugin opens anchored to its button showing the draft and the selected text, and its replaceSelection replaces the selected text in the composer; a sidebar plugin from the conversation sidebar slides in at the trailing edge showing the task's title and repository, inserts text after the selection, replaces the draft, renames the task, and closes with its close button; and a modal plugin beside the Terminal button opens as a sheet with the task's context and closes itself with Playhouse.ui.close. Every presentation starts with the app's standard modal header (the plugin's icon, its name and a close button) above the plugin's atoms, which bring no padding of their own yet sit inside the presentation's inset, as does the header: 24 points in a page or sheet, 20 in a sidebar, and 16 in a popover, whose header title is smaller than a sheet's.
    func test_plugin_surfaces_receive_context_and_host_access() throws {
        func part(_ surface: String, _ id: String) -> AccessibleElement? { ((try? queryInside(surface, id: id)) ?? []).first }
        func partText(_ surface: String, _ id: String) -> String { pluginText(part(surface, id)) }
        /// Each presentation starts with the standard header and pads the plugin's atoms by its own
        /// inset. GTK draws no title bar over the window's content, so no safe area adds to it.
        @discardableResult
        func assertSurfaceChrome(_ surfaceID: String, name: String, inset: Int, headerFrame: [Int]? = nil, headerChromeTop: Int = 0, _ presentation: String) throws -> AccessibleElement {
            let surface = try waitFor(surfaceID)
            let title = try unwrap(part(surfaceID, "plugin-surface-title"), "\(presentation) title")
            let placement = try unwrap(part(surfaceID, "plugin-placement"), "\(presentation) placement")
            try assert(pluginText(title) == name, "The \(presentation) surface's header shows the plugin's name.")
            try assert(part(surfaceID, "plugin-surface-close") != nil, "The \(presentation) surface's header has its close button.")
            try assert(abs(placement.left - surface.left - inset) <= 2, "A \(presentation) pads the plugin's atoms \(inset) points: \(placement.bounds) in \(surface.bounds)")
            let headerTop = title.top - (headerFrame?[1] ?? surface.top)
            try assert(abs(headerTop - inset - headerChromeTop) <= 2,
                       "A \(presentation) insets its header \(inset) points after its \(headerChromeTop)-point native chrome: title \(title.bounds), surface \(surface.bounds), reference \(headerFrame ?? [])")
            try assert(placement.top > title.bottom, "The \(presentation) surface's atoms start below its header.")
            return title
        }
        try writeInstalledPlugin("context-composer", source: Self.pluginContextSource, placement: "composerActions", presentation: "popover", name: "Context Composer", icon: "textformat")
        try writeInstalledPlugin("context-sidebar", source: Self.pluginContextSource, placement: "conversationSidebar", presentation: "sidebar", name: "Context Sidebar", icon: "sidebar.right")
        try writeInstalledPlugin("context-board", source: Self.pluginContextSource, placement: "mainSidebar", presentation: "page", name: "Context Board", icon: "rectangle.stack")
        try writeInstalledPlugin("context-toolbar", source: Self.pluginContextSource, placement: "conversationToolbar", presentation: "modal", name: "Context Toolbar", icon: "wrench")
        try launchApp(defaultParent: fixture.parent.path)
        let plugins = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        try assert(plugins.allSatisfy { $0["valid"] as? Bool == true }, "\(plugins)")
        let task = try cli(["task", "create", "--title", "Plugin context task", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path])
        let taskID = try unwrap(task["id"] as? String)
        let window = try windowBounds()

        // A page plugin from the board's sidebar: no task, real bridge access, the shared refusals, and openTask.
        let pageID = "plugin-surface-context-board"
        try click(waitFor("plugin-entry-context-board", timeout: .seconds(15)))
        let page = try waitForStableFrame(pageID, timeout: .seconds(10))
        try assert(page.width > window[2] - 4, "The page covers the board from edge to edge: \(page.width) of \(window[2])")
        try assert(page.height > window[3] / 2, "The page covers the board's height.")
        try assert(partText(pageID, "plugin-task") == "no task", "The board's sidebar hands the plugin no task.")
        try click(unwrap(part(pageID, "plugin-count")))
        try waitUntil(timeout: .seconds(10), "Playhouse.bridge reads the real board.") { partText(pageID, "plugin-status") == "tasks: 1" }
        try assertSurfaceChrome(pageID, name: "Context Board", inset: 24, "page")
        try attach("A page plugin from the board's sidebar, after a bridge call")
        try click(unwrap(part(pageID, "plugin-focus")))
        try waitUntil(timeout: .seconds(10), "The board's sidebar has no composer.") { partText(pageID, "plugin-status") == "focus: unavailable" }
        try click(unwrap(part(pageID, "plugin-recursive")))
        try waitUntil(timeout: .seconds(10), "A plugin can't render plugins.") { partText(pageID, "plugin-status") == "render: invalid_argument" }
        try click(unwrap(part(pageID, "plugin-open")))
        try waitForAbsence(pageID, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(15), "openTask opens the task.") { accessibleLabelOrValue(of: try query("task-view-title")) == "Plugin context task" }
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try assert(try queryAll("user-message-*").isEmpty, "openTask sends nothing.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Backlog", "The opened task did not start.")
        try click(waitFor("back-to-board-button"))
        _ = try waitForStableFrame(pageID, timeout: .seconds(10))
        try click(unwrap(part(pageID, "plugin-surface-close")))
        try waitForAbsence(pageID, timeout: .seconds(10))
        try openTask(named: "Plugin context task")
        let composer = try waitFor("message-composer", timeout: .seconds(10))

        // A popover plugin at the start of the composer's toolbar sees the draft and the selection.
        try click(composer)
        try type("make this loud")
        for _ in 0..<4 { try keys("shift+Left") }
        let composerEntry = try waitFor("plugin-entry-context-composer", timeout: .seconds(5))
        try assert(composerEntry.right <= (try waitFor("conversation-plan-button")).left + 1, "Its button sits before the Plan button in the composer's toolbar.")
        try assert(abs((try waitFor("open-skills-button")).midY - (try waitFor("toggle-terminal-button")).midY) <= 2, "A task's only Skills button is the sidebar's, beside the terminal button.")
        try click(composerEntry)
        let popoverID = "plugin-surface-context-composer"
        let popover = try waitForStableFrame(popoverID, timeout: .seconds(10))
        let popoverFrame = try unwrap(try popoverWindowBounds(containing: popover), "The plugin opens in a popover.")
        try assert(popoverFrame[0] <= composerEntry.midX && composerEntry.midX <= popoverFrame[0] + popoverFrame[2],
                   "The popover is anchored over its button: \(popoverFrame) vs \(composerEntry.bounds).")
        try assert(min(abs(popoverFrame[1] - composerEntry.bottom), abs(composerEntry.top - (popoverFrame[1] + popoverFrame[3]))) < 30, "The popover's arrow edge meets its button.")
        try assert(partText(popoverID, "plugin-placement") == "composerActions", "The popover reads its placement.")
        try assert(partText(popoverID, "plugin-version") == "0", "The popover reads its version.")
        try assert(partText(popoverID, "plugin-task") == "Plugin context task", "The popover reads its task.")
        try waitUntil(timeout: .seconds(5), "The plugin sees the draft.") { partText(popoverID, "plugin-draft") == "make this loud" }
        try assert(partText(popoverID, "plugin-selection") == "loud", "The plugin sees the selected text: \(partText(popoverID, "plugin-selection"))")
        try attach("A composer plugin's popover showing the draft and the selected text")
        // GTK's popover draws its arrow and border above the content (macOS's 13-point chrome).
        let popoverTitle = try assertSurfaceChrome(popoverID, name: "Context Composer", inset: 16, headerFrame: popoverFrame, headerChromeTop: popover.top - popoverFrame[1], "popover")
        try assert(popoverTitle.height < 21, "A popover's header uses the smaller 15-point title: \(popoverTitle.bounds)")
        let popoverHeaderHeight = popoverTitle.height
        try attach("A popover plugin's compact header over its padded atoms", elementID: popoverID)
        try click(unwrap(part(popoverID, "plugin-upper")))
        try waitUntil(timeout: .seconds(10), "replaceSelection replaces the selected text in the composer.") { textOf("message-composer") == "make this LOUD" }
        try attach("The composer after the plugin replaced the selection")
        try click(unwrap(part(popoverID, "plugin-close")))
        try waitForAbsence(popoverID, timeout: .seconds(5))

        // A sidebar plugin from the conversation sidebar: the task's context and composer edits.
        let sidebarEntry = try waitFor("plugin-entry-context-sidebar", timeout: .seconds(5))
        try assert(sidebarEntry.name == "Context Sidebar", "The sidebar entry is labelled with the plugin's name.")
        try assert(sidebarEntry.width > 120, "A sidebar placement's button is labeled.")
        try click(sidebarEntry)
        let panelID = "plugin-surface-context-sidebar"
        let panel = try waitForStableFrame(panelID, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "It sits against the window's trailing edge.") { abs((try waitFor(panelID)).right - (window[0] + window[2])) < 4 }
        try assert(abs(panel.width - 360) < 4, "It is a 360-point panel, not a page or a sheet: \(panel.width)")
        try assert(try popoverWindowBounds(containing: panel) == nil, "The panel is in the window, not a popover or sheet.")
        try assert(partText(panelID, "plugin-task") == "Plugin context task", "The panel reads its task.")
        try assert(partText(panelID, "plugin-repositories") == fixture.primary.lastPathComponent, "The panel reads its repository.")
        try assert(partText(panelID, "plugin-draft") == "no composer", "Only the composer placement gets the draft.")
        try assertSurfaceChrome(panelID, name: "Context Sidebar", inset: 20, "sidebar")
        try click(unwrap(part(panelID, "plugin-insert")))
        try waitUntil(timeout: .seconds(10), "insertText inserts after the selection.") { textOf("message-composer") == "make this LOUD!" }
        try click(unwrap(part(panelID, "plugin-set-draft")))
        try waitUntil(timeout: .seconds(10), "setDraft replaces the draft.") { textOf("message-composer") == "fresh draft" }
        try assert(partText(panelID, "plugin-status") == "setDraft: ok", "setDraft answers ok.")
        try click(unwrap(part(panelID, "plugin-rename")))
        try waitUntil(timeout: .seconds(10), "The rename answers.") { partText(panelID, "plugin-status") == "renamed: Renamed by plugin" }
        try assert(try taskRecord(id: taskID)?["title"] as? String == "Renamed by plugin", "The plugin's bridge call renamed the task in the store.")
        try waitUntil(timeout: .seconds(10), "The open task shows the new title.") { accessibleLabelOrValue(of: try query("task-view-title")) == "Renamed by plugin" }
        try attach("A sidebar plugin with the task's context, after editing the draft and renaming the task")
        try attach("A sidebar plugin's inset header and padded atoms", elementID: panelID)
        try click(unwrap(part(panelID, "plugin-surface-close")))
        try waitForAbsence(panelID, timeout: .seconds(5))

        // A modal plugin beside the Terminal button opens as a sheet and closes itself.
        let toolbarEntry = try waitFor("plugin-entry-context-toolbar", timeout: .seconds(5))
        let terminal = try waitFor("toggle-terminal-button")
        try assert(toolbarEntry.right <= terminal.left + 1, "Its icon sits beside the Terminal button.")
        try assert(abs(toolbarEntry.midY - terminal.midY) < 4, "It shares the Terminal button's row.")
        try assert(toolbarEntry.width < 40, "A toolbar entry is only an icon.")
        try click(toolbarEntry)
        let sheetID = "plugin-surface-context-toolbar"
        let sheet = try waitForStableFrame(sheetID, timeout: .seconds(10))
        try assert(partText(sheetID, "plugin-task") == "Renamed by plugin", "The toolbar placement gets the task.")
        try assert(partText(sheetID, "plugin-draft") == "no composer", "The toolbar placement gets no draft.")
        // The surface starts with the app's standard modal header and pads the plugin's atoms, which bring no padding of their own.
        let surfaceTitle = try unwrap(part(sheetID, "plugin-surface-title"))
        let surfaceClose = try unwrap(part(sheetID, "plugin-surface-close"))
        let placement = try unwrap(part(sheetID, "plugin-placement"))
        try assert(pluginText(surfaceTitle) == "Context Toolbar", "The header shows the plugin's name.")
        try assert(surfaceTitle.height > popoverHeaderHeight, "A sheet's header uses the full 19-point title, larger than a popover's.")
        let sheetWindow = try popoverWindowBounds(containing: sheet) ?? sheet.bounds
        try assert(abs(surfaceTitle.top - sheetWindow[1] - 24) <= 2, "The header is inset 24 points from the sheet's top: \(surfaceTitle.bounds) in \(sheetWindow)")
        try assert(surfaceTitle.left - sheet.left > 24 + 16, "The plugin's icon sits before its name, inside the inset.")
        try assert(abs(sheet.right - surfaceClose.right - 24) <= 8, "The close button sits at the trailing inset: \(surfaceClose.bounds)")
        try assert(abs(placement.left - sheet.left - 24) <= 2, "The plugin's atoms are inset 24 points: \(placement.bounds) in \(sheet.bounds)")
        try assert(placement.top > surfaceTitle.bottom + 8, "The plugin's atoms start below the header.")
        try attach("A modal plugin from the sidebar toolbar")
        try attach("A modal plugin's standard header over its padded atoms", elementID: sheetID)
        try click(unwrap(part(sheetID, "plugin-close")))
        try waitForAbsence(sheetID, timeout: .seconds(5))
    }

    // case-contract: test_plugin_fetch_reaches_the_network | Plugins have a fetch(url, options) global that makes HTTP and HTTPS requests from every placement, answered by the same core in the window and in `plugin render`; the cases reach a local fixture server instead of the internet. A fetch on mount shows the server's greeting; a GET resolves with its status, a response header read case-insensitively and a JSON body; a POST sends its method, headers and text body, which the server receives; a 404 resolves with ok false and its text body; a redirect is followed and reported as redirected with the final URL, while a URL with no path is not; a refused connection rejects with network_error; and a non-http URL such as file:// rejects with invalid_argument without any request. `plugin render` records each fetch in hostCalls as net.fetch with its arguments and result, and `plugin refresh` keeps a plugin that fetches on mount valid. In the window a page plugin from the board's sidebar shows the fetched greeting and each button's result.
    func test_plugin_fetch_reaches_the_network() throws {
        let server = try LinuxPluginFetchServer(scripts: scripts)
        defer { withExtendedLifetime(server) {} }
        let source = "var BASE = \"\(server.base)\";\nvar CLOSED = \"\(server.closed)\";\n" + Self.pluginFetchSource
        try writeInstalledPlugin("fetcher", source: source, placement: "mainSidebar", presentation: "page", name: "Fetcher", icon: "network")
        try launchApp(defaultParent: fixture.parent.path)
        let plugins = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        try assert(plugins.filter { $0["builtIn"] as? Bool != true }.map { $0["valid"] as? Bool } == [true], "A plugin that fetches on mount stays valid: \(plugins)")

        try click(waitFor("plugin-entry-fetcher", timeout: .seconds(15)))
        let pageID = "plugin-surface-fetcher"
        _ = try waitForStableFrame(pageID, timeout: .seconds(10))
        func text(_ id: String) -> String { pluginText(((try? queryInside(pageID, id: id)) ?? []).first) }
        try waitUntil(timeout: .seconds(15), "The plugin's fetch on mount reaches the server from the window.") { text("fetch-greeting") == "hello from the fixture" }
        func press(_ testID: String, expecting expected: String, _ message: String) throws {
            try click(unwrap(try queryInside(pageID, id: testID).first, testID))
            try waitUntil(timeout: .seconds(15), "\(message) Status: \(text("fetch-status"))") { text("fetch-status") == expected }
        }
        try press("fetch-get", expecting: "200 playhouse hello from the fixture", "A GET resolves with its status, a header and a JSON body.")
        try attach("A plugin page showing what it fetched from the network")
        try press("fetch-post", expecting: #"POST secret {"n":1}"#, "A POST sends its method, header and body to the server.")
        try attach("The plugin's POST, echoed back by the server")
        try press("fetch-missing", expecting: "404 false nothing here", "A 404 resolves with ok false and its text.")
        try press("fetch-redirect", expecting: "true greeting 200", "A redirect is followed.")
        try press("fetch-bare", expecting: "false 404", "A URL with no path is not reported as redirected.")
        try press("fetch-refused", expecting: "error: network_error", "A refused connection rejects with network_error.")
        try attach("A plugin's fetch to a closed port rejected with network_error")
        try press("fetch-file", expecting: "error: invalid_argument", "A file URL is refused.")
        try attach("A plugin's fetch refused for a file URL")
    }

    // case-contract: test_plugin_image_atom_loads_caches_and_falls_back | An Image atom shows a picture its window loads natively from its url. An installed page plugin's circular 48-point Image of a PNG served over http from 127.0.0.1 draws the picture's red and blue halves clipped to a circle and is one accessibility element with its label, a 64 by 32 file:// Image draws the same PNG from the plugin's folder with its corners rounded, an unlabeled Image of the same URL is decorative (hidden from accessibility), and an Image whose URL answers with something that isn't a picture, or whose server refuses the connection, draws its placeholder symbol instead, with no plugin error. The window loads the served picture once: the copies mounted together share one request, and a second copy mounted by a re-render (the readout reads Copies: 2) and the page closed and opened again draw it with no further request to the server, which marks it no-store; the failed URL isn't asked for again at once either. The Plugin Catalog's Image page draws a data:image picture filled (covering its 64-point square, cropped), fitted (letterboxed inside it), clipped to a circle and with rounded corners, shows the failing URL's placeholder symbol, and keeps its unlabeled Image out of accessibility. `plugin render` reports the plugin's Image nodes and their props (url, size, width and height, circle, cornerRadius, contentMode, placeholder, label) without loading any picture, the added copy is one commit that creates one Image and changes the readout, and the catalog page renders without errors. An Image url that isn't an absolute https, http, file or data:image URL (ftp, a relative path, a data URL of text, an https URL with no host), a missing url, a mistyped size, circle or contentMode, a child, or an event is reported in errors with exit 1, naming the prop and what is wrong.
    func test_plugin_image_atom_loads_caches_and_falls_back() throws {
        let server = try LinuxPluginFetchServer(scripts: scripts)
        defer { withExtendedLifetime(server) {} }
        try writeInstalledPlugin("avatars", source: nil, placement: "mainSidebar", presentation: "page", name: "Avatars", icon: "person.2")
        let picture = pluginsFolder.appendingPathComponent("avatars/avatar.png")
        try LinuxPluginFetchServer.avatarPNG.write(to: picture)
        let source = "var BASE = \"\(server.base)\";\nvar CLOSED = \"\(server.closed)\";\nvar FILE = \"\(picture.absoluteString)\";\n" + Self.pluginImageSource
        try source.write(to: pluginsFolder.appendingPathComponent("avatars/index.js"), atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path)
        let plugins = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        try assert(plugins.filter { $0["builtIn"] as? Bool != true }.map { $0["valid"] as? Bool } == [true], "A plugin of Images is valid: \(plugins)")

        // The picture's red left half and blue right half, which a placeholder never shows.
        let red = [229, 72, 77], blue = [62, 99, 221]
        func near(_ id: String, x: Double, y: Double, _ expected: [Int]) -> Bool {
            guard let element = (try? query(id)) ?? nil, let color = try? screenPixels(element, [[x, y]]).first else { return false }
            return zip(color, expected).allSatisfy { abs($0 - $1) <= 30 }
        }
        func showsPicture(_ id: String) -> Bool { near(id, x: 0.3, y: 0.5, red) && near(id, x: 0.7, y: 0.5, blue) }
        func showsNoPicture(_ id: String) -> Bool { [0.3, 0.5, 0.7].allSatisfy { !near(id, x: $0, y: 0.5, red) && !near(id, x: $0, y: 0.5, blue) } }
        // The placeholder symbol: a share of the middle's pixels clearly darker or lighter than the
        // faint fill above the symbol, which a plain fill or nothing at all doesn't draw.
        func drawsSymbol(_ id: String) -> Bool {
            guard let element = (try? query(id)) ?? nil else { return false }
            let grid = stride(from: 0.25, to: 0.75, by: 0.05).flatMap { y in stride(from: 0.25, to: 0.75, by: 0.05).map { [$0, y] } }
            guard let colors = try? screenPixels(element, [[0.5, 0.125]] + grid), let fill = colors.first else { return false }
            func luminance(_ c: [Int]) -> Double { (0.3 * Double(c[0]) + 0.59 * Double(c[1]) + 0.11 * Double(c[2])) / 255 }
            let marked = colors.dropFirst().filter { abs(luminance($0) - luminance(fill)) > 0.15 }.count
            return Double(marked) / Double(colors.count - 1) > 0.03
        }

        try click(waitFor("plugin-entry-avatars", timeout: .seconds(15)))
        _ = try waitForStableFrame("plugin-surface-avatars", timeout: .seconds(10))
        let avatar = try waitFor("image-remote-1", timeout: .seconds(10))
        try assert(avatar.name == "Avatar 1", "A labeled Image is one accessibility element with its label: \(avatar.name)")
        try assert(abs(avatar.width - 48) <= 1 && abs(avatar.height - 48) <= 1, "The avatar is 48 points: \(avatar.bounds)")
        try waitUntil(timeout: .seconds(15), "The window loads the served PNG over http.") { showsPicture("image-remote-1") }
        try assert(!near("image-remote-1", x: 0.06, y: 0.06, red) && !near("image-remote-1", x: 0.94, y: 0.06, blue), "circle clips the picture's corners.")
        try assert(server.requests(to: "/avatar.png") == 1, "The served picture is requested once: \(server.requests(to: "/avatar.png"))")

        let onDisk = try waitFor("image-file", timeout: .seconds(10))
        try assert(abs(onDisk.width - 64) <= 1 && abs(onDisk.height - 32) <= 1, "The file picture is 64 by 32: \(onDisk.bounds)")
        try waitUntil(timeout: .seconds(10), "A file:// Image draws the PNG from the plugin's folder.") { showsPicture("image-file") }
        try assert(!near("image-file", x: 0.01, y: 0.02, red), "cornerRadius rounds the picture's corners.")
        try assert(try query("image-decorative") == nil, "An Image without a label is decorative: hidden from accessibility.")

        _ = try waitFor("image-broken", timeout: .seconds(10))
        _ = try waitFor("image-refused")
        try waitUntil(timeout: .seconds(10), "The window asked for the URL that isn't a picture.") { server.requests(to: "/not-an-image.png") == 1 }
        try assert(staysTrue(for: 2) { showsNoPicture("image-broken") && showsNoPicture("image-refused") },
                   "A response that isn't a picture, and a refused connection, leave the placeholder.")
        try assert(drawsSymbol("image-broken") && drawsSymbol("image-refused"), "The failed Images draw their placeholder symbol.")
        try assert(try query("plugin-error") == nil && query("plugin-node-error") == nil, "A failed load is not a plugin or node error.")
        try attach("Image atoms: an http avatar clipped to a circle, a file picture and two placeholders")
        try attach("Image atoms close up: avatar, file picture and placeholders", elementID: "image-plugin")

        try click(waitFor("image-add-copy"))
        _ = try waitFor("image-remote-2", timeout: .seconds(10))
        try assert(pluginText(try query("image-copies")) == "Copies: 2", "The readout counts two copies.")
        try waitUntil(timeout: .seconds(10), "The copy draws the cached picture.") { showsPicture("image-remote-2") }
        try assert(showsPicture("image-remote-1"), "The first copy keeps its picture through the re-render.")
        try assert(server.requests(to: "/avatar.png") == 1, "Neither the re-render nor the new copy loads the picture again.")
        try attach("Image atoms after a second copy of the avatar mounted from the cache")
        try attach("Image atoms close up: two copies of the cached avatar", elementID: "image-plugin")

        try click(waitFor("plugin-surface-close"))
        try waitForAbsence("plugin-surface-avatars", timeout: .seconds(10))
        try click(waitFor("plugin-entry-avatars"))
        _ = try waitForStableFrame("plugin-surface-avatars", timeout: .seconds(10))
        _ = try waitFor("image-remote-1", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The reopened page draws the picture.") { showsPicture("image-remote-1") }
        try assert(server.requests(to: "/avatar.png") == 1, "Reopening the page loads nothing again; the server marked it no-store, so the memory cache answered.")
        try assert(staysTrue(for: 2) { server.requests(to: "/not-an-image.png") <= 1 }, "A failed load is remembered, so reopening doesn't ask again at once.")

        try click(waitFor("plugin-surface-close"))
        try waitForAbsence("plugin-surface-avatars", timeout: .seconds(10))
        try openCatalogAtomPage("Image")
        _ = try waitFor("image-fill", timeout: .seconds(10))
        _ = try waitFor("image-fit")
        _ = try waitFor("image-circle")
        try assert(try query("plugin-error") == nil, "The Image page renders without a plugin error.")
        try assert(abs((try waitFor("image-fill")).width - 64) <= 1, "The filled Image is 64 points wide.")
        try waitUntil(timeout: .seconds(10), "The data:image picture draws.") { showsPicture("image-fill") && showsPicture("image-fit") && showsPicture("image-circle") }
        try assert(near("image-fill", x: 0.3, y: 0.08, red), "fill covers the square, cropping the picture's sides.")
        try assert(!near("image-fit", x: 0.3, y: 0.08, red), "fit letterboxes the 2:1 picture inside the square.")
        try assert(!near("image-circle", x: 0.06, y: 0.06, red), "circle clips the corners.")
        try assert(showsPicture("image-rounded") && !near("image-rounded", x: 0.02, y: 0.02, red), "cornerRadius rounds the corners.")
        try waitUntil(timeout: .seconds(10), "A URL that fails shows its placeholder symbol.") { drawsSymbol("image-failed") && showsNoPicture("image-failed") }
        try assert(try query("image-decorative-catalog") == nil, "The unlabeled Image is decorative.")
        try attach("Plugin Catalog — Image page: fill, fit, circle, rounded and a failed URL")
        try attach("Plugin Catalog — Image page close up", elementID: "image-page")
    }

    // case-contract: test_plugin_task_card_placement_events_and_throttle | A plugin installed at the taskItem placement (inline or as a button) is valid and runs with its card's task as `props.task`. Playhouse.on delivers app events to a plugin's listeners: task.statusChanged with {taskID, from, to} when its task moves between columns, app.focus when the app comes to the front, and plugin.stateChanged with {pluginID, key, value} when a saved value changes; `plugin render --event @<name>[:json]` reports how many listeners heard each, and the function Playhouse.on returns stops listening. Playhouse.throttle(fn, seconds) runs the first call at once and collapses the calls made within its cooldown into one trailing call with the latest arguments when the cooldown ends. `plugin event <name> [--payload <json>]` hands an app event to the built-in plugins' services; an unknown name is invalid_argument and a payload that is not a JSON object is a usage error. In the window, an installed task card plugin renders on every card, a Backlog card included, in the bottom row beside the built-in mode pill, which a Backlog card in a repository shows too so its mode can be preset (with no other pull request controls yet; with an installed plugin showing, the Backlog card keeps that row below its time), shows its task's status, hears the task move to Review and probes through its throttle, and probes through it again when the app comes back to the front (the window's app.focus), repeated focuses within its cooldown collapsing into at most two probes; a task card plugin with a button opens a popover showing its card's task. Only a task card's plugin may call ui.moveTask (which moves its task as dragging the card does) and ui.alert (which shows the board's alert); from the conversation sidebar or the board's sidebar they are unavailable, and so is the composer from a task card, the same in `plugin render`, which records each call in hostCalls, and in the window. The Plugins menu lists the card's built-ins, and disabling the built-in Pull request mode removes the card's mode pill while installed task card plugins stay, until it is enabled again. A turn's move of its task, on Codex and on Claude, is published to the services from the provider's own callbacks, and no move is dropped. Plugins have no ui.resolveConflicts any more (Green mode fixes pull request conflicts): `typeof Playhouse.ui.resolveConflicts` is undefined in `plugin render` and in the window.
    func test_plugin_task_card_placement_events_and_throttle() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try writeInstalledPlugin("card-probe", source: Self.taskCardPluginSource, placement: "taskItem", presentation: "inline", name: "Card Probe", icon: "eye")
        try writeInstalledPlugin("card-button", source: Self.taskCardButtonSource, placement: "taskItem", presentation: "popover", name: "Card Button", icon: "tag")
        try writeInstalledPlugin("sidebar-button", source: Self.taskCardButtonSource, placement: "conversationSidebar", presentation: "popover", name: "Sidebar Button", icon: "tag")
        try writeInstalledPlugin("board-button", source: Self.taskCardButtonSource, placement: "mainSidebar", presentation: "popover", name: "Board Button", icon: "tag")
        let claudeEnvironment = try installClaudeFixture(named: "claude-fixture-ui-card-move")
        try launchApp(defaultParent: fixture.parent.path)
        let refreshed = try unwrap((try runCLI(["plugin", "refresh"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        for (pluginID, presentation) in [("card-probe", "inline"), ("card-button", "popover")] {
            let plugin = try unwrap(refreshed.first { $0["id"] as? String == pluginID })
            try assert(plugin["placement"] as? String == "taskItem", "\(plugin)")
            try assert(plugin["presentation"] as? String == presentation, "\(plugin)")
            try assert(plugin["valid"] as? Bool == true, "\(plugin)")
        }
        func contains(_ outer: AccessibleElement, _ inner: AccessibleElement) -> Bool {
            outer.left <= inner.left && inner.right <= outer.right && outer.top <= inner.top && inner.bottom <= outer.bottom
        }

        // In a repository, so the started card has the built-in pull request controls.
        try cli(["task", "create", "--title", "Task card plugin", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let taskID = try taskID(named: "Task card plugin")
        let cardID = "task-card-\(taskID)", rowID = "task-card-plugins-\(taskID)"
        _ = try waitFor(cardID, timeout: .seconds(10))
        func inRow(_ id: String) -> AccessibleElement? { inside(rowID, id) }
        func rowText(_ id: String) -> String { pluginText(inRow(id)) }
        try waitUntil(timeout: .seconds(10), "An installed task card plugin shows on every card, a Backlog one too.") { inRow("plugin-surface-card-probe") != nil }
        try waitUntil(timeout: .seconds(10), "The Backlog card's plugin gets its task: \(rowText("card-status"))") { rowText("card-status") == "Backlog" }
        try waitUntil(timeout: .seconds(10), "A Backlog card in a repository shows the mode pill beside the plugin, so its mode can be preset.") { inRow("task-pr-mode-\(taskID)") != nil }
        try assert(try query("task-create-pr-\(taskID)") == nil, "A Backlog card has no other built-in pull request controls yet.")
        // With an installed plugin showing, a Backlog card keeps its plugins on their own row below the time.
        let backlogTime = try waitFor("task-created-time-\(taskID)")
        let backlogSurface = try unwrap(inRow("plugin-surface-card-probe"), "the Backlog card's plugin")
        try assert(backlogSurface.top >= backlogTime.bottom, "A Backlog card with an installed plugin keeps its plugins below the time: plugin \(backlogSurface.bounds), time \(backlogTime.bounds)")
        try attach("Task card plugin on a Backlog card", elementID: cardID)
        // Manual mode: the move to Review below opens no pull request.
        try cli(["plugin", "state", "--id", "pull-request-mode", "--key", taskID, "--value", #""manual""#])

        // Started, the card's bottom row runs the plugin with its task.
        try assert(try runCLI([
            "conversation", "send", taskID, "--message", "Please ask your questions.", "--mode", "plan",
            "--answer", "color=Blue", "--answer", "token=fixture-secret",
        ])["ok"] as? Bool == true, "The planning turn runs.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The turn waits for a response.")
        try waitUntil(timeout: .seconds(10), "A started task's card renders the task card plugin in its bottom row.") { inRow("plugin-surface-card-probe") != nil }
        try assert(try query("plugin-entry-card-probe") == nil, "An inline task card plugin has no entry button.")
        try waitUntil(timeout: .seconds(10), "The plugin gets its card's task: \(rowText("card-status"))") { rowText("card-status") == "Waiting Response" }
        try waitUntil(timeout: .seconds(10), "The started card shows the built-in mode pill.") { inRow("task-pr-mode-\(taskID)") != nil }
        let surface = try unwrap(inRow("plugin-surface-card-probe")), modePill = try unwrap(inRow("task-pr-mode-\(taskID)"))
        try assert(surface.top >= (try waitFor("task-title-\(taskID)")).bottom, "The plugin row sits below the card's title.")
        try assert(surface.top < modePill.bottom && modePill.top < surface.bottom,
                   "The plugin sits in the same row as the built-in pull request controls: \(surface.bounds) vs \(modePill.bounds)")
        let card = try waitFor(cardID)
        try assert(contains(card, modePill) && contains(card, surface), "Both are inside the card.")
        try attach("Task card plugin in a Waiting Response card's bottom row", elementID: cardID)

        // The card's controls are built-in plugins: disabling the mode pill's removes it, and the installed plugin stays.
        try openPluginsMenu()
        _ = try pluginsMenuRow("Pull requests — Task card")
        try keys("Escape")
        try clickInstalledPluginAction("Disable", pluginRow: "Pull request mode — Task card")
        try waitUntil(timeout: .seconds(10), "Disabling the built-in Pull request mode removes the card's mode pill.") { inRow("task-pr-mode-\(taskID)") == nil }
        try assert(inRow("plugin-surface-card-probe") != nil, "The installed task card plugin stays.")
        try attach("Task card with the Pull request mode built-in disabled", elementID: cardID)
        try cli(["plugin", "enable", "--id", "pull-request-mode"])
        try waitUntil(timeout: .seconds(10), "Enabling it brings the mode pill back.") { inRow("task-pr-mode-\(taskID)") != nil }

        // A task card plugin with a button opens with its card's task.
        try waitUntil(timeout: .seconds(10), "A popover task card plugin has an entry button on the card.") { inRow("plugin-entry-card-button") != nil }
        // The returning pill re-lays out the card's bottom row; a click sent meanwhile lands on the
        // card and opens its task instead.
        try click(waitForStableFrame("plugin-entry-card-button"))
        try waitUntil(timeout: .seconds(10), "The popover gets its card's task: \(pluginText(try? query("button-task")))") {
            pluginText(try query("button-task")) == "Task card plugin"
        }
        try assert(pluginText(try query("button-api")) == "resolveConflicts: undefined", "Plugins have no ui.resolveConflicts: Green mode fixes pull request conflicts.")
        try attach("Task card plugin opened from its card button")
        // The board answers a card plugin's alert; a task card has no composer.
        try click(waitForStableFrame("button-compose"))
        try waitUntil(timeout: .seconds(5), "A task card has no composer: \(pluginText(try? query("button-result")))") {
            pluginText(try query("button-result")) == "composer: unavailable"
        }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The composer click reached no other button, such as moveTask.")
        try click(waitFor("button-alert"))
        let message = try waitForAlertMessage(timeout: .seconds(10))
        try assert(textShown("Card plugin alert"), "ui.alert from a card plugin shows the board's alert.")
        try assert(message == "Raised from the task card.", "The alert shows the plugin's message: \(message)")
        try attach("A task card plugin's ui.alert")
        try dismissAlertButton("OK")
        try waitForAbsence("alert", timeout: .seconds(5))
        // The board's alert can close the popover behind it; on GTK, where a popover stays above
        // every window, the popover always closes first. Reopened, the plugin renders afresh.
        try assert(try query("button-task") == nil, "The card plugin's popover closed for the alert, which it would otherwise cover.")
        try click(waitForStableFrame("plugin-entry-card-button"))
        try waitUntil(timeout: .seconds(5), pluginText(try? query("button-result"))) {
            try query("button-task") != nil && pluginText(try query("button-result")) == "idle"
        }

        // ui.moveTask moves the card's task as dragging it does; the move to Review reaches the
        // inline plugin as task.statusChanged, which probes through its throttle. The plugin keeps
        // running as its card changes columns, so it counts on from the earlier moves' probes.
        func probeCount(_ id: String) -> Int { Int(rowText(id).split(separator: " ").last ?? "") ?? -1 }
        let probesBeforeMove = probeCount("card-probes")
        try assert(probesBeforeMove >= 0, rowText("card-probes"))
        try click(waitFor("button-move"))
        try waitUntil(timeout: .seconds(10), "ui.moveTask moves the card's task to Review.") { try self.taskRecord(id: taskID)?["status"] as? String == "Review" }
        if try query("button-task") != nil { try keys("Escape") }
        try waitForAbsence("button-task", timeout: .seconds(5))
        // The card now sits in the Review column, which may be scrolled off the board.
        _ = try revealOnBoard(cardID)
        try waitUntil(timeout: .seconds(10), "The plugin hears its task move between columns: \(rowText("card-log"))") { rowText("card-log").contains("Waiting Response to Review") }
        try waitUntil(timeout: .seconds(10), "The card's plugin reads Review.") { rowText("card-status") == "Review" }
        // An earlier move's probe may hold the 10-second cooldown; the move's call then runs when it ends.
        // That earlier probe can itself be a trailing call still due when the count was read, so the
        // move's own probe is the one logged after it.
        try waitUntil(timeout: .seconds(15), rowText("card-log")) { rowText("card-log").contains("Waiting Response to Review, probe move") }
        try assert(probeCount("card-probes") > probesBeforeMove, "The throttled probe ran: \(rowText("card-probes"))")
        try attach("Task card plugin heard the move to Review", elementID: cardID)
        // Coming back to the front reaches the card's plugin as app.focus. Three focuses within the
        // throttle's 10-second cooldown probe at most twice: once at once (unless the move's probe
        // still holds the cooldown) and once, with the latest call, when the cooldown ends.
        let focusesBefore = probeCount("card-focus")
        let focusStart = Date()
        try activateOtherAppThenReturn()
        try activateOtherAppThenReturn()
        try activateOtherAppThenReturn()
        try assert(Date().timeIntervalSince(focusStart) < 10, "The three focuses land within one cooldown.")
        try waitUntil(timeout: .seconds(15), "The window hands app.focus to the card's plugin: \(rowText("card-log"))") { probeCount("card-focus") > focusesBefore }
        Thread.sleep(forTimeInterval: max(0, 11 - Date().timeIntervalSince(focusStart)))
        try assert(probeCount("card-focus") <= focusesBefore + 2, "The throttle collapses the three focuses: \(rowText("card-log"))")
        try assert(probeCount("card-focus") >= focusesBefore + 1, "A focus probed: \(rowText("card-log"))")
        try attach("Task card plugin probed on focus through its throttle", elementID: cardID)
        try attach("Board with a task card plugin")

        // Only a task card's plugin may move a task or raise an alert:
        // from the board's sidebar and the conversation sidebar the window refuses them.
        func assertCardOnlyCallsRefused(_ surfaceID: String, _ context: String) throws {
            for (button, label) in [("button-move", "moveTask"), ("button-alert", "alert")] {
                try click(unwrap(inside(surfaceID, button), button))
                try waitUntil(timeout: .seconds(5), "\(context) refuses \(label): \(pluginText(inside(surfaceID, "button-result")))") {
                    pluginText(inside(surfaceID, "button-result")) == "\(label): unavailable"
                }
            }
            try assert(try query("alert") == nil, "\(context) raises no alert.")
        }
        try click(waitFor("plugin-entry-board-button", timeout: .seconds(10)))
        let boardPopoverID = "plugin-surface-board-button"
        let boardPopover = try waitForStableFrame(boardPopoverID, timeout: .seconds(10))
        try assert(try popoverWindowBounds(containing: boardPopover) != nil, "The board's sidebar plugin opens in a popover.")
        try assertCardOnlyCallsRefused(boardPopoverID, "The board's sidebar")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The refused move moved nothing.")
        try attach("Card-only calls refused from the board's sidebar", elementID: boardPopoverID)
        try keys("Escape")
        try waitForAbsence(boardPopoverID, timeout: .seconds(5))

        try openTask(named: "Task card plugin")
        try waitUntil(timeout: .seconds(15), "The task opens.") { accessibleLabelOrValue(of: try query("task-view-title")) == "Task card plugin" }
        try click(waitFor("plugin-entry-sidebar-button", timeout: .seconds(10)))
        let sidebarPopoverID = "plugin-surface-sidebar-button"
        let sidebarPopover = try waitForStableFrame(sidebarPopoverID, timeout: .seconds(10))
        try assert(try popoverWindowBounds(containing: sidebarPopover) != nil, "The conversation sidebar plugin opens in a popover.")
        try assert(pluginText(inside(sidebarPopoverID, "button-task")) == "Task card plugin", "The sidebar popover gets its task.")
        try assertCardOnlyCallsRefused(sidebarPopoverID, "The conversation sidebar")
        try attach("Card-only calls refused from the conversation sidebar", elementID: sidebarPopoverID)
        try keys("Escape")
        try waitForAbsence(sidebarPopoverID, timeout: .seconds(5))

        // A turn's end moves its task on whichever provider ran it, from the provider's
        // own callbacks; each move still reaches the services, none dropped.
        func published(_ id: String, to: String) throws -> Bool {
            try diagnosticEvents().contains {
                $0["event"] as? String == "plugin.event.published" && $0["name"] as? String == "task.statusChanged"
                    && $0["taskID"] as? String == id && $0["to"] as? String == to
            }
        }
        try assert(try published(taskID, to: "Waiting Response"), "The Codex turn's move is published to the services.")
        let claudeTaskID = try unwrap(try cli([
            "task", "create", "--title", "Task card Claude move", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", claudeTaskID, "--message", "Tell me a story."], extraEnvironment: claudeEnvironment)
        try waitUntil(timeout: .seconds(30), "The Claude turn moves its task to Review.") { try self.taskRecord(id: claudeTaskID)?["status"] as? String == "Review" }
        try assert(try published(claudeTaskID, to: "Review"), "The Claude turn's move to Review is published to the services.")
        try assert(try diagnosticEvents().filter { $0["event"] as? String == "plugin.event.dropped" }.isEmpty, "No move is dropped for want of its request.")
    }
}

extension LinuxUIFixture {
    static let cases31: [String: LinuxUICase] = [
        "test_plugin_done_archive_renders_from_atoms_like_native": { try $0.test_plugin_done_archive_renders_from_atoms_like_native() },
        "test_plugin_token_stats_renders_from_atoms_like_native": { try $0.test_plugin_token_stats_renders_from_atoms_like_native() },
        "test_plugin_add_mode_toggles_and_shows_placeholders": { try $0.test_plugin_add_mode_toggles_and_shows_placeholders() },
        "test_plugin_enable_disable_and_builtins": { try $0.test_plugin_enable_disable_and_builtins() },
        "test_plugin_install_refresh_and_delete": { try $0.test_plugin_install_refresh_and_delete() },
        "test_plugin_draft_versions_and_restore": { try $0.test_plugin_draft_versions_and_restore() },
        "test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it": { try $0.test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it() },
        "test_plugin_authoring_task_starts_with_placement_and_skill": { try $0.test_plugin_authoring_task_starts_with_placement_and_skill() },
        "test_plugin_authoring_codex_instructions_resume": { try $0.test_plugin_authoring_codex_instructions_resume() },
        "test_plugin_editor_reattaches_after_daemon_restart": { try $0.test_plugin_editor_reattaches_after_daemon_restart() },
        "test_plugin_edit_opens_editor_mid_turn": { try $0.test_plugin_edit_opens_editor_mid_turn() },
        "test_plugin_editor_opens_long_conversation_with_loader": { try $0.test_plugin_editor_opens_long_conversation_with_loader() },
        "test_plugin_surfaces_receive_context_and_host_access": { try $0.test_plugin_surfaces_receive_context_and_host_access() },
        "test_plugin_fetch_reaches_the_network": { try $0.test_plugin_fetch_reaches_the_network() },
        "test_plugin_image_atom_loads_caches_and_falls_back": { try $0.test_plugin_image_atom_loads_caches_and_falls_back() },
        "test_plugin_task_card_placement_events_and_throttle": { try $0.test_plugin_task_card_placement_events_and_throttle() },
    ]
}
