import Foundation

/// Helpers only the Cases28 ports (mentions and rules) use.
extension LinuxUIFixture {
    /// The path with its symlinks resolved, as the macOS suite's `realPath(String)`.
    func realPath28(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// Opens a rule's actions menu and waits for its first item, as the macOS `openRuleActions`.
    func openRuleActions(_ key: String) throws {
        try waitUntil(timeout: .seconds(10), "\(key) should have an actions menu.") {
            try query("rule-actions-\(key)") != nil && query("rule-editor-panel") == nil && query("new-rule-panel") == nil
        }
        let actions = try waitFor("rule-actions-\(key)")
        try click(actions)
        if (try? menuItem("rule-reveal-\(key)", title: "Reveal in Finder", timeout: .seconds(3))) == nil { try click(actions) }
        let reveal = try menuItem("rule-reveal-\(key)", title: "Reveal in Finder")
        try assertMenuRowsUnique(around: reveal.id.flatMap { $0.isEmpty ? nil : $0 } ?? "name:Reveal in Finder")
    }

    /// Whether the open menu offers an item with identifier `identifier` or titled `title`.
    func menuOffers(_ identifier: String, title: String) -> Bool {
        exists(identifier) || exists("name:\(title)")
    }

    /// The open pull-down's item titled `title`, as macOS `app.menuItems[title]`: a GTK menu row is
    /// a button without an identifier, so a same-named control elsewhere (a repository chip) is skipped.
    func popupMenuItem(_ title: String, timeout: Duration = .seconds(5)) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "The open menu should offer \(title).") {
            let data = try command("/usr/bin/python3", [
                "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", "name:\(title)", "--all", "--role", "button",
            ])
            found = try JSONDecoder().decode([AccessibleElement].self, from: data).last { ($0.id ?? "").isEmpty && $0.width > 0 }
            return found != nil
        }
        return try unwrap(found, title)
    }

    /// Types `text` with each line break as a Return key press (xdotool types "\n" as a key a
    /// GtkTextView ignores), as XCUITest's `typeText` does with a multi-line string.
    func typeLines(_ text: String) throws {
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            // `--` so a line that starts with "-" (a Markdown list item) is typed, not read as an option.
            if !line.isEmpty { _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "--delay", "12", "--", line]) }
            if index < lines.count - 1 { try keys("Return") }
        }
    }

    /// A text control's content (GTK reads a text view's text as its accessible text).
    func textOf(_ id: String) -> String? {
        guard let element = (try? query(id)) ?? nil else { return nil }
        return element.text ?? element.name
    }
}

extension LinuxUIFixture {
    /// The rows of the open pull-down menu holding `item` (identifier or `name:` title), read from
    /// its popover menu: each row's identifier and title, as the macOS menu snapshot's items.
    func openMenuRows(around item: String) throws -> [(id: String, title: String)] {
        let script = """
        import importlib.util, json, sys
        spec = importlib.util.spec_from_file_location("aw", sys.argv[1]); aw = importlib.util.module_from_spec(spec); spec.loader.exec_module(aw)
        bus = aw.Bus()
        bus_name = aw.application(bus, int(sys.argv[2]))
        tree = aw.Tree(bus, bus_name) if bus_name else None
        anchor = next((node for node in tree.descendants(tree.root, showing_only=True) if aw.matches_id(node, sys.argv[3])), None) if tree else None
        menu = None
        if anchor is not None:
            menu = next((node for node in [anchor, *tree.ancestors(anchor)] if node.role_name in ("menu", "popup menu")), None)
        rows = []
        if menu is not None:
            for node in tree.descendants(menu, showing_only=True):
                if node is not menu and node.role_name in ("button", "push button", "menu item", "toggle button", "check menu item"):
                    rows.append({"id": node.accessible_id or "", "title": node.name or aw.node_text(tree, node) or ""})
        print(json.dumps({"found": menu is not None, "rows": rows}))
        """
        let output = try command("/usr/bin/python3", ["-c", script, "\(scripts)/accessible-window.py", String(app.processIdentifier), item])
        let decoded = try unwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any], "The open menu can be read.")
        try assert(decoded["found"] as? Bool == true, "The open menu holding \(item) can be read.")
        return ((decoded["rows"] as? [[String: String]]) ?? []).map { (id: $0["id"] ?? "", title: $0["title"] ?? "") }
    }

    /// Fails when a row of the open menu holding `item` shows twice or is empty, as the macOS
    /// `assertMenuRowsUnique`: a menu rebuilt from stale items would repeat or blank its rows.
    func assertMenuRowsUnique(around item: String) throws {
        let rows = try openMenuRows(around: item)
        try assert(!rows.isEmpty, "The open menu has rows.")
        let identifiers = rows.map(\.id).filter { !$0.isEmpty }
        let titles = rows.map(\.title).filter { !$0.isEmpty }
        try assert(identifiers.count == Set(identifiers).count, "Each menu row is shown once: \(identifiers)")
        try assert(titles.count == Set(titles).count, "Each menu row is shown once: \(titles)")
        try assert(!rows.contains { $0.title.isEmpty }, "No menu row is empty: \(rows.map { "\($0.id)|\($0.title)" })")
    }
}
