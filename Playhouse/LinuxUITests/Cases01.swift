import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases01.swift.
extension LinuxUIFixture {
    // case-contract: test_service_reports_bridge_version | Playhouse opens one main board window titled with its worktree label; its 32-point title bar shows that title, the board's header starts right below it with no row between them, and the app's own commands (Plugins, Debug and Settings) sit in the macOS menu bar or, on Linux, in that title bar beside the desktop's window buttons, with no window-manager frame around the window. It displays the transparent theater logo in the board header, drawn from the catalog's vector SVG at the header's size, keeps a fixed standard-width (216-point) Kanban sidebar, 8% wider than its previous 200-point width and left of the columns while they scroll, and places its Scheduled Tasks button inside the sidebar below the full logo header. The board's columns start at its top, just below the header instead of centering in a board taller than they are; they center across a board wider than they are and start just right of the sidebar in a narrower one. The Dock AppIcon uses the same foreground artwork on a solid #2C2F36 background, and the bridge reports API version 1.
    func test_service_reports_bridge_version() throws {
        try launchBoardWhileDecodingLogo()
        // A popup the launch shows for a moment (a help tag under the pointer) is a window of the app
        // too, so the count is read once it holds one window; one that stays is named in the failure.
        var windows: [String] = []
        let oneWindow = (try? waitUntil(timeout: .seconds(5), "Playhouse shows one window.") {
            windows = try self.appWindowIDs()
            return windows.count == 1
        }) != nil
        try assert(oneWindow, "Playhouse should open one board window on launch: \(windows.map { ($0, (try? xWindowFrame($0)) ?? []) }).")
        _ = try waitFor("board-title", timeout: .seconds(15))
        _ = try waitFor("name:Playhouse logo", timeout: .seconds(5))
        let sidebarElement = try waitFor("name:Kanban sidebar", timeout: .seconds(5))
        let scheduledTasksButton = try waitFor("plugin-entry-scheduled-tasks")
        try assert(abs(sidebarElement.width - 216) <= 2, "The Kanban sidebar should be 216 points wide: \(sidebarElement.bounds)")
        try assert(scheduledTasksButton.enabled, "The Scheduled Tasks button should be hittable.")
        try assert(contains(sidebarElement, scheduledTasksButton), "The Scheduled Tasks button should be inside the sidebar.")
        try assert(sidebarElement.top >= (try waitFor("name:Kanban header")).bottom, "The sidebar should begin below the full logo header.")
        let sidebar = sidebarElement.bounds
        let backlog = try waitFor("column-backlog")
        try assert(sidebarElement.right < backlog.left, "The sidebar should stay left of the board columns.")
        // The window opens wider than the columns on the test screen, so they center across it.
        let boardViewport = try waitFor("board-columns-scroll-view")
        let review = try waitFor("column-review", timeout: .seconds(5))
        try assert(abs((backlog.left - boardViewport.left) - (boardViewport.right - review.right)) <= 4,
                   "In a board wider than its columns, they should center: board=\(boardViewport.bounds), backlog=\(backlog.bounds), review=\(review.bounds).")
        try attach("board-columns-center-in-wide-board")
        // At the window's minimum width the board is narrower than its columns, which then scroll.
        try narrowWindowToMinimumWidth()
        try waitUntil(timeout: .seconds(5), "In a board narrower than its columns, they should start just right of the sidebar.") {
            abs((try waitFor("column-backlog")).left - (sidebar[0] + sidebar[2]) - 31) <= 4
        }
        let narrowedBacklog = try waitFor("column-backlog")
        let narrowedSidebar = try waitFor("name:Kanban sidebar").bounds
        try assert(narrowedSidebar == sidebar, "Narrowing the window should not move or resize the sidebar: \(narrowedSidebar) vs \(sidebar).")
        let backlogColumnStartX = narrowedBacklog.left
        let viewport = try waitFor("board-columns-scroll-view")
        // A horizontal wheel scroll, as XCUITest's swipeLeft moves the columns left.
        try horizontalScroll(over: viewport, clicks: 12)
        try waitUntil(timeout: .seconds(5), "The board columns should scroll horizontally.") {
            (try query("column-backlog")).map { $0.left < backlogColumnStartX } ?? true
        }
        try assert(try waitFor("name:Kanban sidebar").bounds == sidebar, "Scrolling the board columns should not move the sidebar.")
        try assertPlayhouseLogoArtwork()
        try horizontalScroll(over: viewport, clicks: -12)
        try waitUntil(timeout: .seconds(3), "Scrolling back should return the columns to their start.") {
            abs((try waitFor("column-backlog")).left - backlogColumnStartX) <= 2
        }
        // The empty columns are shorter than the board, which used to center them vertically.
        let settledBacklog = try waitFor("column-backlog")
        let settledViewport = try waitFor("board-columns-scroll-view")
        try assert(settledViewport.height > settledBacklog.height + 22 + 28 + 8,
                   "The board should be taller than its empty columns, so centering them would show: board=\(settledViewport.bounds), backlog=\(settledBacklog.bounds).")
        try assert(abs(settledBacklog.top - sidebar[1] - 22) <= 4,
                   "The columns should start just below the header, not centered in the board's height: backlog=\(settledBacklog.bounds), sidebar=\(sidebar).")
        try assert(abs(settledBacklog.left - (sidebar[0] + sidebar[2]) - 31) <= 4,
                   "In a board narrower than its columns, they should start just right of the sidebar: backlog=\(settledBacklog.bounds), sidebar=\(sidebar).")
        try attach("board-columns-start-below-header-beside-sidebar")
        // The assets the Linux app ships beside its executable: the header logo and the desktop
        // entry's icon (the macOS Dock AppIcon's counterpart), staged from the same artwork.
        let assets = URL(fileURLWithPath: try unwrap(app.executableURL?.path, "app path")).deletingLastPathComponent()
            .appendingPathComponent("Assets", isDirectory: true)
        // The header logo is the catalog's vector SVG, which GTK renders at the header's size, and no
        // bitmap the app would read in its place.
        let headerLogo = try Data(contentsOf: assets.appendingPathComponent("PlayhouseLogo.svg"))
        let sourceLogo = try Data(contentsOf: sourceCheckout.appendingPathComponent("Playhouse/Assets.xcassets/PlayhouseLogo.imageset/PlayhouseLogo.svg"))
        try assert(headerLogo == sourceLogo, "The staged header logo is the catalog's SVG.")
        try assert(!FileManager.default.fileExists(atPath: assets.appendingPathComponent("PlayhouseLogo.png").path),
                   "No bitmap logo is staged beside the SVG.")
        let iconPoints: [([Double], [Int], Int)] = [
            ([0.20, 0.25], [0, 152, 188], 20), ([0.82, 0.24], [104, 61, 238], 20), ([0.50, 0.62], [249, 157, 33], 24),
            ([0.50, 0.80], [44, 47, 54], 5), ([0.02, 0.02], [44, 47, 54], 5),
        ]
        let iconPixels = try imagePixels(assets.appendingPathComponent("AppIcon.png"), iconPoints.map(\.0))
        for (point, pixel) in zip(iconPoints, iconPixels) {
            try assert(zip(pixel.prefix(3), point.1).allSatisfy { abs($0 - $1) <= point.2 }, "AppIcon at \(point.0): \(pixel) vs \(point.1)")
        }
        try assert(try appWindowTitle() == "Playhouse — Playhouse UI Test Worktree", "The window is titled with the worktree label: \(try appWindowTitle())")
        try assertWindowTitleBarHoldsAppCommands()
        try relaunchApp()
        _ = try waitFor("board-title", timeout: .seconds(15))
        _ = try waitFor("name:Kanban sidebar")
        try assert(try appWindowTitle() == "Playhouse — Playhouse UI Test Worktree", "The relaunched window keeps its title")
        let response = try runCLI(["status"])
        try assert(response["ok"] as? Bool == true, "status succeeds")
        let result = try unwrap(response["result"] as? [String: Any], "status result")
        try assert(result["service"] as? String == "Playhouse", "service: \(result)")
        try assert(result["bridgeVersion"] as? Int == 1, "bridgeVersion: \(result)")
        let daemonPID = try unwrap(result["processID"] as? Int, "The bridge should report the daemon process that answered.")
        try assert(daemonPID > 0, "The daemon PID is positive")
        try assert(kill(pid_t(daemonPID), 0) == 0, "The reported daemon process should be running.")
        try attach("board-with-healthy-bridge")
        try attach("kanban-sidebar-216", elementID: "name:Kanban sidebar")
    }

    // case-contract: test_agents_info_usage_recovers_when_account_reads_fail | When either provider account metadata read fails, a usage refresh still reads that provider usage and retains its last known account. Codex and Claude usage changes reach the CLI and open Agents info section, and after both account reads recover another refresh updates both usage values and retains the correct accounts.
    func test_agents_info_usage_recovers_when_account_reads_fail() throws {
        let codex = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = codex.path
        // The shared fixture keeps its account beside itself; a case that failed mid-switch leaves another one.
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: codex.path + ".account"))
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-usage-failure")
        try launchApp(defaultParent: fixture.parent.path)
        _ = try waitFor("agents-info-codex-window-primary", timeout: .seconds(30))
        _ = try waitFor("agents-info-claude-account", timeout: .seconds(30))
        let codexError = URL(fileURLWithPath: codex.path + ".account-read-error")
        let claudeError = URL(fileURLWithPath: claude.path + ".auth-status-error")
        let codexAccount = URL(fileURLWithPath: codex.path + ".account")
        let claudeUsage = URL(fileURLWithPath: claude.path + ".usage")
        defer { for url in [codexError, claudeError, codexAccount, claudeUsage] { try? FileManager.default.removeItem(at: url) } }
        func values(_ codexPercent: Int, _ claudePercent: Int) throws {
            try JSONSerialization.data(withJSONObject: ["loggedIn": true, "email": "codex-fixture@example.com", "used": [codexPercent, 62]])
                .write(to: codexAccount, options: .atomic)
            try JSONSerialization.data(withJSONObject: ["rate_limits_available": true, "rate_limits": [
                "five_hour": ["utilization": claudePercent, "resets_at": "2099-01-01T00:00:00Z"]]]).write(to: claudeUsage, options: .atomic)
        }
        try Data().write(to: codexError); try Data().write(to: claudeError)
        try values(47, 24)
        try runCLI(["usage", "get", "--refresh"])
        try waitUntil(timeout: .seconds(40), "Both usage values update while the account reads fail") {
            agentsText("agents-info-codex-window-primary").contains("47%") && agentsText("agents-info-claude-window-five_hour").contains("24%")
        }
        try assert(agentsText("agents-info-codex-account") == "codex-fixture@example.com Plus", "Codex keeps its account: \(agentsText("agents-info-codex-account"))")
        try assert(agentsText("agents-info-claude-account") == "claude-fixture@example.com Max", "Claude keeps its account: \(agentsText("agents-info-claude-account"))")
        try attach("usage-updated-while-account-reads-fail")
        for provider in ["codex", "claude"] { try attach("\(provider)-usage-while-account-read-fails", elementID: "agents-info-\(provider)") }
        try FileManager.default.removeItem(at: codexError); try FileManager.default.removeItem(at: claudeError)
        try values(54, 31)
        try JSONSerialization.data(withJSONObject: ["loggedIn": true, "email": "codex-recovered@example.com", "used": [54, 62]])
            .write(to: codexAccount, options: .atomic)
        try JSONSerialization.data(withJSONObject: ["loggedIn": true, "authMethod": "claude.ai", "email": "claude-recovered@example.com",
                                                    "subscriptionType": "max"])
            .write(to: URL(fileURLWithPath: claude.path + ".auth-state"), options: .atomic)
        try runCLI(["usage", "get", "--refresh"])
        try waitUntil(timeout: .seconds(40), "Both usage values update after the account reads recover") {
            agentsText("agents-info-codex-window-primary").contains("54%") && agentsText("agents-info-claude-window-five_hour").contains("31%")
        }
        try assert(agentsText("agents-info-codex-account") == "codex-recovered@example.com Plus", "Codex reads its recovered account: \(agentsText("agents-info-codex-account"))")
        try assert(agentsText("agents-info-claude-account") == "claude-recovered@example.com Max", "Claude reads its recovered account: \(agentsText("agents-info-claude-account"))")
        try attach("usage-after-account-reads-recover")
        for provider in ["codex", "claude"] { try attach("\(provider)-usage-after-account-recovery", elementID: "agents-info-\(provider)") }
    }

    // case-contract: test_agents_info_shows_provider_usage_and_accounts | The Agents info section reads Claude and Codex plan usage and accounts through the bridge. A refresh reads both providers: Codex's account, plan, both rolling windows (5h and weekly) with percent used and reset times, and its credits balance come from the app-server, while Claude's usage is read with Claude Code's get_usage control request, which has none for this account yet, so Claude starts with a signed-in account and no usage. While a usage watch remains open, it periodically refreshes both providers; Codex and Claude usage changed without a push reaches the watch and appears in the open window, and the Codex snapshot persists. A Claude turn's rate_limit_event then fills Claude's 5h and weekly windows and its warning status from the stream, a usage watch already open receives that change as a pushed update without asking again, a fresh read returns the same values, and the last-known snapshot is persisted to disk. A later event whose window reset time has already passed reads back as reset (empty, no reset time) and lifts the limit status without any provider call. Because Claude Code streams rate_limit_event only when a limit's status changes, and a usage-based plan's event has no utilization, every finished Claude turn reads the plan's usage again through get_usage (skipping the local transcript scan) without a refresh: the read replaces the windows with the plan's current ones, keeps get_usage percents as percents, shows a usage-based plan's monthly extra usage as a Spend limit row with the reset time from the stream's overage event, and is persisted; a refresh reads it too, a reply without plan usage keeps the last known rows, a reached spend limit reads as the limit reached, and a usage request that is never answered times out, keeping the last known rows, so later reads work again. Switching the Codex account signs out, clears the cached usage, starts a new login that returns its sign-in URL, and shows the new account's account and usage after the login completes; switching the Claude account does the same through the CLI and drops the old account's usage. A signed-out provider reports loggedIn false with no account or usage, a login restores it, and an unknown provider is rejected as invalid_argument. In the visible UI the Agents info section sits at the bottom of the left sidebar, below the Scheduled Tasks button and inside it, titled Agents info, with a separate compact Claude block and Codex block, each showing its account and plan together on the row beneath the provider name (shortened in the middle, keeping both ends, when the row is too narrow for it), its window rows with percentages and reset times, and a switch-account button; Codex's credits show in its block and Claude's warning status shows as Near limit. After a Claude turn whose usage read reports the plan's spend, the open window shows Claude's Spend limit row with its percent and reset time and the updated 5h row without a relaunch. A signed-out provider shows a Log in button instead of usage, which starts the login and brings usage back, and switching the account signs out and in without asking when no task for that provider is running. The section is open by default and its title is a button that minimizes it: the agent blocks go away and the title moves down to rest at the bottom of the sidebar, and expanding brings them back; the choice is remembered, so a section minimized before a relaunch is still minimized afterwards. Every read reports whether each CLI is installed from the same executable lookup Playhouse launches it with; an agent whose CLI is not installed has no block, and with neither installed the section is not shown. While a task for a provider is running, its switch-account button first asks for confirmation naming how many of its tasks are running, and cancelling keeps the account. Claude auth runs from a stable working directory, recognizes real signed-out status (exit 1), and reaches login when already signed out. A failed logout leaves the original account intact and a failed browser sign-in allows retry. Each failure has a safe actionable reason in Claude's card, and successful retry clears it and shows the refreshed account. Codex's failed browser completion also ends the pending state and reports a safe reason in its own card, and a successful retry clears it. Launched again with the usage saved, the window reads it, with the plugins, before it builds the board, so the board's sidebar already shows the agents' blocks when it first appears (board.sidebar.shown lists Agents info among its bottom sections with the usage shown); a freshly started daemon answers usage get from the saved usage.
    func test_agents_info_shows_provider_usage_and_accounts() throws {
        let codexExecutable = try makeCodexFixture(emptyQuestions: false)
        let codexAccount = URL(fileURLWithPath: codexExecutable.path + ".account")
        try? FileManager.default.removeItem(at: codexAccount)
        defer { try? FileManager.default.removeItem(at: codexAccount) }
        codexFixtureExecutable = codexExecutable.path
        let claudeExecutable = try installClaudeFixtureExecutable(named: "claude-fixture-agents-info")
        // The window's periodic usage refresh is idle time here; a short one still runs the same reads.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ["PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS": "3"])
        let text = agentsText

        // The section sits at the bottom of the sidebar, below the Scheduled Tasks button, with one block per agent.
        let section = try waitFor("plugin-section-agents-info", timeout: .seconds(30))
        let sidebar = try waitFor("name:Kanban sidebar")
        _ = try waitFor("name:Agents info")
        try assert(contains(sidebar, section), "Agents info should be inside the left sidebar: \(section.bounds) in \(sidebar.bounds)")
        try assert(try waitFor("plugin-entry-scheduled-tasks").bottom <= section.top, "Agents info should sit below the Scheduled Tasks button.")
        try assert(sidebar.bottom - section.bottom < 40, "Agents info should be pinned at the bottom of the sidebar.")
        let claudeBlock = try waitFor("agents-info-claude")
        let codexBlock = try waitFor("agents-info-codex")
        try assert(claudeBlock.bottom <= codexBlock.top, "The blocks should be separate, Claude above Codex.")
        try assert(section.height < 330, "The section should stay a compact sidebar footer.")
        let toggle = try waitFor("plugin-section-agents-info-toggle")
        try assert(toggle.value == "Expanded", "The section should be open by default: \(String(describing: toggle.value))")
        let expandedTitleTop = toggle.top

        // Codex shows its account, both windows, and credits from the app-server; Claude has no usage until a task runs.
        _ = try waitFor("agents-info-codex-window-secondary", timeout: .seconds(30))
        try assert(text("agents-info-codex-account") == "codex-fixture@example.com Plus", "The account and plan should share the row below the provider name.")
        try assert(try waitFor("agents-info-codex-account").top >= providerName("Codex", in: "agents-info-codex").bottom,
                   "Codex account and plan should be below the provider name.")
        // Too long for the narrow sidebar, it is shortened in the middle to the room up to the switch button, not cut at a word.
        let codexAccountRow = try waitFor("agents-info-codex-account"), codexSwitch = try waitFor("agents-info-switch-codex")
        try assert(codexAccountRow.right >= codexSwitch.left - 30, "Codex's account should fill its row up to the switch button: \(codexAccountRow.bounds) vs \(codexSwitch.bounds)")
        let primary = text("agents-info-codex-window-primary")
        try assert(primary.contains("5h") && primary.contains("30%") && primary.contains("Resets in"), "Codex's 5h window should show its percent and reset time: \(primary)")
        let secondary = text("agents-info-codex-window-secondary")
        try assert(secondary.contains("Weekly") && secondary.contains("62%"), "Codex's weekly window should show its percent: \(secondary)")
        try assert(text("agents-info-codex-credits") == "Credits: 12.50", "Codex shows its credits")
        try assert(text("agents-info-claude-account") == "claude-fixture@example.com Max", "The account and plan should share the row below the provider name.")
        try assert(try waitFor("agents-info-claude-account").top >= providerName("Claude", in: "agents-info-claude").bottom,
                   "Claude account and plan should be below the provider name.")
        try assert(text("agents-info-claude-empty") == "No data yet", "Claude should say it has no data yet.")
        try assert(try query("agents-info-switch-claude") != nil && query("agents-info-switch-codex") != nil, "Each agent should offer a switch-account button.")
        try attach("agents-info-codex-usage-claude-awaiting-data")

        try attach("codex-usage-before-external-change", elementID: "agents-info-codex")
        let periodicClaudeUsage = URL(fileURLWithPath: claudeExecutable.path + ".usage")
        try JSONSerialization.data(withJSONObject: ["rate_limits_available": true, "rate_limits": [
            "five_hour": ["utilization": 24, "resets_at": "2099-01-01T00:00:00Z"],
        ]]).write(to: periodicClaudeUsage, options: .atomic)
        // An external Codex client can consume usage without sending this server a push.
        try JSONSerialization.data(withJSONObject: ["loggedIn": true, "email": "codex-fixture@example.com", "used": [47, 68]])
            .write(to: codexAccount, options: .atomic)
        try waitUntil(timeout: .seconds(45), "An open window should refresh Codex usage changed elsewhere.") {
            text("agents-info-codex-window-primary").contains("47%")
        }
        try assert(text("agents-info-codex-window-secondary").contains("68%"), "The weekly window follows")
        try attach("agents-info-after-external-codex-change")
        try attach("codex-usage-after-external-change", elementID: "agents-info-codex")
        try waitUntil(timeout: .seconds(45), "The periodic refresh should also read externally changed Claude usage.") {
            text("agents-info-claude-window-five_hour").contains("24%")
        }
        try attach("agents-info-after-external-claude-change")
        try attach("claude-usage-after-external-change", elementID: "agents-info-claude")
        try FileManager.default.removeItem(at: periodicClaudeUsage)

        // A Claude turn's rate-limit event reaches the open window without a relaunch.
        let created = try cli(["task", "create", "--title", "Claude usage UI", "--prompt", Self.fixtureTaskPrompt,
                               "--root", fixture.primary.path, "--provider", "claude"])
        let claudeTaskID = try unwrap(created["id"] as? String, "Claude task ID")
        let eventURL = URL(fileURLWithPath: claudeExecutable.path + ".rate-limit-event")
        func claudeTurn(_ info: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: ["type": "rate_limit_event", "rate_limit_info": info]).write(to: eventURL)
            try runCLI(["conversation", "send", claudeTaskID, "--message", "Say hello."])
        }
        let now = Int(Date().timeIntervalSince1970)
        try claudeTurn([
            "status": "allowed_warning", "rateLimitType": "five_hour", "utilization": 0.83, "resetsAt": now + 3600,
            "unifiedWindows": [
                "five_hour": ["utilization": 0.83, "resetsAt": now + 3600],
                "seven_day": ["utilization": 0.41, "resetsAt": now + 3 * 86400],
            ],
        ])
        try waitUntil(timeout: .seconds(40), "Claude's 5h usage should update from its rate-limit event.") {
            text("agents-info-claude-window-five_hour").contains("83%")
        }
        try assert(text("agents-info-claude-window-seven_day").contains("41%"), "Claude's weekly usage should update too.")
        try assert(text("agents-info-claude-status") == "Near limit", "A warning status should show on the block: \(text("agents-info-claude-status"))")
        try assert(try query("agents-info-claude-empty") == nil, "Claude has usage now")
        try attach("agents-info-claude-near-limit")

        // A window past its reset time reads as reset, and the limit lifts with it.
        try claudeTurn(["status": "rejected", "rateLimitType": "five_hour", "utilization": 1.0, "resetsAt": now - 10])
        try waitUntil(timeout: .seconds(40), "A window past its reset time should show as reset.") {
            text("agents-info-claude-window-five_hour").contains("Reset") && text("agents-info-claude-window-five_hour").contains("0%")
        }
        try assert(try query("agents-info-claude-status") == nil, "The limit state should lift once its window has reset.")
        try assert(text("agents-info-claude-window-seven_day").contains("41%"), "The weekly window keeps its usage")

        // Claude Code streams an event only when a limit's status changes, and a usage-based plan's event has no
        // percent, so every finished turn reads the plan's usage through get_usage and the open window follows it.
        let usageURL = URL(fileURLWithPath: claudeExecutable.path + ".usage")
        defer { try? FileManager.default.removeItem(at: usageURL) }
        func iso(_ seconds: Int) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(seconds))) }
        try JSONSerialization.data(withJSONObject: ["rate_limits_available": true, "rate_limits": [
            "five_hour": ["utilization": 12.0, "resets_at": iso(now + 7200)],
            "seven_day": ["utilization": 0.5, "resets_at": iso(now + 5 * 86400)],
            "extra_usage": ["is_enabled": true, "utilization": 51.7, "spend_limit_reached": false],
        ]]).write(to: usageURL)
        try claudeTurn(["status": "allowed", "rateLimitType": "overage", "resetsAt": now + 20 * 86400, "isUsingOverage": false])
        try waitUntil(timeout: .seconds(40), "A finished turn should read Claude's spend from get_usage.") {
            text("agents-info-claude-window-overage").contains("52%")
        }
        let spend = text("agents-info-claude-window-overage")
        try assert(spend.contains("Spend limit") && spend.contains("Resets in"), "The spend row should be labelled and keep the stream's monthly reset: \(spend)")
        let fiveHour = text("agents-info-claude-window-five_hour")
        try assert(fiveHour.contains("12%") && fiveHour.contains("Resets in"), "The read should replace the reset 5h window with the current one: \(fiveHour)")
        let weekly = text("agents-info-claude-window-seven_day")
        try assert(weekly.contains("1%") && !weekly.contains("41%") && !weekly.contains("50%"), "get_usage's 0.5 is a percent, shown rounded as 1%: \(weekly)")
        try assert(try query("agents-info-claude-empty") == nil, "Claude still has usage")
        try attach("agents-info-claude-usage-read-after-turn")
        // The account switched to below has no usage of its own.
        try FileManager.default.removeItem(at: usageURL)

        // While a Codex task runs, switching asks first, and cancelling keeps the account.
        let holdMarker = URL(fileURLWithPath: codexExecutable.path + ".hold-release")
        let turnActive = URL(fileURLWithPath: codexExecutable.path + ".turn-active")
        let turnRelease = URL(fileURLWithPath: codexExecutable.path + ".turn-release")
        for marker in [turnActive, turnRelease] { try? FileManager.default.removeItem(at: marker) }
        try Data("hold\n".utf8).write(to: holdMarker)
        defer { try? FileManager.default.removeItem(at: holdMarker) }
        try createTaskFixture(title: "Running Codex task", roots: [fixture.primary.path])
        let runningTaskID = try taskID(named: "Running Codex task")
        try openTask(named: "Running Codex task")
        try click(waitFor("message-composer", timeout: .seconds(15)))
        try type("Hold this turn.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(30), "The Codex turn should be running.") { FileManager.default.fileExists(atPath: turnActive.path) }
        try click(waitFor("back-to-board-button"))
        try waitUntil(timeout: .seconds(10), "The task is In Progress") { (try? self.taskRecord(id: runningTaskID)?["status"] as? String) == "In Progress" }
        // The confirmation counts the board's own tasks, so wait until the board shows it running.
        // The column's own text carries the running task's elapsed time, so it is read rather than awaited as settled.
        try waitUntil(timeout: .seconds(10), "The board should show the Codex task running.") {
            guard let column = try query("column-in-progress"), let card = try query("task-card-\(runningTaskID.uppercased())") else { return false }
            return card.midX >= column.left && card.midX <= column.right
        }
        let codexAccountBeforeCancel = try Data(contentsOf: codexAccount)
        try click(waitFor("agents-info-switch-codex"))
        let confirm = try waitFor("name:Switch Account", timeout: .seconds(10))
        _ = try waitFor("name:Cancel")
        // The GTK alert's message label is named by its text (a whole-window text search reads every node's text and takes minutes).
        try assert(try query("name:1 Codex task is running. Signing out affects running tasks.") != nil, "The confirmation should name the running task.")
        try attach("switching-codex-asks-while-codex-task-runs")
        try click(waitFor("name:Cancel"))
        try waitForAbsence("name:Switch Account")
        _ = confirm
        // A switch would sign out through the fixture, which records the change in its account file.
        try assert(!(waitUntilQuietly(timeout: .seconds(5)) {
            (try? Data(contentsOf: codexAccount)) != codexAccountBeforeCancel || text("agents-info-codex-account") != "codex-fixture@example.com Plus"
        }), "Cancelling must not sign the account out.")
        try? FileManager.default.removeItem(at: holdMarker)
        try Data("release\n".utf8).write(to: turnRelease)
        try waitUntil(timeout: .seconds(60), "The held turn should finish.") {
            (try? self.taskRecord(id: runningTaskID)?["status"] as? String) != "In Progress"
        }

        // With nothing running, switching signs out and in again, and the new account's usage replaces the old.
        try click(waitFor("agents-info-switch-codex"))
        try waitUntil(timeout: .seconds(40), "The switched Codex account should show.") { text("agents-info-codex-account") == "codex-second@example.com Plus" }
        try waitUntil(timeout: .seconds(20), "The new account's usage should replace the old.") { text("agents-info-codex-window-primary").contains("7%") }
        try assert(try query("name:Switch Account") == nil, "Switching with nothing running needs no confirmation.")
        try attach("agents-info-after-switching-codex")
        let authError = "agents-info-claude-error"
        let logoutError = URL(fileURLWithPath: claudeExecutable.path + ".auth-logout-error")
        try Data().write(to: URL(fileURLWithPath: claudeExecutable.path + ".auth-require-home"))
        try Data().write(to: logoutError)
        try click(waitFor("agents-info-switch-claude"))
        _ = try waitFor(authError)
        try assert(text(authError).contains("Check your network connection"), "Claude should explain the logout failure.")
        try assert(!text(authError).contains("fixture-private@example.com"), "Claude's output is private.")
        try assert(contains(waitFor("agents-info-claude"), waitFor(authError)), "The error belongs in Claude's card.")
        try assert(text("agents-info-claude-account").hasPrefix("claude-fixture@example.com"), "Failed logout preserves the account.")
        try attach("claude-sign-out-failure")
        try FileManager.default.removeItem(at: logoutError)
        try click(waitFor("agents-info-switch-claude"))
        try waitUntil(timeout: .seconds(40), "The switched Claude account should show.") { text("agents-info-claude-account").hasPrefix("claude-second@example.com") }
        _ = try waitFor("agents-info-claude-empty", timeout: .seconds(10))

        // A signed-out agent shows Log in instead of usage; logging in brings its usage back.
        try JSONSerialization.data(withJSONObject: ["loggedIn": false, "email": NSNull(), "used": [0, 0]]).write(to: codexAccount)
        try JSONSerialization.data(withJSONObject: ["loggedIn": false]).write(to: URL(fileURLWithPath: claudeExecutable.path + ".auth-state"))
        // As the macOS case, the relaunch keeps the 3-second usage refresh: the subscription reads its
        // interval from the app's environment, and the default 30 seconds would outlast the wait below.
        try relaunchApp()
        _ = try waitFor("agents-info-login-codex", timeout: .seconds(40))
        // The daemon reads each agent's account separately and shows the persisted state until its read lands.
        _ = try waitFor("agents-info-login-claude", timeout: .seconds(40))
        try assert(try query("agents-info-codex-window-primary") == nil, "A signed-out agent shows no usage.")
        try attach("agents-info-both-signed-out")
        let browserError = URL(fileURLWithPath: claudeExecutable.path + ".auth-browser-error")
        try Data().write(to: browserError)
        try Data().write(to: logoutError)
        try click(waitFor("agents-info-switch-claude"))
        _ = try waitFor(authError)
        try assert(text(authError).contains("The browser could not be opened"), "The browser failure reaches Claude's card.")
        try assert(!text(authError).contains("fixture-oauth-secret"), "The OAuth URL stays private.")
        try assert(contains(waitFor("agents-info-claude"), waitFor(authError)), "The error belongs in Claude's card.")
        _ = try waitFor("agents-info-login-claude")
        try attach("claude-browser-sign-in-failure")
        try FileManager.default.removeItem(at: logoutError)
        try FileManager.default.removeItem(at: browserError)
        try click(waitFor("agents-info-login-claude"))
        try waitUntil(timeout: .seconds(40), "Logging in to Claude should restore its account.") { text("agents-info-claude-account").hasPrefix("claude-second@example.com") }
        try assert(try query("agents-info-login-claude") == nil, "Claude no longer offers Log in")
        try assert(try query(authError) == nil, "Successful login clears the error.")
        try attach("claude-account-restored-after-retry")
        let codexLoginError = URL(fileURLWithPath: codexExecutable.path + ".account-login-error")
        try Data().write(to: codexLoginError)
        try click(waitFor("agents-info-login-codex"))
        let codexError = "agents-info-codex-error"
        _ = try waitFor(codexError)
        try assert(contains(waitFor("agents-info-codex"), waitFor(codexError)), "The error belongs in Codex's card.")
        try assert(text(codexError).contains("Codex could not complete browser sign-in"), "Codex should show its browser completion failure.")
        try assert(!text(codexError).contains("fixture-codex-oauth-secret"), "The OAuth error stays private.")
        try attach("codex-browser-sign-in-failure")
        try FileManager.default.removeItem(at: codexLoginError)
        try click(waitFor("agents-info-login-codex"))
        try waitUntil(timeout: .seconds(40), "Logging in to Codex should restore its account.") { text("agents-info-codex-account") == "codex-second@example.com Plus" }
        try waitUntil(timeout: .seconds(20), "Logging in should bring Codex usage back.") { text("agents-info-codex-window-primary").contains("7%") }
        try assert(try query(codexError) == nil, "Successful Codex login clears the error.")
        try attach("agents-info-after-logging-in-again")

        // Launched again with the usage saved, the window reads it before it builds the board, so the
        // sidebar already shows the agents' blocks in the board's first frame.
        let isShown = { (event: [String: Any]) in event["event"] as? String == "board.sidebar.shown" }
        let shownBefore = try diagnosticEvents().filter(isShown).count
        let frameLog = artifacts.appendingPathComponent("relaunch-painted-frames.log")
        try relaunchApp(environmentOverrides: [
            "PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS": "3",
            "PLAYHOUSE_LINUX_PERF": frameLog.path,
            "PLAYHOUSE_LINUX_PERF_WATCH": "board-title,agents-info-codex",
        ])
        var relaunchShown: [String: Any]?
        try waitUntil(timeout: .seconds(10), "The relaunched board's sidebar records what it showed when it appeared.") {
            relaunchShown = try self.diagnosticEvents().filter(isShown).dropFirst(shownBefore).first
            return relaunchShown != nil
        }
        try assert(((relaunchShown?["mainSidebarBottomSections"] as? String) ?? "").split(separator: ",").contains("agents-info"),
                   "The relaunched sidebar has Agents info when it first appears: \(relaunchShown ?? [:])")
        try assert(relaunchShown?["usageShown"] as? String == "true", "The saved usage is shown when the sidebar first appears: \(relaunchShown ?? [:])")
        _ = try waitFor("agents-info-codex", timeout: .seconds(10))
        let relaunchFrames = paintedFrames(frameLog)
        let board = try unwrap(relaunchFrames.firstIndex { $0.shown.contains("board-title") }, "a frame showing the board: \(relaunchFrames)")
        try assert(relaunchFrames.firstIndex { $0.shown.contains { $0.hasPrefix("agents-info-codex") } } == board,
                   "Codex's block comes with the board's first frame, not after it: \(relaunchFrames)")

        // Minimizing hides the blocks and rests the title at the bottom of the sidebar; the choice is sticky.
        try click(waitFor("plugin-section-agents-info-toggle"))
        try waitUntil(timeout: .seconds(10), "Minimizing should hide the agent blocks.") {
            try query("agents-info-claude") == nil && query("agents-info-codex") == nil
        }
        var collapsed = try waitFor("plugin-section-agents-info-toggle") { $0.value == "Collapsed" }
        // GTK lays the sidebar out again after the blocks go, so the title's resting place is polled.
        var sidebarBottom = 0
        let restDeadline = ContinuousClock.now + .seconds(5)
        repeat {
            collapsed = try waitFor("plugin-section-agents-info-toggle")
            sidebarBottom = try visibleSidebarBottom()
        } while sidebarBottom - collapsed.bottom >= 40 && ContinuousClock.now < restDeadline
        try assert(sidebarBottom - collapsed.bottom < 40,
                   "The minimized title should rest at the bottom of the sidebar (title \(collapsed.bounds), sidebar bottom \(sidebarBottom), sidebar \(try waitFor("name:Kanban sidebar").bounds), window \(try windowBounds())).")
        try assert(collapsed.top > expandedTitleTop, "The title should move down as the section collapses.")
        try attach("agents-info-minimized")
        try relaunchApp(environmentOverrides: [:])
        let relaunchedToggle = try waitFor("plugin-section-agents-info-toggle", timeout: .seconds(40))
        try assert(relaunchedToggle.value == "Collapsed", "A minimized section should stay minimized after a relaunch.")
        try assert(try query("agents-info-claude") == nil && query("agents-info-codex") == nil, "The blocks stay hidden")
        try attach("agents-info-still-minimized-after-relaunch")
        try click(relaunchedToggle)
        _ = try waitFor("agents-info-claude", timeout: .seconds(10))
        _ = try waitFor("plugin-section-agents-info-toggle") { $0.value == "Expanded" }

        // An agent whose CLI is not installed has no block; with neither installed the section is gone.
        // Without a fixture the harness passes `none`, so the real CLIs on the machine are never found.
        claudeFixtureExecutable = nil
        try relaunchApp(environmentOverrides: [:])
        _ = try waitFor("agents-info-codex", timeout: .seconds(40))
        try assert(try query("agents-info-claude") == nil, "Claude, not installed, should have no block.")
        try attach("agents-info-only-codex-installed")
        codexFixtureExecutable = nil
        try relaunchApp(environmentOverrides: [:])
        let bare = try cli(["usage", "get"])
        let installed = (bare["providers"] as? [[String: Any]] ?? []).map { $0["installed"] as? Bool }
        try assert(installed == [false, false, false], "No CLI is installed without the fixtures: \(installed)")
        try assert(!(waitUntilQuietly(timeout: .seconds(15)) { try self.query("plugin-section-agents-info") != nil }),
                   "With neither CLI installed the section should not show.")
        _ = try waitFor("name:Kanban sidebar")
        try attach("sidebar-without-agents-info")
    }

    // case-contract: test_task_creation_supports_non_git_folder_only_context | A folder-only task persists its context without Git worktrees and reaches Done after a successful turn without attempting a merge.
    func test_task_creation_supports_non_git_folder_only_context() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try openNewTaskConversation()
        try closeConversationRepositoryPicker()
        try saveNewTaskPromptAndReturnToBoard("Folder-only UI")
        let taskID = try taskID(named: "Folder-only UI")
        let roots = try cli(["task", "roots", "set", taskID, "--root", fixture.custom.path])
        try assert(((roots["repositoryWorktrees"] as? [[String: Any]]) ?? []).isEmpty, "A folder-only task has no worktrees")
        try assert(roots["contextFolders"] as? [String] == [fixture.custom.path], "The folder is the task's context")
        try assert(roots["workspaceRoots"] as? [String] == [fixture.custom.path], "The folder is the task's root")
        try assertTaskVisible("Folder-only UI", inColumn: "Backlog")
        try openTask(named: "Folder-only UI")
        try assertOrderedRoots([fixture.custom.path])
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Folder-only UI")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone("Folder-only UI")
        try assertTaskArchived("Folder-only UI")
        try assert(try taskRecord(named: "Folder-only UI")?["status"] as? String == "Done", "The task is Done")
        try assert((try taskRecord(named: "Folder-only UI")?["repositoryWorktrees"] as? [[String: Any]])?.count == 0,
                   "Reaching Done created no worktree")
        try attach("folder-only-task-done")
    }

    // case-contract: test_task_creation_rejects_invalid_title_roots_and_missing_folder | New Task opens with the repository picker closed and composer focused; no selected repository is valid and shows no red missing-folder warning when the required repository root is configured. A standalone conversation can be sent without repository roots, while the CLI rejects sends if the configured repository root is missing and the GUI asks for it in the Suggestions from prompt instead of sending. The UI and CLI accept standalone sends after the root is configured, and such a send runs its provider in the configured repository root rather than the home folder, with instructions saying so. The CLI accepts empty-root tasks and rejects blank titles, missing folders, unavailable roots, and invalid merge targets.
    func test_task_creation_rejects_invalid_title_roots_and_missing_folder() throws {
        let executable = fixture.root.appendingPathComponent("codex-fixture-success").path
        codexFixtureExecutable = executable
        try assert(FileManager.default.isExecutableFile(atPath: executable), "The success fixture is installed")
        try launchApp(defaultParent: nil)
        try openNewTaskConversation()
        let standaloneTaskID = try taskID(named: "Untitled task")
        try cli(["task", "rename", standaloneTaskID, "--title", "Standalone conversation"])
        _ = try waitFor("empty-conversation", timeout: .seconds(10))
        let repositoryTitle = try waitFor("empty-conversation-repository-title")
        try assert(repositoryTitle.value == "No repository selected" || repositoryTitle.label == "No repository selected",
                   "No repository is selected: \(repositoryTitle)")
        try assert(try query("conversation-repository-search") == nil, "New Task should keep the repository picker closed by default.")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try assert(try query("repository-root-required-notice") == nil, "No root notice sits above the composer.")
        try assert(try query("no-working-folders-error") == nil, "A standalone conversation should not warn that a repository is missing.")
        let standalonePrompt = "A standalone question that needs no repository context."
        try type(standalonePrompt)
        try click(waitFor("send-message-button"))
        _ = try waitFor("suggestions-folder-prompt-title", timeout: .seconds(5))
        try assert(try query("empty-conversation") != nil, "The refused send leaves the conversation empty.")
        try assert(try waitFor("message-composer").label == standalonePrompt, "The refused message stays the draft.")
        try assert(try taskRecord(id: standaloneTaskID)?["status"] as? String == "Backlog", "The refused send starts no turn.")
        try click(waitFor("suggestions-folder-prompt-choose-button"))
        try chooseFolder(fixture.parent, confirmationButton: "Use This Folder")
        try waitForAbsence("suggestions-folder-prompt-title", timeout: .seconds(10))
        try assert(try query("conversation-repository-search") == nil, "Setting the root should leave the picker closed.")
        try assert(try waitFor("send-message-button").enabled, "A configured root should permit standalone work without selecting a repository.")
        try click(waitFor("send-message-button"))
        // macOS waits for the submitted prompt to exist; the transcript relayouts as the turn streams,
        // so its frame is not awaited as settled. GTK answers accessibility reads slowly while it lays
        // out the streaming turn (seconds per read on a loaded host), so the wait allows more reads.
        try waitUntil(timeout: .seconds(30), "The UI should submit a standalone conversation after the root is configured.") {
            try query("user-message-*", containing: standalonePrompt) != nil
        }
        let mainHistoryURL = URL(fileURLWithPath: executable + ".history")
        try waitUntil(timeout: .seconds(10), "The standalone send should reach the provider.") {
            FileManager.default.fileExists(atPath: mainHistoryURL.path)
        }
        var mainHistory: [String: Any] = [:]
        try waitUntil(timeout: .seconds(10), "The standalone turn should record its working folder.") {
            mainHistory = (try? JSONSerialization.jsonObject(with: Data(contentsOf: mainHistoryURL)) as? [String: Any]) ?? [:]
            return mainHistory["cwd"] is String
        }
        let standaloneCwd = URL(fileURLWithPath: try unwrap(mainHistory["cwd"] as? String, "cwd")).resolvingSymlinksInPath().path
        try assert(standaloneCwd == fixture.parent.resolvingSymlinksInPath().path,
                   "A task with no repository should run in the configured repository root, not the home folder: \(standaloneCwd)")
        let instructions = try unwrap(mainHistory["threadStartDeveloperInstructions"] as? String, "developer instructions")
        for phrase in ["with no repository or folder context, the cwd is the configured repository root",
                       "read-only inspection of returned source paths",
                       "Add a repository to this task only when you intend to create or commit changes in it",
                       "Do not interrupt the user or ask them to confirm the selection merely because the task appears unrelated."] {
            try assert(instructions.contains(phrase), "The instructions say: \(phrase)")
        }
        try assert(!FileManager.default.fileExists(atPath: executable + ".assessment.history"),
                   "A new conversation should not launch a separate repository assessment.")

        try assertCLIError(try runCLI(["task", "create", "--title", "   ", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path],
                                      expectedStatus: 2), code: "invalid_argument")
        let emptyRootTask = try cli(["task", "create", "--title", "No roots", "--prompt", Self.fixtureTaskPrompt])
        try assert(emptyRootTask["workspaceRoots"] as? [String] == [], "An empty-root task has no roots")
        try assert(try unwrap(emptyRootTask["repositoryWorktrees"] as? [[String: Any]], "worktrees").isEmpty, "An empty-root task has no worktrees")
        let emptyRootTaskID = try unwrap(emptyRootTask["id"] as? String, "task ID")
        try cli(["settings", "clear-parent"])
        try assertCLIError(try runCLI(["conversation", "send", emptyRootTaskID, "--message", "Standalone request"], expectedStatus: 1),
                           code: "settings_required")
        try cli(["settings", "set-parent", fixture.parent.path])
        try assertCLIError(try runCLI(["task", "create", "--title", "Missing folder", "--prompt", Self.fixtureTaskPrompt,
                                       "--root", fixture.missing.path], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["task", "create", "--title", "Bad merge target", "--prompt", Self.fixtureTaskPrompt,
                                       "--repo", fixture.primary.path, "--merge-target", "\(fixture.primary.path)=not-a-local-branch"],
                                      expectedStatus: 2), code: "invalid_argument")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        let tasksAfterStandaloneSend = try tasksFromBoardList()
        try assert(tasksAfterStandaloneSend.count == 2, "The board should contain the standalone UI conversation and the separate CLI task.")
        try assert(tasksAfterStandaloneSend.contains { $0["id"] as? String == emptyRootTaskID }, "The CLI task is on the board")
        try relaunchApp()
        try openTask(named: "No roots")
        _ = try waitFor("chat-composer", timeout: .seconds(10))
        try assert(try query("no-working-folders-error") == nil, "An empty-root standalone task should not show a red missing-folder warning.")
        try assert(try cli(["task", "delete", emptyRootTaskID])["deleted"] as? Bool == true, "The empty-root task is deleted")
        try attach("standalone-task-has-no-missing-folder-warning")
    }

    // case-contract: test_rootless_claude_resume_keeps_session_working_folder | A Claude task with no repository or folder starts its session in the configured repository root, and a later turn resumes that native session, without handoff context, in the folder its session recorded even after the repository root setting changes; a side chat forks and continues that session in the same recorded folder. A new rootless task follows the changed root, and when a session's recorded folder no longer exists the resumed turn runs in the current repository root.
    func test_rootless_claude_resume_keeps_session_working_folder() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-session-cwd")
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let historyURL = URL(fileURLWithPath: try unwrap(claudeFixtureExecutable, "Claude fixture") + ".history")
        func resolved(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
        func historyTurns() -> [[String: Any]] {
            let history = (try? JSONSerialization.jsonObject(with: Data(contentsOf: historyURL))) as? [String: Any]
            return history?["turns"] as? [[String: Any]] ?? []
        }
        func send(_ text: String, inTask title: String) throws -> [String: Any] {
            try openTask(named: title)
            let composer = try waitFor("message-composer", timeout: .seconds(15))
            try click(composer)
            try type(text)
            // Two turns send the same text; only a turn recorded after this send is this one.
            let recordedBefore = historyTurns().count
            try click(waitFor("send-message-button"))
            var turn: [String: Any]?
            try waitUntil(timeout: .seconds(30), "The Claude turn \"\(text)\" should run and finish.") {
                turn = historyTurns().dropFirst(recordedBefore).last { $0["userText"] as? String == text }
                return try turn != nil && self.noTurnIsRunning()
            }
            return try unwrap(turn, "turn")
        }
        func createRootlessClaudeTask(_ title: String) throws {
            let created = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--provider", "claude"])
            try assert(created["workspaceRoots"] as? [String] == [], "A rootless task has no roots: \(created)")
        }

        try createRootlessClaudeTask("Rootless Claude resume")
        let first = try send("Tell me a very short dog story.", inTask: "Rootless Claude resume")
        try assert(first["resumed"] as? Bool == false, "The first turn starts a new session")
        try assert(resolved(first["cwd"] as? String) == resolved(fixture.parent.path), "A rootless Claude task starts in the configured repository root (cwd \(String(describing: first["cwd"]))).")
        _ = try runCLI(["settings", "set-parent", fixture.alternateParent.path])
        // A side chat forks the session from, and keeps, the folder the session recorded.
        // The fixture records a turn after streaming its reply, so the record is awaited.
        func historyTurn(_ matches: @escaping ([String: Any]) -> Bool) throws -> [String: Any] {
            var turn: [String: Any]?
            try waitUntil(timeout: .seconds(10), "The side chat turn should be recorded.") {
                turn = historyTurns().last(where: matches)
                return turn != nil
            }
            return try unwrap(turn, "side chat turn")
        }
        let taskID = try taskID(named: "Rootless Claude resume")
        let history = try cli(["conversation", "history", taskID])
        let replyID = try unwrap(ordinaryMessages(try unwrap(history["messages"] as? [[String: Any]], "messages"))
            .last { ($0["role"] as? String) == "assistant" }?["id"] as? String, "reply ID")
        _ = try waitFor("assistant-message-\(replyID)", timeout: .seconds(10))
        // The reply's text: its first text label, as macOS reads the message's first static text.
        var replyText: AccessibleElement?
        var previous: [Int] = []
        try waitUntil(timeout: .seconds(10), "The story reply should be visible and settle before its text is selected.") {
            let current = try queryInside("assistant-message-\(replyID)", role: "label").first
            defer { previous = current?.bounds ?? [] }
            replyText = current
            return current.map { $0.width > 0 && $0.bounds == previous } ?? false
        }
        let reply = try unwrap(replyText, "reply text")
        try click(reply)
        try keys("ctrl+a")
        try waitForSideChatBubble(at: reply)
        try sendSideChatMessage("Why a dog?", answerIndex: 1, containing: "Side chat about")
        let fork = try historyTurn { $0["forkedFrom"] as? String == first["sessionID"] as? String }
        try assert(resolved(fork["cwd"] as? String) == resolved(fixture.parent.path), "A side chat forks a rootless session in its recorded folder (cwd \(String(describing: fork["cwd"]))).")
        try sendSideChatMessage("And then?", answerIndex: 3, containing: "Side chat follow-up 2 on")
        let followUp = try historyTurn { ($0["userText"] as? String ?? "").contains("And then?") }
        try assert(followUp["sessionID"] as? String == fork["sessionID"] as? String, "The follow-up continues the fork's session")
        try assert(followUp["resumed"] as? Bool == true, "The follow-up resumes the fork")
        try assert(resolved(followUp["cwd"] as? String) == resolved(fixture.parent.path), "A continued side chat resumes in its fork's recorded folder (cwd \(String(describing: followUp["cwd"]))).")
        try attach("side-chat-on-a-rootless-claude-task-continued-in-its-recorded-folder")
        try keys("Escape")
        try waitForAbsence("side-chat-bubble", timeout: .seconds(5))
        let resumed = try send("Please inspect the workspace.", inTask: "Rootless Claude resume")
        try assert(resumed["resumed"] as? Bool == true, "The later turn resumes the session")
        try assert(resumed["sessionID"] as? String == first["sessionID"] as? String, "The later turn resumes the same session")
        try assert(resolved(resumed["cwd"] as? String) == resolved(fixture.parent.path), "A resumed rootless session keeps the folder its session recorded (cwd \(String(describing: resumed["cwd"]))).")
        try assert(!(resumed["userText"] as? String ?? "").contains("<playhouse-handoff-context>"), "A native resume carries no handoff context")
        try waitUntil(timeout: .seconds(10), "The resumed reply should show.") { self.transcriptContains("Inspection done: the workspace is ready.") }
        try attach("rootless-claude-task-resumed-its-native-session-after-the-root-changed")

        // A recorded folder that is gone falls back to the current repository root.
        let vanishingRoot = dataDirectory.appendingPathComponent("vanishing-root", isDirectory: true)
        try FileManager.default.createDirectory(at: vanishingRoot, withIntermediateDirectories: true)
        _ = try runCLI(["settings", "set-parent", vanishingRoot.path])
        try createRootlessClaudeTask("Rootless Claude moved root")
        let started = try send("Tell me a very short dog story.", inTask: "Rootless Claude moved root")
        try assert(resolved(started["cwd"] as? String) == resolved(vanishingRoot.path), "A new rootless task follows the changed repository root (cwd \(String(describing: started["cwd"]))).")
        _ = try runCLI(["settings", "set-parent", fixture.alternateParent.path])
        try FileManager.default.removeItem(at: vanishingRoot)
        let moved = try send("Please inspect the workspace.", inTask: "Rootless Claude moved root")
        try assert(moved["resumed"] as? Bool == true, "The moved-root turn resumes")
        try assert(resolved(moved["cwd"] as? String) == resolved(fixture.alternateParent.path), "A session whose recorded folder is gone resumes in the current root (cwd \(String(describing: moved["cwd"]))).")
        try attach("rootless-claude-session-resumed-in-the-current-root-after-its-folder-was-removed")
    }

    // case-contract: test_task_creation_persists_ordered_roots_across_fresh_connections | A directly created conversation can add repositories in order, edit pending branch settings, and add a context folder; these settings persist across fresh connections without creating branches or worktrees before the first send. The conversation shows the additional context folder without repeating repository worktrees in a Working in summary. Saving an unsent prompt records task creation, prompt save, and subsequent reads with safe argument metadata, result state, and outcome while excluding prompt text.
    func test_task_creation_persists_ordered_roots_across_fresh_connections() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try openNewTaskConversation()
        try chooseRepositorySuggestion("secondary")
        try chooseRepositorySuggestion("primary")
        try setConversationRepositoryField("secondary", field: "branch", value: "ordered-roots")
        try setConversationRepositoryField("primary", field: "branch", value: "ordered-roots")
        try setConversationRepositoryField("secondary", field: "branch-from", value: "branch-source")
        try setConversationRepositoryField("primary", field: "branch-from", value: "branch-source")
        try setConversationRepositoryField("primary", field: "merge-target", value: "branch-source")
        let prompt = "PROMPT_TEXT_NOT_IN_DIAGNOSTICS_\(UUID().uuidString)"
        try saveNewTaskPromptAndReturnToBoard("Ordered roots", prompt: prompt)
        try openTask(named: "Ordered roots")
        let task = try unwrap(try taskRecord(named: "Ordered roots"), "the task")
        let records = try unwrap(task["repositoryWorktrees"] as? [[String: Any]], "worktrees")
        let expectedRoots = try unwrap(task["workspaceRoots"] as? [String], "roots")
        try assert(records.map { $0["repositoryPath"] as? String } == [fixture.secondary.path, fixture.primary.path], "repository order: \(records)")
        try assert(records.map { $0["branch"] as? String } == ["ordered-roots", "ordered-roots"], "branches: \(records)")
        try assert(records.map { $0["branchFrom"] as? String } == ["branch-source", "branch-source"], "branch-from: \(records)")
        try assert(records.map { $0["mergeTarget"] as? String } == ["main", "branch-source"], "merge targets: \(records)")
        try assert(records.map { $0["isPending"] as? Bool } == [true, true], "pending: \(records)")
        try assert(records.map { $0["worktreePath"] as? String } == [fixture.secondary.path, fixture.primary.path], "worktrees: \(records)")
        try assert(expectedRoots == [fixture.secondary.path, fixture.primary.path], "roots: \(expectedRoots)")
        for repository in [fixture.secondary, fixture.primary] {
            try assert(try runGitOutput(repository, "branch", "--list", "ordered-roots") == "", "No branch is created before the first send")
        }
        try assertOrderedRoots(expectedRoots)
        try assert(task["status"] as? String == "Backlog", "The task stays in Backlog")
        let freshTask = try unwrap(try runCLI(["task", "get", try taskID(named: "Ordered roots")])["result"] as? [String: Any], "fresh read")
        for key in ["id", "title", "status"] {
            try assert(freshTask[key] as? String == task[key] as? String, "A fresh read keeps \(key)")
        }
        try assert(freshTask["workspaceRoots"] as? [String] == expectedRoots, "A fresh read keeps the roots")
        let freshRecords = try unwrap(freshTask["repositoryWorktrees"] as? [[String: Any]], "fresh worktrees")
        for key in ["repositoryPath", "branch", "worktreePath"] {
            try assert(freshRecords.map { $0[key] as? String } == records.map { $0[key] as? String }, "A fresh read keeps \(key)")
        }

        let events = try diagnosticEvents()
        let serializedDiagnostics = String(decoding: try JSONSerialization.data(withJSONObject: events), as: UTF8.self)
        try assert(!serializedDiagnostics.contains(prompt), "Diagnostics must retain prompt metadata without storing the prompt text.")
        let createdTaskID = try unwrap(task["id"] as? String, "task ID")
        let taskCreate = try unwrap(events.first { $0["event"] as? String == "task.create.succeeded" && $0["taskID"] as? String == createdTaskID },
                                    "task.create.succeeded")
        try assert(taskCreate["status"] as? String == "Backlog", "The create logs Backlog")
        try assert(events.contains { $0["event"] as? String == "persistence.write.succeeded" && $0["taskID"] as? String == createdTaskID },
                   "The write is logged")
        try assert(events.filter { $0["event"] as? String == "workspace.repository.add.succeeded" && $0["taskID"] as? String == createdTaskID }.count == 2,
                   "Both repository adds are logged")
        // An unsent prompt is saved as the composer's draft, not as a submitted prompt.
        let promptSave = try unwrap(events.first { $0["event"] as? String == "task.draft.write.succeeded" && $0["taskID"] as? String == createdTaskID },
                                    "task.draft.write.succeeded")
        try assert(promptSave["status"] as? String == "Backlog", "The draft save logs Backlog")
        try assert(events.contains {
            $0["event"] as? String == "task.draft.write.started" && $0["taskID"] as? String == createdTaskID
                && $0["promptByteCount"] as? String == String(prompt.utf8.count)
        }, "The draft write should record the prompt's size without its text.")
        try assert(!events.contains {
            $0["event"] as? String == "task.prompt.write.started" && $0["taskID"] as? String == createdTaskID
                && $0["submitted"] as? String == "true"
        }, "Saving an unsent prompt must not submit it.")
        try assert(events.contains {
            $0["event"] as? String == "persistence.read.succeeded" && $0["operation"] as? String == "BoardTaskManager.requireTask"
                && $0["taskID"] as? String == createdTaskID
        }, "The log should record a successful task read with its ID.")
        try assert(events.contains { $0["event"] as? String == "bridge.request.succeeded" && $0["command"] as? String == "board.list" },
                   "The log should record the board read outcome.")

        try click(waitFor("back-to-board-button"))
        try relaunchApp()
        try openTask(named: "Ordered roots")
        try assertOrderedRoots(expectedRoots)
        try attach("ordered-roots-persist-across-reopen")
    }

    // case-contract: test_task_creation_reuses_existing_branch_worktree | A selected existing branch remains pending until task start, then reuses its exact existing worktree path.
    func test_task_creation_reuses_existing_branch_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        try setConversationRepositoryField("primary", field: "branch", value: "ui-existing-worktree")
        try saveNewTaskPromptAndReturnToBoard("Reuse existing")
        let records = try unwrap(try taskRecord(named: "Reuse existing")?["repositoryWorktrees"] as? [[String: Any]], "worktrees")
        try assert(records.first?["isPending"] as? Bool == true, "The branch stays pending")
        try assert(records.first?["worktreePath"] as? String == fixture.primary.path, "The pending record points at the repository")
        try openTask(named: "Reuse existing")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Reuse existing")
        let started = try unwrap((try taskRecord(named: "Reuse existing")?["repositoryWorktrees"] as? [[String: Any]])?.first, "started record")
        try assert(started["isPending"] as? Bool == false, "The record started")
        try assert(started["worktreePath"] as? String == fixture.existingWorktree.path, "The existing worktree is reused: \(started)")
        try assert(started["createdByPlayhouse"] as? Bool == false, "Playhouse did not create the reused worktree")
        try attach("task-start-reuses-existing-worktree")
    }

    // case-contract: test_task_creation_creates_worktrees_in_multiple_repositories | The conversation picker can add multiple repositories; they persist as pending auto records whose unset branch-from and merge target stay undecided, so adding them runs no Git (also when a repository's branch refs are packed), without creating branches or worktrees before the first send.
    func test_task_creation_creates_worktrees_in_multiple_repositories() throws {
        let branchToken = String(UUID().uuidString.prefix(8)).lowercased()
        let taskTitle = "Multi repository UI \(branchToken)"
        let generatedBranch = "multi-repository-ui-\(branchToken)"
        // After `git gc` a branch lives only in packed-refs; it is still read without Git.
        try runGit(fixture.secondary, "pack-refs", "--all")
        try launchApp(defaultParent: fixture.parent.path)
        try openNewTaskConversation()
        try chooseRepositorySuggestion("secondary")
        try chooseRepositorySuggestion("primary")
        let pendingRecords = try unwrap(try tasksFromBoardList().first?["repositoryWorktrees"] as? [[String: Any]], "pending worktrees")
        try assert(pendingRecords.map { $0["branch"] as? String } == ["auto", "auto"], "Both are automatic: \(pendingRecords)")
        try saveNewTaskPromptAndReturnToBoard(taskTitle)
        let records = try unwrap(try taskRecord(named: taskTitle)?["repositoryWorktrees"] as? [[String: Any]], "worktrees")
        try assert(records.count == 2, "Two repositories")
        try assert(records.map { $0["repositoryPath"] as? String } == [fixture.secondary.path, fixture.primary.path], "order: \(records)")
        try assert(records.map { $0["branch"] as? String } == ["auto", "auto"], "branches: \(records)")
        try assert(records.map { $0["isPending"] as? Bool } == [true, true], "pending: \(records)")
        try assert(records.map { $0["worktreePath"] as? String } == [fixture.secondary.path, fixture.primary.path], "worktrees: \(records)")
        try assert(records.map { $0["branchFrom"] as? String } == ["", ""], "branch-from stays undecided: \(records)")
        try assert(records.map { $0["mergeTarget"] as? String } == [nil, nil], "merge target stays undecided: \(records)")
        for repository in [fixture.secondary, fixture.primary] {
            try assert(try runGitOutput(repository, "branch", "--list", generatedBranch) == "", "No branch is created before the first send")
        }
        try assertTaskVisible(taskTitle, inColumn: "Backlog")
        try openTask(named: taskTitle)
        _ = try waitFor("task-view-title", timeout: .seconds(10))
        _ = try waitFor("conversation-repository-badge-secondary")
        _ = try waitFor("conversation-repository-badge-primary")
        try attach("separate-worktree-for-each-repository")
    }
}

extension LinuxUIFixture {
    /// An Agents info element's text or value, empty when it is absent.
    fileprivate func agentsText(_ id: String) -> String {
        accessibleLabelOrValue(of: (try? query(id)) ?? nil)
    }

    /// A provider's name in its Agents info block.
    fileprivate func providerName(_ name: String, in block: String) throws -> AccessibleElement {
        let container = try waitFor(block)
        return try unwrap(try queryAll("name:\(name)").first { contains(container, $0) }, "\(name) in \(block)")
    }

    /// The bottom of the sidebar within the window, as the macOS `visibleSidebarBottom`.
    fileprivate func visibleSidebarBottom() throws -> Int {
        let window = try windowBounds()
        return min(try waitFor("name:Kanban sidebar").bottom, window[1] + window[3])
    }

    /// Whether `condition` holds within `timeout`, without failing when it does not.
    fileprivate func waitUntilQuietly(timeout: Duration, _ condition: () throws -> Bool) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if (try? condition()) == true { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    fileprivate func contains(_ outer: AccessibleElement, _ inner: AccessibleElement) -> Bool {
        inner.left >= outer.left && inner.right <= outer.right && inner.top >= outer.top && inner.bottom <= outer.bottom
    }

    fileprivate func appWindowIDs() throws -> [String] {
        String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)], status: nil),
               as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// macOS keeps Plugins, Debug and Settings in its menu bar, so the window's content starts with
    /// its title bar and then the board's header. On Linux the window draws its own title bar
    /// (client-side decorations, with no window-manager frame) at the window's top edge: it shows
    /// the window's title and holds those commands, and the header follows it with no row between.
    fileprivate func assertWindowTitleBarHoldsAppCommands() throws {
        let window = try windowBounds()
        let extents = String(decoding: try command("/usr/bin/xprop", ["-id", try mainWindowID(), "_NET_FRAME_EXTENTS"], status: nil), as: UTF8.self)
        try assert(!extents.contains("=") || extents.contains("= 0, 0, 0, 0"),
                   "The window manager should draw no frame or title bar around the window: \(extents)")
        let found = try queryEach(["window-title-bar", "window-title", "debug-menu", "plugins-menu", "open-workspace-settings", "name:Kanban header"])
        let bar = try unwrap(found["window-title-bar"] ?? nil, "window title bar")
        let header = try unwrap(found["name:Kanban header"] ?? nil, "Kanban header")
        try assert(abs(bar.top - window[1]) <= 1 && abs(bar.left - window[0]) <= 1 && abs(bar.width - window[2]) <= 1,
                   "The title bar should span the window's top edge: bar=\(bar.bounds), window=\(window)")
        // A macOS title bar is 32 points tall, which is where the board's header starts there.
        try assert(abs(bar.height - 32) <= 1, "The title bar should be as tall as a macOS title bar: \(bar.bounds)")
        // The header's content sits its 24-point top inset below the title bar, with no row between.
        try assert(abs(header.top - window[1] - (32 + 24)) <= 2, "The board header should start right below the title bar: header=\(header.bounds), bar=\(bar.bounds), window=\(window)")
        let title = try unwrap(found["window-title"] ?? nil, "window title")
        try assert(title.text == "Playhouse — Playhouse UI Test Worktree" && contains(bar, title),
                   "The title bar should show the window's title: \(title.text) \(title.bounds)")
        // GTK's menu button reports its frame a pixel above the bar it is drawn in, so each control
        // is placed by its center.
        func inBar(_ element: AccessibleElement) -> Bool {
            element.midX >= bar.left && element.midX <= bar.right && element.midY >= bar.top && element.midY <= bar.bottom
        }
        for id in ["debug-menu", "plugins-menu", "open-workspace-settings"] {
            let control = try unwrap(found[id] ?? nil, id)
            try assert(control.enabled && inBar(control), "\(id) should sit in the window's title bar: \(control.bounds), bar=\(bar.bounds)")
        }
        // With no window-manager frame, the title bar carries the desktop's window buttons, after
        // the app's commands (the test desktop's layout puts them at the end).
        let settings = try unwrap(found["open-workspace-settings"] ?? nil, "Settings")
        for name in ["Minimize", "Close"] {
            let button = try waitFor("name:\(name)")
            try assert(button.enabled && inBar(button) && button.left >= settings.right,
                       "The title bar should end with the window's \(name) button: \(button.bounds), bar=\(bar.bounds), settings=\(settings.bounds)")
        }
        try attach("window-title-bar-holds-app-commands")
        try attach("window-title-bar", elementID: "window-title-bar")
    }

    fileprivate func appWindowTitle() throws -> String {
        String(decoding: try command("/usr/bin/xdotool", ["getwindowname", try mainWindowID()]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Shrinks the window's width to the minimum GTK allows, as the macOS helper drags its edge.
    fileprivate func narrowWindowToMinimumWidth() throws {
        let window = try windowBounds()
        // xdotool sizes the X window's client area while the frame measured here can include the
        // window's client-side decoration, so a height that comes back changed is resized again by
        // the difference: narrowing only the width, as the macOS case does.
        var height = window[3]
        for _ in 0..<2 {
            try command("/usr/bin/xdotool", ["windowsize", "--sync", try mainWindowID(), "200", String(height)], status: nil)
            var previous = try windowBounds()
            try waitUntil(timeout: .seconds(5), "The narrowed window settles") {
                Thread.sleep(forTimeInterval: 0.3)
                let current = try windowBounds()
                defer { previous = current }
                return current == previous && current[2] < window[2]
            }
            guard previous[3] != window[3] else { return }
            height += window[3] - previous[3]
        }
        let narrowed = try windowBounds()
        try assert(narrowed[3] == window[3], "Narrowing the window should keep its height: \(narrowed) vs \(window).")
    }

    /// Scrolls the wheel sideways over `anchor`: positive clicks move the content left.
    fileprivate func horizontalScroll(over anchor: AccessibleElement, clicks: Int) throws {
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(anchor.midX), String(anchor.midY)])
        try command("/usr/bin/xdotool", ["click", "--repeat", String(abs(clicks)), "--delay", "30", clicks > 0 ? "7" : "6"])
    }

    /// RGBA values at normalized points of an image file.
    fileprivate func imagePixels(_ url: URL, _ points: [[Double]]) throws -> [[Int]] {
        let sampling = """
            import json, sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGBA')
                print(json.dumps([image.getpixel((min(image.width - 1, int(x * image.width)), min(image.height - 1, int(y * image.height)))) for x, y in json.loads(sys.argv[2])]))
            """
        let encoded = String(decoding: try JSONEncoder().encode(points), as: UTF8.self)
        return try JSONDecoder().decode([[Int]].self, from: command("/usr/bin/python3", ["-c", sampling, url.path, encoded]))
    }

    fileprivate func imagePixelSize(_ url: URL) throws -> (width: Int, height: Int) {
        let size = try JSONDecoder().decode([Int].self, from: command("/usr/bin/python3", [
            "-c", "import json, sys\nfrom PIL import Image\nwith Image.open(sys.argv[1]) as image: print(json.dumps(list(image.size)))", url.path]))
        return (size[0], size[1])
    }

    private func launchBoardWhileDecodingLogo() throws {
        let bundle = try isolateAppBundle()
        let logo = bundle.appendingPathComponent("Assets/PlayhouseLogo.svg")
        let original = logo.appendingPathExtension("original")
        let opened = bundle.appendingPathComponent("logo-reader-opened")
        try FileManager.default.moveItem(at: logo, to: original)
        defer {
            if FileManager.default.fileExists(atPath: original.path) {
                try? FileManager.default.removeItem(at: logo)
                try? FileManager.default.moveItem(at: original, to: logo)
            }
        }
        try command("/usr/bin/mkfifo", [logo.path])

        // Hold the original SVG bytes until the real board appears. The app still uses its
        // normal asset reader, and the artwork check below samples the decoded logo.
        let release = Pipe()
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        writer.arguments = ["-c", """
            from pathlib import Path
            from shutil import copyfileobj
            import sys

            logo, original, opened = map(Path, sys.argv[1:])
            with logo.open("wb", buffering=0) as output:
                opened.touch()
                if sys.stdin.buffer.read(1):
                    with original.open("rb") as image:
                        copyfileobj(image, output)
            """, logo.path, original.path, opened.path]
        writer.standardInput = release
        try writer.run()
        defer {
            try? release.fileHandleForWriting.close()
            if writer.isRunning { writer.terminate() }
            writer.waitUntilExit()
        }

        try launchApp(defaultParent: fixture.parent.path)
        try waitUntil(timeout: .seconds(5), "The board opens the pending logo.") {
            FileManager.default.fileExists(atPath: opened.path)
        }
        try release.fileHandleForWriting.write(contentsOf: Data([1]))
        try waitUntil(timeout: .seconds(5), "The decoder reads the original bundled logo.") {
            !writer.isRunning
        }
        try assert(writer.terminationStatus == 0, "The bundled logo bytes should reach the app.")
        try waitUntil(timeout: .seconds(8), "The board displays the artwork read from the pipe.") {
            do {
                try assertPlayhouseLogoArtwork()
                return true
            } catch {
                return false
            }
        }
        try FileManager.default.removeItem(at: logo)
        try FileManager.default.moveItem(at: original, to: logo)
    }

    /// The header logo as drawn on screen, as the macOS `assertPlayhouseLogoArtwork` samples it.
    fileprivate func assertPlayhouseLogoArtwork() throws {
        try attach("playhouse-logo", elementID: "name:Playhouse logo")
        // Between the curtains below the stage the artwork is transparent, so the header behind it shows,
        // as it does around the title beside the logo.
        try attach("playhouse-logo-header-background", elementID: "board-title")
        let title = artifacts.appendingPathComponent("playhouse-logo-header-background.png")
        let background = try imagePixels(title, [[0.999, 0]])[0]
        let expected: [([Double], [Int], Int)] = [
            ([0.08, 0.18], [0, 152, 188], 30), ([0.45, 0.46], [0, 152, 188], 30), ([0.88, 0.16], [104, 61, 238], 30),
            ([0.50, 0.66], [249, 157, 33], 30), ([0.50, 0.88], Array(background.prefix(3)), 12),
        ]
        // GTK draws the 1132x1207 artwork at 47x50 pixels centered in its 50-point frame, so a sample point
        // that macOS's own resampling puts just inside a color can land on its antialiased edge here: each
        // color must show within two pixels of its point.
        let capture = artifacts.appendingPathComponent("playhouse-logo.png")
        let size = try imagePixelSize(capture)
        for point in expected {
            let x = Int(point.0[0] * Double(size.width)), y = Int(point.0[1] * Double(size.height))
            var around: [[Double]] = []
            for dy in -2...2 {
                for dx in -2...2 {
                    let px = Double(min(size.width - 1, max(0, x + dx))) + 0.5
                    let py = Double(min(size.height - 1, max(0, y + dy))) + 0.5
                    around.append([px / Double(size.width), py / Double(size.height)])
                }
            }
            let pixels = try imagePixels(capture, around)
            try assert(pixels.contains { zip($0.prefix(3), point.1).allSatisfy { abs($0 - $1) <= point.2 } },
                       "Logo at \(point.0): \(pixels[12]) vs \(point.1)")
        }
    }

    /// The checkout the runner's scripts come from (`/src` in Docker), whose identity the test
    /// build carries, and the folder of the app, CLI and daemon with their playhouse-identity.json.
    fileprivate var sourceCheckout: URL {
        URL(fileURLWithPath: scripts).deletingLastPathComponent().deletingLastPathComponent()
    }
    fileprivate var appDirectory: URL { URL(fileURLWithPath: cliPath).deletingLastPathComponent() }

    /// Runs a script with the runner's environment, which names the worktree the Docker checkout
    /// came from (PLAYHOUSE_SOURCE_*), and returns its status, output and errors.
    fileprivate func runCapturing(_ arguments: [String], environment overrides: [String: String?] = [:]) throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        var environment = ProcessInfo.processInfo.environment
        for (name, value) in overrides { environment[name] = value }
        process.environment = environment
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        final class Box: @unchecked Sendable { var data = Data() }
        let errorBox = Box()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errorBox.data = error.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: outputData, as: UTF8.self), String(decoding: errorBox.data, as: UTF8.self))
    }

    // case-contract: test_app_override_rejects_incompatible_bundles | Explicit app overrides reject obsolete compatibility metadata, foreign worktree or bridge identities, test IDs that do not match the current worktree, and nonisolated test data before launching; the current app preserves a saved draft across restart.
    func test_app_override_rejects_incompatible_bundles() throws {
        // Saving the untitled draft starts a title-generation turn; without a fixture that turn
        // runs an installed Codex CLI, whose retries keep writing diagnostics while the
        // launch-contract check compares them.
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        try saveNewTaskPromptAndReturnToBoard("Protected store", prompt: "Protected draft")
        terminateApp()
        // The bridge daemon outlives the window; let work it already accepted finish logging
        // before the check snapshots diagnostics.
        let diagnosticsURL = dataDirectory.appendingPathComponent("Diagnostics.jsonl")
        func diagnosticsSize() -> Int { ((try? FileManager.default.attributesOfItem(atPath: diagnosticsURL.path))?[.size] as? Int) ?? -1 }
        var settledSize = diagnosticsSize()
        var settledSince = Date()
        try waitUntil(timeout: .seconds(20), "Bridge diagnostics should settle after the window quits.") {
            let size = diagnosticsSize()
            if size != settledSize { settledSize = size; settledSince = Date() }
            return Date().timeIntervalSince(settledSince) >= 3
        }
        // The app is the folder holding the app, CLI, daemon and the identity they read.
        let check = try runCapturing([
            "/usr/bin/python3", sourceCheckout.appendingPathComponent("scripts/check-app-launch-contract.py").path,
            appDirectory.path, sourceCheckout.path, dataDirectory.path,
        ])
        try assert(check.status == 0, "App launch contract check failed: \(check.output)\n\(check.error)")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Protected store")
        try assert(try waitFor("message-composer").label == "Protected draft", "The current app keeps the saved draft across the restart.")
        try attach("protected-draft-after-restart")
    }

    // case-contract: test_worktree_app_profiles_isolate_identity_and_store | The primary and linked source worktrees resolve to stable, distinct app and XPC identities, build paths, data stores, logs, and managed worktree roots, with each log file and worktree root inside its data directory. The run.sh launch resolver replaces a PLAYHOUSE_DATA_DIRECTORY inherited from another Playhouse app's profile directory with the launching worktree's own and rejects any other foreign data directory, and run.sh drops PLAYHOUSE_BRIDGE_SERVICE_NAME and PLAYHOUSE_BRIDGE_SOCKET_PATH inherited from another Playhouse app, saying so, while keeping the launching worktree's own bridge. run.sh keeps this worktree's running app open during its build and stops this worktree's app and bridge daemon only once, after the build and right before it opens the app, so a daemon started from the previous build during the build cannot serve the new app. A saved conversation remains visible after an app restart.
    func test_worktree_app_profiles_isolate_identity_and_store() throws {
        let script = sourceCheckout.appendingPathComponent("scripts/app-profile.sh")
        func profile(for worktree: URL) throws -> [String: String] {
            let result = try runCapturing(["/bin/bash", script.path, worktree.path])
            try assert(result.status == 0, "Failed to resolve the worktree app profile: \(result.error)")
            return try unwrap(try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: String], "the profile")
        }

        let primary = try profile(for: fixture.primary)
        let linked = try profile(for: fixture.existingWorktree)
        try assert(primary["bundleID"] == "com.playhouse.app", "The primary checkout is the primary app: \(primary)")
        try assert(linked["kind"] == "linked", "The existing worktree is a linked profile: \(linked)")
        try assert(linked == (try profile(for: fixture.existingWorktree)), "A worktree's profile is stable.")
        for key in ["bundleID", "bridgeID", "derivedData", "dataDirectory", "logFile", "worktreeRoot"] {
            try assert(primary[key] != linked[key], "Separate source worktrees must isolate \(key).")
        }
        for appProfile in [primary, linked] {
            try assert(appProfile["worktreeRoot"] == appProfile["dataDirectory"].map {
                URL(fileURLWithPath: $0).appendingPathComponent("task-worktrees").path
            }, "Task worktrees must live inside the profile's data directory.")
            try assert(appProfile["logFile"] == appProfile["dataDirectory"].map {
                URL(fileURLWithPath: $0).appendingPathComponent("Diagnostics.jsonl").path
            }, "Diagnostics must live inside the profile's data directory.")
        }
        try assert(linked["bridgeID"] == linked["bundleID"].map { $0 + ".bridge" }, "The linked bridge is its app's.")
        // The app's XDG data folder, which ignores a relative XDG_DATA_HOME.
        let dataHome = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share").path
        let support = URL(fileURLWithPath: dataHome).appendingPathComponent("playhouse").path
        try assert(primary["dataDirectory"] == support, "The primary app keeps the XDG data folder: \(primary)")
        try assert(linked["dataDirectory"] == linked["key"].map { support + "/Worktrees/" + $0 },
                   "A linked app keeps its data under Worktrees/<key>: \(linked)")
        // scripts/run.sh launches with this resolver's directory. A value inherited from another
        // Playhouse app's agent session gives way to the profile's own.
        func launchDirectory(for worktree: URL, inherited: String?) throws -> (status: Int32, output: String, error: String) {
            try runCapturing([
                "/bin/bash", "-c", "source \"$1\"; playhouse_load_app_profile \"$2\"; playhouse_resolve_launch_data_directory",
                "launch-check", script.path, worktree.path,
            ], environment: ["PLAYHOUSE_DATA_DIRECTORY": inherited])
        }
        let primaryDirectory = try unwrap(primary["dataDirectory"])
        let linkedDirectory = try unwrap(linked["dataDirectory"])
        let otherLinkedDirectory = URL(fileURLWithPath: linkedDirectory).deletingLastPathComponent()
            .appendingPathComponent("w0123456789abcdef").path
        let acceptedLaunches: [(URL, String, String?, Bool)] = [
            (fixture.existingWorktree, linkedDirectory, nil, false),
            (fixture.existingWorktree, linkedDirectory, linkedDirectory, false),
            (fixture.existingWorktree, linkedDirectory, primaryDirectory, true),
            (fixture.existingWorktree, linkedDirectory, primaryDirectory + "/", true),
            (fixture.existingWorktree, linkedDirectory, otherLinkedDirectory, true),
            (fixture.primary, primaryDirectory, linkedDirectory, true),
        ]
        for (worktree, expected, inherited, ignored) in acceptedLaunches {
            let result = try launchDirectory(for: worktree, inherited: inherited)
            try assert(result.status == 0, result.error)
            try assert(result.output.trimmingCharacters(in: .whitespacesAndNewlines) == expected, "Inherited \(inherited ?? "nil"): \(result.output)")
            try assert(result.error.contains("inherited from another Playhouse app") == ignored, result.error)
        }
        let notAProfile = URL(fileURLWithPath: linkedDirectory).deletingLastPathComponent()
            .appendingPathComponent("not-a-profile").path
        for (worktree, inherited) in [
            (fixture.existingWorktree, dataDirectory.path),
            (fixture.existingWorktree, notAProfile),
            (fixture.primary, dataDirectory.path),
        ] {
            let result = try launchDirectory(for: worktree, inherited: inherited)
            try assert(result.status == 2, result.output)
            try assert(result.output.isEmpty, result.output)
            try assert(result.error.contains("PLAYHOUSE_DATA_DIRECTORY points elsewhere"), result.error)
        }
        // The launched app inherits run.sh's whole environment, so run.sh drops a bridge daemon
        // override inherited from another Playhouse app.
        func clearedBridge(service: String?, socket: String?) throws -> (status: Int32, output: String, error: String) {
            try runCapturing([
                "/bin/bash", "-c", "source \"$1\"; playhouse_load_app_profile \"$2\"; playhouse_clear_inherited_bridge_overrides; printf \"%s|%s\" \"${PLAYHOUSE_BRIDGE_SERVICE_NAME:-}\" \"${PLAYHOUSE_BRIDGE_SOCKET_PATH:-}\"",
                "bridge-check", script.path, fixture.existingWorktree.path,
            ], environment: ["PLAYHOUSE_BRIDGE_SERVICE_NAME": service, "PLAYHOUSE_BRIDGE_SOCKET_PATH": socket])
        }
        let ownBridge = try unwrap(linked["bridgeID"])
        let bridgeCases: [(String?, String?, String, Bool)] = [
            (try unwrap(primary["bridgeID"]), "/tmp/parent-bridge.sock", "|", true),
            (nil, "/tmp/parent-bridge.sock", "|", true),
            (ownBridge, "/tmp/own-bridge.sock", "\(ownBridge)|/tmp/own-bridge.sock", false),
            (nil, nil, "|", false),
        ]
        for (service, socket, expected, ignored) in bridgeCases {
            let result = try clearedBridge(service: service, socket: socket)
            try assert(result.status == 0, result.error)
            try assert(result.output == expected, "Inherited \(service ?? "nil") / \(socket ?? "nil"): \(result.output)")
            try assert(result.error.contains("inherited from another Playhouse app") == ignored, result.error)
        }
        // On Linux run.sh hands over to scripts/linux/run.sh, which builds with SwiftPM and starts
        // the GTK app in its own session, with the same order of steps as on macOS.
        let scripts = script.deletingLastPathComponent()
        let topRunScript = try String(contentsOf: scripts.appendingPathComponent("run.sh"), encoding: .utf8)
        try assert(topRunScript.contains("exec bash \"${repository_root}/scripts/linux/run.sh\""), "run.sh must hand over to the Linux launcher.")
        let runScript = try String(contentsOf: scripts.appendingPathComponent("linux/run.sh"), encoding: .utf8)
        try assert(runScript.contains("playhouse_clear_inherited_bridge_overrides\nsetsid -f env"),
                   "run.sh must clear inherited bridge overrides right before it opens the app.")
        try assert(runScript.contains("terminate_running_playhouse \"now that the new build is ready\"\nplayhouse_clear_inherited_bridge_overrides\nsetsid -f env"),
                   "run.sh must stop a daemon started from the previous build right before it opens the app.")
        let buildIndex = try unwrap(runScript.range(of: "bash \"${repository_root}/scripts/linux/build-app.sh\"")).lowerBound
        let relaunchStopIndex = try unwrap(runScript.range(of: "terminate_running_playhouse \"now that the new build is ready\"")).lowerBound
        try assert(buildIndex < relaunchStopIndex, "run.sh must stop the previous build's processes after the build finishes.")
        try assert(runScript.components(separatedBy: "\nterminate_running_playhouse ").count - 1 == 1,
                   "run.sh must keep the running app open during the build and stop it only once, after the build.")
        // The app, CLI and daemon read the identity scripts/app-profile.sh wrote beside them.
        let identityData = try Data(contentsOf: appDirectory.appendingPathComponent("playhouse-identity.json"))
        let identity = try unwrap(try JSONSerialization.jsonObject(with: identityData) as? [String: Any], "the build identity")
        let launchedIdentifier = try unwrap(identity["applicationIdentifier"] as? String, "the application identifier")
        let sourceProfile = try profile(for: sourceCheckout)
        try assert(launchedIdentifier.hasPrefix(try unwrap(sourceProfile["bundleID"]) + ".e2e."),
                   "The test app must use the actual source checkout's identity, not a repository fixture's identity.")
        try assert(identity["sourceWorktree"] as? String == sourceProfile["root"], "The build names its source worktree: \(identity)")
        let serviceName = launchedIdentifier + ".bridge"
        try assert(identity["bridgeIdentifier"] as? String == serviceName, "The build names that bridge: \(identity)")
        try assert(ProcessInfo.processInfo.environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] == nil, "Use the build's default bridge service.")
        let runtime = try unwrap(ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"])
        let digest = String(decoding: try command("/usr/bin/sha256sum", [], status: 0, input: Data(serviceName.utf8)), as: UTF8.self)
        let socket = URL(fileURLWithPath: runtime).appendingPathComponent("playhouse").appendingPathComponent(String(digest.prefix(32)) + ".sock")
        try assert(dataDirectory.path != primary["dataDirectory"], "The test app must not use the primary data folder.")
        try assert(dataDirectory.path != linked["dataDirectory"], "The test app must not use the linked data folder.")

        try launchApp(defaultParent: fixture.parent.path)
        let gtkIdentity = try runCapturing([
            "/usr/bin/gdbus", "call", "--session", "--dest", "org.freedesktop.DBus",
            "--object-path", "/org/freedesktop/DBus", "--method", "org.freedesktop.DBus.NameHasOwner",
            launchedIdentifier,
        ], environment: [:])
        try assert(gtkIdentity.status == 0 && gtkIdentity.output.contains("true"), "GTK must register the build identity: \(gtkIdentity)")
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        try saveNewTaskPromptAndReturnToBoard("Worktree profile", prompt: "Keep this draft after restart.")
        try assert(FileManager.default.fileExists(atPath: socket.path), "The daemon must serve the identity-derived socket.")
        try assert(try taskRecord(named: "Worktree profile")?["status"] as? String == "Backlog", "The saved draft is a Backlog task.")
        try relaunchApp()
        try openTask(named: "Worktree profile")
        try assert(try waitFor("message-composer").label == "Keep this draft after restart.", "The draft stays after the restart.")
        try attach("worktree-profile-draft-after-restart")
        let store = dataDirectory.appendingPathComponent("Playhouse-v3.sqlite")
        try assert(FileManager.default.fileExists(atPath: store.path), "The isolated store exists.")
        let loggedStorePaths = try diagnosticEvents().compactMap { $0["storePath"] as? String }
        try assert(loggedStorePaths.contains(store.path), "The test app's bridge log must name its isolated store.")
        let primaryDataDirectory = try unwrap(primary["dataDirectory"])
        try assert(!loggedStorePaths.contains(where: { $0.hasPrefix(primaryDataDirectory) }), "The test app's log must not route to the primary store.")
    }
}

extension LinuxUIFixture {
    static let cases01: [String: LinuxUICase] = [
        "test_task_creation_supports_non_git_folder_only_context": { try $0.test_task_creation_supports_non_git_folder_only_context() },
        "test_service_reports_bridge_version": { try $0.test_service_reports_bridge_version() },
        "test_agents_info_usage_recovers_when_account_reads_fail": { try $0.test_agents_info_usage_recovers_when_account_reads_fail() },
        "test_agents_info_shows_provider_usage_and_accounts": { try $0.test_agents_info_shows_provider_usage_and_accounts() },
        "test_task_creation_rejects_invalid_title_roots_and_missing_folder": { try $0.test_task_creation_rejects_invalid_title_roots_and_missing_folder() },
        "test_task_creation_persists_ordered_roots_across_fresh_connections": { try $0.test_task_creation_persists_ordered_roots_across_fresh_connections() },
        "test_task_creation_reuses_existing_branch_worktree": { try $0.test_task_creation_reuses_existing_branch_worktree() },
        "test_task_creation_creates_worktrees_in_multiple_repositories": { try $0.test_task_creation_creates_worktrees_in_multiple_repositories() },
        "test_rootless_claude_resume_keeps_session_working_folder": { try $0.test_rootless_claude_resume_keeps_session_working_folder() },
        "test_app_override_rejects_incompatible_bundles": { try $0.test_app_override_rejects_incompatible_bundles() },
        "test_worktree_app_profiles_isolate_identity_and_store": { try $0.test_worktree_app_profiles_isolate_identity_and_store() },
    ]
}
