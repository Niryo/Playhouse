import Foundation

/// Helpers the Cases31/32 ports share: the Plugin Catalog's composite pages, which show a
/// JavaScript composite above or beside its native twin.
extension LinuxUIFixture {
    /// Opens Plugins ▸ Plugin Catalog and the sidebar row `rowID`, scrolling the catalog's sidebar
    /// to it, as the macOS `clickPluginsMenuItem("Plugin Catalog")` and `catalogSidebarRow`.
    func openCatalogComposite(_ rowID: String) throws {
        if try query("plugin-catalog-atom-*") == nil {
            try click(waitFor("plugins-menu"))
            try click(waitFor("open-plugin-catalog"))
        }
        let window = try windowBounds()
        // The sidebar's rows on screen: a row scrolled past the sidebar's top has no bounds.
        func visibleRow() throws -> AccessibleElement? {
            try queryAll("plugin-catalog-atom-*").first { $0.width > 0 && $0.top >= window[1] + 60 }
        }
        try waitUntil(timeout: .seconds(15), "The Plugin Catalog's sidebar shows.") { try visibleRow() != nil }
        // A row past either end of the sidebar is in the tree but off screen: scroll until it is inside the window.
        for _ in 0..<20 {
            let row = try query(rowID)
            if let row, row.width > 0, row.top >= window[1] + 60, row.bottom <= window[1] + window[3] - 4 { break }
            let up = row.map { $0.width == 0 || $0.top < window[1] + 60 } ?? false
            try scroll(over: unwrap(try visibleRow(), "a catalog sidebar row on screen"), clicks: up ? -5 : 5)
            Thread.sleep(forTimeInterval: 0.2)
        }
        try click(waitFor(rowID))
    }

    /// The first visible element `id` inside the comparison column `side`, as macOS
    /// `side.descendants(matching: .any).matching(identifier:).firstMatch`.
    func inside(_ side: String, _ id: String) -> AccessibleElement? {
        ((try? queryInside(side, id: id)) ?? []).first { $0.width > 0 && $0.height > 0 }
    }

    /// Waits for `id` inside `side`.
    @discardableResult
    func waitInside(_ side: String, _ id: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "\(side) should show \(id).") {
            found = inside(side, id)
            return found != nil
        }
        return try unwrap(found, id)
    }

    /// Both sides show `jsID` and `nativeID` at the same size, as the macOS `assertSameSize`.
    func assertSameSize(_ js: String, _ jsID: String, _ native: String, _ nativeID: String, accuracy: Int = 1) throws {
        let a = try waitInside(js, jsID), b = try waitInside(native, nativeID)
        try assert(abs(a.width - b.width) <= accuracy, "\(jsID) has the same width in both: \(a.width) vs \(b.width)")
        try assert(abs(a.height - b.height) <= accuracy, "\(jsID) has the same height in both: \(a.height) vs \(b.height)")
    }

    /// Whether the row shows `text` as a child or in its own label, as the macOS `shows`.
    func shows(_ side: String, _ id: String, _ text: String) -> Bool {
        guard let row = inside(side, id) else { return false }
        if row.label.contains(text) || (row.text ?? "").contains(text) { return true }
        return ((try? queryInside(side, id: "name:\(text)")) ?? []).contains {
            $0.left >= row.left && $0.right <= row.right && $0.top >= row.top && $0.bottom <= row.bottom
        }
    }

    /// Opens the Plugin Catalog's page for `atom` and waits for it to render, scrolling the
    /// sidebar to its row as the macOS `catalogSidebarRow(…).click()`.
    func openCatalogAtomPage(_ atom: String) throws {
        try openCatalogComposite("plugin-catalog-atom-\(atom)")
        _ = try waitFor("plugin-catalog-title") { $0.text == atom }
        _ = try waitFor("plugin-last-commit")
    }

    /// Debug ▸ Highlight Native Atoms, from the GTK window's Debug menu (macOS's menu bar).
    func clickDebugHighlightNativeAtoms() throws {
        try click(waitFor("debug-menu"))
        try click(waitFor("debug-highlight-native-atoms", timeout: .seconds(5)))
        try waitForAbsence("debug-highlight-native-atoms", timeout: .seconds(5))
    }

    /// Moves the pointer to the screen beside the window, where it rests on no view of the app.
    func movePointerOutsideWindow() throws {
        let window = try windowBounds()
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(window[0] + window[2] + 20), String(window[1] + window[3] / 2)])
    }

    /// Counts the pixels of `element`'s area on screen that `predicate` (in Python, over `r, g, b`
    /// from 0 to 1) matches, as the macOS `pixelCount(in: element.screenshot().image, …)`. The area
    /// is captured by its bounds, since the board behind a catalog page holds the same identifiers.
    func pixelCount(of element: AccessibleElement, where predicate: String) throws -> (matched: Int, total: Int) {
        let script = """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            matched = 0
            for (r, g, b) in image.getdata():
                r, g, b = r / 255, g / 255, b / 255
                if \(predicate): matched += 1
            print(matched, w * h)
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script] + element.bounds.map(String.init)), as: UTF8.self)
        let values = output.split(separator: " ").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return (values.first ?? 0, values.last ?? 1)
    }

    /// The macOS `orangePixelCount`: pixels that are clearly orange.
    func orangePixelCount(_ element: AccessibleElement) throws -> Int {
        try pixelCount(of: element, where: "r > 0.45 and r > g + 0.08 and g > b + 0.08").matched
    }

    /// The macOS `modeBackgroundTintFraction`: the share of the button tinted warm.
    func modeBackgroundTintFraction(_ element: AccessibleElement) throws -> Double {
        let counts = try pixelCount(of: element, where: "0.06 < r - b < 0.35")
        return Double(counts.matched) / Double(max(1, counts.total))
    }

    /// Whether `side` shows a text reading exactly `text`, as macOS `side.staticTexts[text].exists`.
    func showsText(_ side: String, _ text: String) -> Bool {
        ((try? queryInside(side, id: "*")) ?? []).contains { $0.width > 0 && ($0.text == text || $0.placeholder == text || $0.name == text) }
    }

    /// Whether Add Plugin mode is on, as the CLI reports it (the macOS `pluginMode`).
    func pluginMode() throws -> Bool {
        try unwrap((try runCLI(["plugin", "mode"])["result"] as? [String: Any])?["enabled"] as? Bool)
    }

    /// The installed (not built-in) plugins' ids, as the macOS `installedPluginIDs`.
    func installedPluginIDs() throws -> [String] {
        let plugins = try unwrap((try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]])
        return plugins.filter { $0["builtIn"] as? Bool != true }.compactMap { $0["id"] as? String }
    }

    /// Opens the app bar's Plugins menu (macOS's menu bar Plugins menu), closing an open one first.
    func openPluginsMenu() throws {
        if try query("open-plugin-catalog") != nil { try keys("Escape"); try waitForAbsence("open-plugin-catalog", timeout: .seconds(3)) }
        // The pointer arrives at the button fresh, as a person's does: with it still on the button
        // after Escape closed the menu, GTK under load took the next press for the closed menu.
        try movePointerOutsideWindow()
        try click(waitFor("plugins-menu"))
        _ = try waitFor("open-plugin-catalog", timeout: .seconds(5))
    }

    /// A row of the open Plugins menu, by its title: GTK names a submenu's row after its title.
    func pluginsMenuRow(_ title: String, timeout: Duration = .seconds(5)) throws -> AccessibleElement {
        var found: AccessibleElement?
        try waitUntil(timeout: timeout, "The open Plugins menu should offer \(title).") {
            // The row itself, not the label inside it, which GTK keeps sensitive in a disabled row.
            found = try queryAll("name:\(title)").filter { $0.width > 0 }.max { $0.width * $0.height < $1.width * $1.height }
            return found != nil
        }
        return try unwrap(found, title)
    }

    func pluginsMenuOffers(_ title: String) -> Bool {
        (((try? queryAll("name:\(title)")) ?? []).contains { $0.width > 0 })
    }

    func pluginsMenuOffersContaining(_ text: String) -> Bool {
        (((try? queryAll("*", containing: text)) ?? []).contains { $0.width > 0 && ($0.name.contains(text) || $0.label.contains(text)) })
    }

    /// Whether a visible text reads exactly `text`, as macOS `app.staticTexts[text].exists`.
    func textShown(_ text: String) -> Bool {
        (((try? queryAll("*", containing: text)) ?? []).contains { $0.width > 0 && ($0.label == text || $0.name == text) })
    }

    /// Waits for an alert and returns its message (macOS `app.sheets.staticTexts[...]`).
    @discardableResult
    func waitForAlertMessage(timeout: Duration = .seconds(10)) throws -> String {
        _ = try waitFor("alert", timeout: timeout)
        return try waitFor("alert-message").label
    }

    /// Waits for an alert and presses its `button`, as macOS `app.sheets.buttons[button].click()`.
    func dismissAlertButton(_ button: String, timeout: Duration = .seconds(5)) throws {
        _ = try waitFor("alert", timeout: timeout)
        try dismissAlert(button)
    }

    /// Plugins ▸ `title`, as the macOS `clickPluginsMenuItem`. The pointer then leaves the
    /// closed menu's place, as a person's does: until it moves, GTK keeps the closed menu's row
    /// under it, which takes the next click there and reads at the place of what was clicked.
    func clickPluginsMenuItem(_ title: String) throws {
        try openPluginsMenu()
        try click(pluginsMenuRow(title))
        try movePointerOutsideWindow()
    }

    /// Opens the plugin submenu titled `title` in the Plugins menu and waits for its `item` row.
    @discardableResult
    func openPluginSubmenu(_ title: String, showing item: String) throws -> AccessibleElement {
        try openPluginsMenu()
        try click(pluginsMenuRow(title))
        return try pluginsMenuRow(item)
    }

    /// Lets GTK process the pointer entering a newly opened submenu before pressing its action.
    func clickInstalledPluginAction(_ action: String, pluginRow: String) throws {
        try hover(openPluginSubmenu(pluginRow, showing: action))
        Thread.sleep(forTimeInterval: 0.2)
        try click(pluginsMenuRow(action))
    }

    /// Clicks `id` inside `side` once it is on screen.
    func press(_ side: String, _ id: String) throws {
        try click(waitInside(side, id, timeout: .seconds(5)))
    }

    /// Scrolls the catalog page until `id` inside `side` is fully in view and returns it, as the
    /// macOS `reveal` scrolling the page until the element is hittable.
    @discardableResult
    func revealInCatalog(_ side: String, _ id: String, scrollID: String = "plugin-catalog-scroll") throws -> AccessibleElement {
        _ = try waitInside(side, id)
        let page = try waitFor(scrollID)
        for _ in 0..<30 {
            let element = try waitInside(side, id)
            if element.top >= page.top && element.bottom <= page.bottom { return element }
            // The wheel over the page's leading margin scrolls the page, not a scroll view inside it.
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(page.left + 6), String(page.midY),
                                                 "click", "--repeat", "2", "--delay", "30", element.midY > page.midY ? "5" : "4"])
            Thread.sleep(forTimeInterval: 0.15)
        }
        let element = try waitInside(side, id)
        try assert(element.top >= page.top && element.bottom <= page.bottom, "\(id) should be on screen after scrolling the catalog page: \(element.bounds) in \(page.bounds)")
        return element
    }
}

extension LinuxUIFixture {
    /// Replaces a conversation's stored turns with sixty settled question-and-answer turns in its
    /// newest segment, as the macOS `seedLongHistory` (the plain form the plugin editor case uses).
    func seedLongHistory(_ taskID: String) throws {
        let script = """
            import json, sqlite3, sys
            db = sqlite3.connect(sys.argv[1], timeout=30)
            key = sys.argv[2]
            state = json.loads(db.execute("SELECT payload FROM conversation_state WHERE task_id = ?", (key,)).fetchone()[0])
            segment = state["segments"][-1]
            for table in ("conversation_turns", "conversation_messages", "conversation_activities"):
                db.execute(f"DELETE FROM {table} WHERE task_id = ?", (key,))
            for index in range(1, 61):
                number = f"{index:02d}"
                turn = f"turn_long_history_{index}"
                db.execute("INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES (?, ?, ?, ?)", (key, turn, segment["id"], index))
                for position, (mid, role, text) in enumerate([(f"item_long_history_user_{index}", "user", f"Long history user {number}."),
                                                              (f"item_long_history_assistant_{index}", "assistant", f"Long history assistant {number}.")]):
                    payload = {"id": mid, "role": role, "text": text, "turnID": turn, "imageDataURLs": [], "provider": segment["provider"]}
                    if role != "user": payload["phase"] = "final_answer"
                    db.execute("INSERT INTO conversation_messages (task_id, turn_id, id, position, payload) VALUES (?, ?, ?, ?, ?)",
                               (key, turn, mid, position, json.dumps(payload)))
            db.commit()
            """
        try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, taskID.uppercased()])
    }

    /// Sends `text` and waits for the reattach fixture's turn to start, as the macOS `startRestartChatTurn`.
    func startRestartChatTurn(_ executable: String, _ text: String) throws {
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        try sendFromComposer(text)
        try waitUntil(timeout: .seconds(20), "The chat turn \(text) runs.") { fileExists(executable + ".reattach-ready") }
    }

    /// The plugin edit requests the window sent, so a menu click that never reached it can be retried.
    func pluginEditRequests() -> Int {
        ((try? diagnosticEvents()) ?? []).filter {
            $0["event"] as? String == "bridge.request.started" && $0["command"] as? String == "plugin.edit"
                && $0["argument.__guiRuntime"] as? String == "true"
        }.count
    }

    /// Plugins ▸ `row` ▸ Edit…, retried only when the click never reached the app.
    func clickPluginEdit(_ row: String) throws {
        for _ in 0..<3 {
            let before = pluginEditRequests()
            try click(openPluginSubmenu(row, showing: "Edit…"))
            if (try? waitUntil(timeout: .seconds(3)) { pluginEditRequests() > before }) != nil { return }
        }
        throw LinuxUITestFailure(message: "Edit… never reached the app.")
    }
}

extension LinuxUIFixture {
    /// Whether `condition` holds on every check for `seconds`, as the macOS `XCTAssertFalse(waitUntil({ !condition }))`.
    func staysTrue(for seconds: TimeInterval, _ condition: () throws -> Bool) rethrows -> Bool {
        try staysFalse(for: seconds) { try !condition() }
    }

    /// Whether a visible element `id` sits at exactly `bounds`: an open menu row still shown in place.
    func queryAllContains(_ id: String, bounds: [Int]) -> Bool {
        ((try? queryAll(id)) ?? []).contains { $0.bounds == bounds }
    }
}

/// The local HTTP server the plugin fetch and Image cases reach instead of the internet
/// (`scripts/fixtures/plugin-fetch-server.py`, which the CLI case uses too). It stops when released.
final class LinuxPluginFetchServer {
    private let process = Process()
    private let input = Pipe()
    let base: String
    let closed: String

    init(scripts: String) throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [URL(fileURLWithPath: scripts).deletingLastPathComponent().appendingPathComponent("fixtures/plugin-fetch-server.py").path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte != Data("\n".utf8) { line += byte }
        guard let ports = try JSONSerialization.jsonObject(with: line) as? [String: Int], let port = ports["port"], let closedPort = ports["closedPort"] else {
            throw LinuxUITestFailure(message: "The plugin fetch server did not report its ports")
        }
        base = "http://127.0.0.1:\(port)"
        closed = "http://127.0.0.1:\(closedPort)"
    }

    /// How many requests reached `path`.
    func requests(to path: String) -> Int {
        // Foundation on Linux reads no http URL without FoundationNetworking, so Python fetches it.
        let reader = Process(), output = Pipe()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        reader.arguments = ["-c", "import sys, urllib.request; sys.stdout.write(urllib.request.urlopen(sys.argv[1], timeout=5).read().decode())", base + "/requests"]
        reader.standardOutput = output
        guard (try? reader.run()) != nil else { return -1 }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        reader.waitUntilExit()
        guard reader.terminationStatus == 0, let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return -1 }
        return entries.filter { $0["path"] as? String == path }.count
    }

    /// The picture the server sends for /avatar.png: red on the left, blue on the right.
    static let avatarPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAIAAAB/FOjAAAAAGElEQVR42mN46uGLFdkl38WKGEY10EIDAHRHvgHbOOZdAAAAAElFTkSuQmCC")!

    deinit {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

extension LinuxUIFixture {
    /// The screen's colors at fractions of `element`'s bounds, each as [r, g, b] from 0 to 255.
    func screenPixels(_ element: AccessibleElement, _ fractions: [[Double]]) throws -> [[Int]] {
        let script = """
            import json, sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            points = json.loads(sys.argv[5])
            print(json.dumps([list(image.getpixel((min(w - 1, int(w * fx)), min(h - 1, int(h * fy))))) for fx, fy in points]))
            """
        let points = String(decoding: try JSONEncoder().encode(fractions), as: UTF8.self)
        let output = try command("/usr/bin/python3", ["-c", script] + element.bounds.map(String.init) + [points])
        return try unwrap(try JSONSerialization.jsonObject(with: output) as? [[Int]], "pixels")
    }
}

extension LinuxUIFixture {
    /// Waits for the native confirmation dialog (`Platform.services.confirmAlert`, GTK's alert
    /// dialog, as macOS's NSAlert) showing `title`, and returns whether it also shows `message`.
    @discardableResult
    func waitForNativeDialog(_ title: String, message: String? = nil, timeout: Duration = .seconds(10)) throws -> Bool {
        try waitUntil(timeout: timeout, "The dialog \(title.debugDescription) shows.") { self.textShown(title) }
        return message.map(textShown) ?? true
    }

    /// Presses the open native dialog's button `title` and waits for the dialog to close.
    func pressNativeDialogButton(_ title: String, closing dialogTitle: String) throws {
        try click(pluginsMenuRow(title))
        try waitUntil(timeout: .seconds(10), "The dialog \(dialogTitle.debugDescription) closes.") { !self.textShown(dialogTitle) }
    }

    /// Clicks the plugin setup's Continue once the typed name has enabled it and the setup has
    /// settled: leaving Add Plugin mode takes its bar away a moment later, which moves the setup up
    /// under the pointer. The pointer rests on the button first, as a person's does.
    func clickPluginCreationContinue() throws {
        try waitUntil(timeout: .seconds(2), "Add here leaves Add Plugin mode in the window at once.") { try self.query("plugin-mode-banner") == nil }
        _ = try waitFor("plugin-creation-continue", matching: { $0.enabled })
        try hover(waitForStableFrame("plugin-creation-continue"))
        Thread.sleep(forTimeInterval: 0.3)
        try click(waitForStableFrame("plugin-creation-continue"))
    }
}
