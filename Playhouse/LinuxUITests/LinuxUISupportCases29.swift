import Foundation

/// Helpers only the MCP cases (Cases29) use.
extension LinuxUIFixture {
    /// Clicks a text editor and types `text` into it, as the macOS `typeIntoField`: each line
    /// is typed after `--`, since one may start with a dash (an argument such as `-y`) that
    /// xdotool would take as its own option, and the lines are split with Return, which
    /// `xdotool type` doesn't press for a newline in a GTK text view.
    func typeEditorLines(into id: String, text: String) throws {
        try click(waitFor(id))
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { try keys("Return") }
            if !line.isEmpty { _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "--delay", "12", "--", line]) }
        }
    }

    /// Moves the pointer onto a control in a server row, lets the row take the pointer's entry,
    /// then clicks it, as a reader's pointer arrives before it clicks. A row's hover state
    /// changes when the pointer enters it, and GTK drops a click whose press and release
    /// xdotool sends in the same instant as that entry.
    func pointAndClick(_ id: String, timeout: Duration = .seconds(10)) throws {
        try hover(waitFor(id, timeout: timeout))
        Thread.sleep(forTimeInterval: 0.3)
        try click(waitFor(id))
    }

    /// The item titled `title` of the pull-down menu that just opened, as the macOS
    /// `app.menuItems[title]`. A menu option has no identifier, and other elements share its
    /// name (the repository badge in the task header is named after its repository), so this
    /// takes the last unidentified match: the open menu's popover comes last in the tree.
    func openMenuItem(_ title: String, timeout: Duration = .seconds(5)) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "The open menu should offer \(title).") {
            found = try queryAll("name:\(title)").last { ($0.id ?? "").isEmpty && $0.width > 0 }
            return found != nil
        }
        return try unwrap(found, title)
    }

    /// Whether any showing element of the app, its popovers included, shows text or a name
    /// containing `needle`, as the macOS `app.staticTexts.matching(label CONTAINS …).exists`.
    /// It reads each node's own text once: `query("*", containing:)` reads every container's
    /// whole subtree for each node, which takes many minutes on the MCP page.
    func showsText(containing needle: String) throws -> Bool {
        let script = """
        import importlib.util, sys
        spec = importlib.util.spec_from_file_location("aw", sys.argv[1]); aw = importlib.util.module_from_spec(spec); spec.loader.exec_module(aw)
        aw.Atspi.init()
        app = aw.application(int(sys.argv[2]))
        found = False
        for node in aw.descendants(app, showing_only=True):
            try:
                text = node.get_text_iface()
                value = aw.Atspi.Text.get_text(text, 0, -1) if text else None
                if sys.argv[3] in (value or "") or sys.argv[3] in (node.get_name() or "") or sys.argv[3] in (node.get_description() or ""):
                    found = True
                    break
            except aw.GLib.Error:
                continue
        print("yes" if found else "no")
        """
        let output = try command("/usr/bin/python3", ["-c", script, "\(scripts)/accessible-window.py", String(app.processIdentifier), needle])
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "yes"
    }
}
