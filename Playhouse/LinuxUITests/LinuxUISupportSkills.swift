import Foundation

/// Linux versions of the macOS suite's Skills, Rules and MCP page helpers (PlayhouseUITestSupport01/02),
/// shared by Cases27–29.
extension LinuxUIFixture {
    var skillsHome: URL { dataDirectory.appendingPathComponent("skills-home", isDirectory: true) }
    var skillsCodexHome: URL { dataDirectory.appendingPathComponent("codex-home", isDirectory: true) }
    var rulesClaudeConfig: URL { skillsHome.appendingPathComponent(".claude", isDirectory: true) }
    var rulesManaged: URL { skillsHome.appendingPathComponent("managed/ClaudeCode", isDirectory: true) }
    var mcpClaudeState: URL { skillsHome.appendingPathComponent(".claude.json") }
    var mcpCodexConfig: URL { skillsCodexHome.appendingPathComponent("config.toml") }
    var mcpManaged: URL { rulesManaged.appendingPathComponent("managed-mcp.json") }

    // MARK: - Fixtures

    func makeSkillRepository(_ name: String, skills: [String: String], links: [String: String] = [:]) throws -> URL {
        let repository = dataDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try runGit(repository, "init", "-q", "-b", "main")
        try "# \(name)\n".write(to: repository.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        for (relative, text) in skills {
            let file = repository.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        for (relative, target) in links {
            let link = repository.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        }
        try runGit(repository, "add", "-A")
        try runGit(repository, "-c", "user.name=Playhouse Test", "-c", "user.email=playhouse@example.com", "commit", "-q", "-m", "Skills fixture")
        return repository
    }

    func skillManifest(_ name: String, _ description: String, body: String = "Follow these steps.") -> String {
        "---\nname: \(name)\ndescription: \(description)\n---\n\n\(body)\n"
    }

    func writeSkill(in folder: URL, _ name: String, _ description: String) throws {
        let directory = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try skillManifest(name, description).write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    func writeRuleFile(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func writeMcpJSON(_ url: URL, _ value: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        try writeRuleFile(url, String(decoding: data, as: UTF8.self) + "\n")
    }

    func readMcpJSON(_ url: URL) throws -> [String: Any] {
        try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], "JSON object in \(url.path)")
    }

    /// The SHA-256 store folder `PrivateSkillStore` keys by the source repository's path.
    func privateSkillStore(_ repository: URL) throws -> URL {
        let digest = String(decoding: try command("/usr/bin/sha256sum", [], status: 0, input: Data(repository.path.utf8)), as: UTF8.self).prefix(12)
        return dataDirectory.appendingPathComponent("private-skills/\(repository.lastPathComponent)-\(digest)", isDirectory: true)
    }

    func createSkillsTask(_ title: String, repositories: [URL], provider: String? = nil) throws -> [String: Any] {
        var command = ["task", "create", "--title", title, "--prompt", "Fixture task description."]
        if let provider { command += ["--provider", provider] }
        let taskID = try unwrap(try cli(command)["id"] as? String, "created task ID")
        let added = try cli(["task", "repository", "add-batch", taskID] + repositories.flatMap { ["--repo", $0.path] })
        let records = try unwrap(added["repositoryWorktrees"] as? [[String: Any]], "repository worktrees")
        try assert(records.allSatisfy { $0["isPending"] as? Bool == false }, "Adding repositories creates their worktrees.")
        return added
    }

    func boardTaskRecords() throws -> [[String: Any]] {
        try unwrap(try cli(["board", "list"])["tasks"] as? [[String: Any]], "board tasks")
    }

    /// The entries of a Claude fixture's `.history` with a user message.
    func claudeTurns(_ historyURL: URL) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: historyURL),
              let history = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (history["turns"] as? [[String: Any]] ?? []).filter { ($0["userText"] as? String)?.isEmpty == false }
    }

    /// The JSON a Codex fixture's `.history` holds.
    func codexFixtureHistory(_ historyURL: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: historyURL) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: - Catalogs

    func skillCatalog(taskID: String? = nil, includeBundled: Bool = false) throws -> [String: Any] {
        var command = ["skills", "list"]
        if let taskID { command += ["--task", taskID] }
        if includeBundled { command += ["--include-bundled", "true"] }
        return try cli(command)
    }

    func skillsByName(_ skills: Any?) -> [String: [String: Any]] {
        Dictionary(((skills as? [[String: Any]]) ?? []).compactMap { skill in
            (skill["name"] as? String).map { ($0, skill) }
        }, uniquingKeysWith: { first, _ in first })
    }

    func ruleCatalog(taskID: String? = nil) throws -> [String: Any] {
        var command = ["rules", "list"]
        if let taskID { command += ["--task", taskID] }
        return try cli(command)
    }

    func rulesByID(_ catalog: [String: Any]) -> [String: [String: Any]] {
        let sections = (catalog["repositories"] as? [[String: Any]]) ?? []
        let rules = sections.flatMap { ($0["rules"] as? [[String: Any]]) ?? [] }
            + ((catalog["global"] as? [[String: Any]]) ?? []) + ((catalog["managed"] as? [[String: Any]]) ?? [])
        return Dictionary(rules.compactMap { rule in (rule["id"] as? String).map { ($0, rule) } }, uniquingKeysWith: { first, _ in first })
    }

    func mcpCatalog(taskID: String? = nil) throws -> [String: Any] {
        var command = ["mcp", "list"]
        if let taskID { command += ["--task", taskID] }
        return try cli(command)
    }

    func mcpServersByID(_ catalog: [String: Any]) -> [String: [String: Any]] {
        let sections = (catalog["repositories"] as? [[String: Any]]) ?? []
        let servers = sections.flatMap { ($0["servers"] as? [[String: Any]]) ?? [] }
            + ((catalog["global"] as? [[String: Any]]) ?? []) + ((catalog["managed"] as? [[String: Any]]) ?? [])
        return Dictionary(servers.compactMap { server in (server["id"] as? String).map { ($0, server) } }, uniquingKeysWith: { first, _ in first })
    }
}

/// The Skills page's UI helpers.
extension LinuxUIFixture {
    /// Whether `condition` comes to hold within `timeout`, as the macOS `waitUntil` that returns a Bool.
    func eventually(_ timeout: Duration = .seconds(10), _ condition: () throws -> Bool) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            let started = ContinuousClock.now
            if (try? condition()) == true { return true }
            if started >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    func exists(_ id: String, containing: String? = nil) -> Bool { ((try? query(id, containing: containing)) ?? nil) != nil }

    func openSkillsPage() throws {
        try click(waitFor("open-skills-button", timeout: .seconds(15)))
        _ = try waitFor("skills-page", timeout: .seconds(10))
        try waitForAbsence("skills-loading", timeout: .seconds(10))
    }

    func openRulesPage() throws {
        try openSkillsPage()
        try assert(accessibleLabelOrValue(of: try waitFor("skills-title")) == "Skills, Rules & MCP", "The page is titled Skills, Rules & MCP.")
        try selectSkillsTab("Rules", picker: "skills-kind-picker")
        _ = try waitFor("rules-page", timeout: .seconds(10))
        try waitForAbsence("rules-loading", timeout: .seconds(10))
    }

    func openMcpPage() throws {
        try openSkillsPage()
        try assert(accessibleLabelOrValue(of: try waitFor("skills-title")) == "Skills, Rules & MCP", "The page is titled Skills, Rules & MCP.")
        try selectSkillsTab("MCP", picker: "skills-kind-picker")
        _ = try waitFor("mcp-page", timeout: .seconds(10))
        try waitForAbsence("mcp-loading", timeout: .seconds(10))
    }

    /// The anchor value a section's identifier ends with, as the macOS `anchorValue`.
    static func anchorValue(_ label: String) -> String {
        label.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// Clicks the segment labeled `label` of a segmented picker.
    func selectSkillsTab(_ label: String, picker identifier: String = "skills-tab-picker") throws {
        _ = try waitFor(identifier, timeout: .seconds(5))
        // Describing an element takes several accessibility calls, so describing every node in the
        // picker has taken a minute on a loaded machine. The segment named `label` is described
        // alone; every node is read only when no segment carries the label as its name.
        let named = try queryInside(identifier, id: "name:\(label)")
        let segments = named.isEmpty ? try queryInside(identifier) : named
        guard let segment = segments.first(where: { $0.label == label || $0.name == label }) else {
            throw LinuxUITestFailure(message: "\(identifier) has no \(label) tab: \(segments.map(\.label))")
        }
        try click(segment)
        if identifier.hasSuffix("-tab-picker") {
            _ = try? waitForStableFrame("\(identifier.dropLast("-tab-picker".count))-group-\(Self.anchorValue(label))", timeout: .seconds(3))
        }
    }

    func skillText(_ name: String) -> [String] {
        guard let text = (try? query("skill-text-\(name)")) ?? nil else { return [] }
        return [text.name, text.label, text.value ?? ""]
    }

    func isSkillOn(_ name: String) -> Bool { skillText(name).contains(name) && !isSkillOff(name) }
    func isSkillOff(_ name: String) -> Bool { skillText(name).contains("\(name), off") }

    func toggleSkill(_ name: String) throws {
        try clickSkillMenuItem(skill: name, item: "skill-toggle-\(name)", title: isSkillOn(name) ? "Disable" : "Enable")
    }

    func useSkill(_ name: String) throws {
        try clickSkillMenuItem(skill: name, item: "skill-use-\(name)", title: "Use")
    }

    /// The menu item with identifier `identifier`, or else the one titled `title`.
    func menuItem(_ identifier: String, title: String, timeout: Duration = .seconds(5)) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "The menu should offer \(title).") {
            found = try query(identifier) ?? query("name:\(title)")
            return found != nil
        }
        return try unwrap(found, title)
    }

    func clickMenuItem(opening actionsID: String, item identifier: String, title: String) throws {
        // Rest the pointer on the button first: a row's hover state changes as the pointer enters
        // it, and GTK drops a click xdotool sends in the same instant as that entry.
        try hover(waitFor(actionsID, timeout: .seconds(10)))
        Thread.sleep(forTimeInterval: 0.3)
        try click(waitFor(actionsID))
        try click(menuItem(identifier, title: title))
    }

    func clickSkillMenuItem(skill: String, item identifier: String, title: String) throws {
        try clickMenuItem(opening: "skill-actions-\(skill)", item: identifier, title: title)
    }

    func clickRuleMenuItem(rule key: String, item identifier: String, title: String) throws {
        // As the macOS helper: open the menu through openRuleActions, which checks its rows.
        try hover(waitFor("rule-actions-\(key)", timeout: .seconds(10)))
        Thread.sleep(forTimeInterval: 0.3)
        try openRuleActions(key)
        try click(menuItem(identifier, title: title))
    }

    func clickMcpMenuItem(server key: String, item identifier: String, title: String) throws {
        // As the macOS helper, every row of the server's menu is checked to show once before the click.
        try hover(waitFor("mcp-actions-\(key)", timeout: .seconds(10)))
        Thread.sleep(forTimeInterval: 0.3)
        try click(waitFor("mcp-actions-\(key)"))
        let row = try menuItem(identifier, title: title)
        try assertMenuRowsUnique(around: row.id.flatMap { $0.isEmpty ? nil : $0 } ?? "name:\(title)")
        try click(row)
    }

    func clickDialogButton(_ identifier: String, title: String) throws {
        var found: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The dialog should offer \(title).") {
            found = try query(identifier) ?? query("name:\(title)")
            return found != nil
        }
        try click(try unwrap(found, title))
    }

    /// Rests the pointer on a row until its hint shows, as the macOS `revealHint`.
    @discardableResult
    func revealHint(_ hintIdentifier: String, row rowIdentifier: String) throws -> AccessibleElement {
        // The center of a row with a Fix button can land in the gap after its name.
        let hoverTarget = rowIdentifier
            .replacingOccurrences(of: "rule-row-", with: "rule-name-", options: .anchored)
            .replacingOccurrences(of: "mcp-row-", with: "mcp-name-", options: .anchored)
        for attempt in 0..<3 {
            // A list scrolled back to its top (say, after its search is cleared) can leave the row
            // clipped below its edge, where the pointer rests on what is drawn there instead, so a
            // retry first scrolls the row fully into its list, as the macOS `revealHint` does.
            if attempt > 0, let list = [("mcp-row-", "mcp-list"), ("rule-row-", "rules-list")]
                .first(where: { rowIdentifier.hasPrefix($0.0) })?.1, try query(list) != nil {
                try assert(try scrollFullyIntoView(rowIdentifier, in: list), "\(rowIdentifier) should scroll fully into its list.")
            }
            try hover(waitFor(hoverTarget, timeout: .seconds(10)))
            if let hint = try? waitFor(hintIdentifier, timeout: .seconds(3)) { return hint }
            // Leave the row and come back, so its hover tracking sees a fresh entry.
            try hover(waitFor("skills-title"))
        }
        throw LinuxUITestFailure(message: "Resting on \(rowIdentifier) should show its hint.")
    }

    @discardableResult
    func revealSkillHint(_ name: String) throws -> AccessibleElement { try revealHint("skill-hint-\(name)", row: "skill-row-\(name)") }
    @discardableResult
    func revealRuleHint(_ key: String) throws -> AccessibleElement { try revealHint("rule-hint-\(key)", row: "rule-row-\(key)") }
    @discardableResult
    func revealMcpHint(_ key: String) throws -> AccessibleElement { try revealHint("mcp-hint-\(key)", row: "mcp-row-\(key)") }

    func selectionCount() -> String { accessibleLabelOrValue(of: (try? query("skills-selection-count")) ?? nil) }

    /// Whether a row `rowIdentifier` shows inside the section `sectionIdentifier`.
    func isListed(_ rowIdentifier: String, inSection sectionIdentifier: String) -> Bool {
        ((try? queryInside(sectionIdentifier, id: rowIdentifier)) ?? []).isEmpty == false
    }

    /// Clicks `control` and waits for the panel `identifier` to show and settle.
    func openPanel(_ identifier: String, with control: AccessibleElement, timeout: Duration = .seconds(5)) throws -> Bool {
        try click(control)
        guard (try? waitFor(identifier, timeout: timeout)) != nil else { return false }
        return (try? waitForStableFrame(identifier)) != nil
    }

    /// Presses and holds the left button on `element`, as XCUITest's `press(forDuration:)`.
    func press(_ element: AccessibleElement, duration: TimeInterval = 1.0) throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.midX), String(element.midY), "mousedown", "1"])
        Thread.sleep(forTimeInterval: duration)
        _ = try command("/usr/bin/xdotool", ["mouseup", "1"])
    }

    /// Whether a switch or checkbox is on, as the macOS `isOn`.
    func isOn(_ toggle: AccessibleElement) -> Bool {
        toggle.checked == true || toggle.value == "1"
    }

    /// A provider badge inside its row (`skill-provider-<key>-<providers>`), as the macOS `rowBadge`;
    /// nil when the row shows no such badge.
    func rowBadge(_ identifier: String) throws -> AccessibleElement? {
        for kind in ["skill", "rule", "mcp"] where identifier.hasPrefix("\(kind)-provider-") {
            var key = String(identifier.dropFirst("\(kind)-provider-".count))
            // The badge's suffix is `-both` or the providers it names, such as `-codex-opencode`.
            if key.hasSuffix("-both") { key.removeLast("-both".count) }
            while let provider = ["claude", "codex", "opencode"].first(where: { key.hasSuffix("-\($0)") }) { key.removeLast(provider.count + 1) }
            _ = try waitFor("\(kind)-row-\(key)", timeout: .seconds(10))
            guard let badge = try queryInside("\(kind)-row-\(key)", id: identifier).first else { return nil }
            // A logo badge is an image in an unnamed wrapper (GTK forbids naming its generic
            // role), so the image inside carries the label macOS reads from the badge.
            guard badge.label.isEmpty else { return badge }
            return try queryInside(identifier).first { !$0.label.isEmpty } ?? badge
        }
        throw LinuxUITestFailure(message: "\(identifier) is not a provider badge.")
    }

    /// The providers a row's badge names, as the macOS `rowProviders`.
    func rowProviders(_ base: String) throws -> Set<String> {
        let providers = ["claude", "codex", "opencode"]
        if try rowBadge("\(base)-both") != nil { return Set(providers) }
        for mask in 1..<(1 << providers.count) {
            let named = providers.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            guard named.count < providers.count else { continue }
            if try rowBadge("\(base)-" + named.joined(separator: "-")) != nil { return Set(named) }
        }
        return []
    }

    private static let hintDetailFields = [
        ("rule", ["summary", "paths", "linked", "native", "issue", "always-on", "shared", "location"]),
        ("mcp", ["summary", "transport", "native", "env", "issue", "limitation", "always-on", "shared", "location"]),
    ]

    /// A detail shown only in a rule or MCP server's hover hint, such as `rule-summary-<key>`: rests
    /// the pointer on its row so the hint shows, then returns the detail, or nil when the showing
    /// hint has no such detail.
    func hintDetail(_ identifier: String) throws -> AccessibleElement? {
        for (kind, fields) in Self.hintDetailFields {
            for field in fields where identifier.hasPrefix("\(kind)-\(field)-") {
                let key = String(identifier.dropFirst("\(kind)-\(field)-".count))
                try revealHint("\(kind)-hint-\(key)", row: "\(kind)-row-\(key)")
                return try query(identifier)
            }
        }
        throw LinuxUITestFailure(message: "\(identifier) is not a hint detail.")
    }

    /// Moves the pointer off the list onto the page's title and waits for its hints to close.
    func restPointerOffList(hints prefix: String) throws {
        try hover(waitFor("skills-title"))
        try waitForAbsence("\(prefix)*", timeout: .seconds(5))
    }
}

/// The Rules and MCP lists' section anchors and the narrow modal's layout, as the macOS
/// `jumpToSection`, `assertSkillsModalLayout` and `assertRowFitsSkillsModal` (Cases28–29).
extension LinuxUIFixture {
    /// Clicks a section anchor and checks it scrolls `<kind>-list` to the section.
    func jumpToSection(_ label: String, picker identifier: String) throws {
        let kind = String(identifier.dropLast("-tab-picker".count))
        let sectionID = "\(kind)-group-\(Self.anchorValue(label))", listID = "\(kind)-list"
        let section = try waitFor(sectionID, timeout: .seconds(5))
        let list = try waitFor(listID)
        let before = section.top - list.top
        try assert(abs(before) >= 40, "The \(label) section already sits at the top of \(listID), so its anchor can't be tested from here.")
        try selectSkillsTab(label, picker: identifier)
        var offset = before
        try waitUntil(timeout: .seconds(5), "The \(label) anchor scrolls \(listID) to its section (\(before) → \(offset)).") {
            guard let section = try query(sectionID), let list = try query(listID) else { return false }
            offset = section.top - list.top
            return abs(offset) < 40 || (offset < before - 20 && offset >= -1 && offset < list.height - 40)
        }
    }

    func assertSkillsModalLayout(search: String, newButton: String, anchors: String) throws {
        let title = try waitFor("skills-title"), close = try waitFor("skills-back-button")
        let tabs = try waitFor("skills-kind-picker"), field = try waitFor(search), new = try waitFor(newButton), jump = try waitFor(anchors)
        try assert(abs(close.midY - title.midY) <= 4, "The close button sits level with the icon in the header.")
        try assert(abs(tabs.midY - title.midY) <= 4, "The tabs sit in the header, beside its icon.")
        try assert(tabs.left >= title.right, "The tabs follow the header's icon.")
        try assert(tabs.right <= close.left, "The close button stays at the header's end.")
        try assert(field.top >= tabs.bottom, "The search row sits below the header.")
        try assert(abs(field.midY - new.midY) <= 8, "The search and its New button share one row.")
        // The card is a narrow column, so the search fills what its New button leaves of the row.
        let page = try waitFor("skills-page")
        try assert(title.left >= page.left, "The header's icon stays inside the card.")
        try assert(close.right <= page.right + 1, "The close button stays inside the card.")
        try assert(field.left - page.left < 60, "The search starts at its row's start.")
        try assert(new.left - field.right < 24, "The search reaches its New button.")
        try assert(Double(field.width) > Double(page.width) * 0.4, "The search fills its row.")
        try assert(new.right <= page.right, "The New button fits inside the card.")
        try assert(jump.top >= field.bottom, "The anchors sit on their own row below the search.")
    }

    func assertRowFitsSkillsModal(_ rowID: String, name: String) throws {
        let page = try waitFor("skills-page"), row = try waitFor(rowID), nameFrame = try waitFor(name)
        try assert(row.left >= page.left - 1, "\(rowID) starts inside the card.")
        try assert(row.right <= page.right + 1, "\(rowID) ends inside the card.")
        try assert(nameFrame.left >= row.left - 1, "\(name) shows inside its row.")
        try assert(nameFrame.width > 40, "\(name) keeps room to show in the narrow card.")
    }

    /// Scrolls the wheel over `scrollView` until `element` shows wholly inside it, with `margin`
    /// pixels to spare where it fits, as the macOS `scrollFullyIntoView`.
    @discardableResult
    func scrollFullyIntoView(_ elementID: String, in scrollViewID: String, margin: Int = 8) throws -> Bool {
        for _ in 0..<40 {
            guard let viewport = try query(scrollViewID), let frame = try query(elementID) else { return false }
            let down: Bool
            if frame.height > viewport.height {
                let offset = frame.top - viewport.top
                if abs(offset) <= 4 { return true }
                down = offset > 0
            } else {
                // An element nearly as tall as the viewport fits only with a smaller margin.
                let margin = min(margin, (viewport.height - frame.height) / 2)
                if frame.top < viewport.top + margin - 1 {
                    down = false
                } else if frame.bottom > viewport.bottom - margin + 1 {
                    down = true
                } else {
                    return true
                }
            }
            try scroll(over: viewport, clicks: down ? 1 : -1)
            Thread.sleep(forTimeInterval: 0.15)
        }
        return false
    }
}
