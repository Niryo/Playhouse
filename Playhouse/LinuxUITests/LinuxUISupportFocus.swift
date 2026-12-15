import Foundation

// App focus, the PR-check cooldown and the case's scratch directory (macOS PlayhouseUITests.swift
// and PlayhouseUITestSupport02).
extension LinuxUIFixture {
    /// The board's PR-check cooldown for cases that wait it out (the app defaults to 20 s), with
    /// the daemon's shared probe answer kept shorter than it, as in the macOS suite. macOS uses
    /// 3 s; reading GTK's accessibility tree is slower than XCUITest's queries, so the steps a
    /// case runs between a probe and the focus events meant to land inside its cooldown can
    /// take longer than that here. What the cases check doesn't depend on its length.
    static let prCheckCooldown: TimeInterval = 8
    static var prCheckCooldownEnvironment: [String: String] {
        ["PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS": String(Int(prCheckCooldown)), "PLAYHOUSE_E2E_PR_STATUS_CACHE_SECONDS": "1"]
    }

    /// What a case writes into a provider fixture's hold file (`.hold-release`): how many seconds
    /// the fixture waits for the release. The steps a case takes while a turn is held read GTK's
    /// accessibility tree, slower than the fixture's 30-second default allows.
    static let linuxFixtureHoldSeconds = "180"

    /// How long the daemon waits for a turn to honor its interrupt before force-stopping it when
    /// its task is deleted: `ConversationTurnControl.deleteInterruptTimeout`, which the runner,
    /// built without PlayhouseCore, can't read.
    static let deleteInterruptTimeoutSeconds: TimeInterval = 3

    /// A fresh directory the case owns for its own scratch repositories, as the macOS `runDirectory`.
    var runDirectory: URL { dataDirectory.deletingLastPathComponent() }

    /// The X window id of the app's largest visible window.
    func mainWindowID() throws -> String {
        let ids = String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)]), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        var best: (id: String, area: Int)?
        for id in ids {
            let shape = String(decoding: try command("/usr/bin/xdotool", ["getwindowgeometry", "--shell", id]), as: UTF8.self)
            var values: [String: Int] = [:]
            for line in shape.split(separator: "\n") {
                let parts = line.split(separator: "=")
                if parts.count == 2 { values[String(parts[0])] = Int(parts[1]) }
            }
            let area = (values["WIDTH"] ?? 0) * (values["HEIGHT"] ?? 0)
            if area > (best?.area ?? 0) { best = (id, area) }
        }
        guard let best else { throw LinuxUITestFailure(message: "Playhouse has no visible window") }
        return best.id
    }

    /// Activates another application's window, then Playhouse's again, as the macOS helper does
    /// with Finder: the app loses and regains activation, which is what its focus checks follow.
    func activateOtherAppThenReturn() throws {
        let other = try otherApplicationWindowID()
        try command("/usr/bin/xdotool", ["windowactivate", "--sync", other])
        // A person switching apps stays in the other one for a moment; the app reads a focus
        // gap shorter than that as moving between its own windows.
        Thread.sleep(forTimeInterval: 0.2)
        try command("/usr/bin/xdotool", ["windowactivate", "--sync", try mainWindowID()])
    }

    /// A small window of another X client (xmessage), started once per X session.
    private func otherApplicationWindowID() throws -> String {
        let search = ["search", "--onlyvisible", "--classname", "playhouse-other-app"]
        if let id = String(decoding: try command("/usr/bin/xdotool", search, status: nil), as: UTF8.self)
            .split(separator: "\n").first {
            return String(id)
        }
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/xmessage")
        other.arguments = ["-name", "playhouse-other-app", "-geometry", "+0+0", "Another application"]
        other.standardOutput = FileHandle.nullDevice
        other.standardError = FileHandle.nullDevice
        try other.run()
        var found: String?
        try waitUntil(timeout: .seconds(10), "The other application's window should appear") {
            found = String(decoding: try command("/usr/bin/xdotool", search, status: nil), as: UTF8.self)
                .split(separator: "\n").first.map(String.init)
            return found != nil
        }
        return try unwrap(found, "the other application's window")
    }

    /// The GitHub CLI fixture's logged probe numbers.
    func ghCallLines(_ environment: [String: String]) -> [String] {
        guard let path = environment["PLAYHOUSE_E2E_GH_CALL_LOG"],
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    // MARK: - Pull request modes (macOS PlayhouseUITestSupport03)

    /// The task's saved mode in the pull-request-mode plugin's state, nil for none.
    func pullRequestMode(taskID: String) throws -> String? {
        let result = try runCLI(["plugin", "state", "--id", "pull-request-mode"])["result"] as? [String: Any]
        return (result?["state"] as? [String: Any])?[taskID] as? String
    }

    /// Waits for the pill's save to reach the plugin's state. The pill folds onto a choice at
    /// once, before its save reaches the daemon, so on a loaded runner the save and the CLI read
    /// that checks it can take seconds. A timeout reports the last value or error read, and the
    /// time each save took is logged.
    func waitForSavedPullRequestMode(_ expected: String?, taskID: String, _ message: String) throws {
        let started = ContinuousClock.now
        var lastRead = "nothing read"
        do {
            try waitUntil(timeout: .seconds(15), message) {
                do {
                    let mode = try pullRequestMode(taskID: taskID)
                    lastRead = mode.map { "\"\($0)\"" } ?? "no saved mode"
                    return mode == expected
                } catch {
                    lastRead = "error \(error)"
                    return false
                }
            }
        } catch {
            throw LinuxUITestFailure(message: "\(message) Last read: \(lastRead).")
        }
        print("Pull request mode \(expected ?? "manual") saved after \(ContinuousClock.now - started)")
    }

    /// Opens the card's mode pill and chooses `mode`, which folds the pill back onto it.
    func selectPullRequestMode(_ mode: String, taskID: String) throws {
        let pill = try waitFor("task-pr-mode-\(taskID)", timeout: .seconds(5))
        try click(pill)
        try click(settledPillOption(mode, taskID: taskID))
        // The pill folds back onto the choice. A choice the plugin acts on at once (Merge on a
        // green pull request) can replace the pill with the completion button before a slow
        // accessibility read sees it, so the saved choice with the pill gone counts too.
        try waitUntil(timeout: .seconds(5), "The pill should fold back onto \(mode).") {
            if let pill = try query("task-pr-mode-\(taskID)") { return pill.value == mode }
            return try pullRequestMode(taskID: taskID) == (mode == "manual" ? nil : mode)
        }
    }

    /// The open pill's option for `mode` once it has finished sliding in.
    func settledPillOption(_ mode: String, taskID: String) throws -> AccessibleElement {
        // waitFor returns an element only once two reads in a row agree on its frame.
        try waitFor("task-pr-mode-\(mode)-\(taskID)", timeout: .seconds(5)) { $0.enabled }
    }

    /// A plugin text's value, else its label, as the macOS `pluginText`.
    func pluginText(_ element: AccessibleElement?) -> String {
        guard let element else { return "" }
        let value = element.value ?? ""
        return value.isEmpty ? element.label : value
    }

    /// Removes a key from the case's preferences suite, as `defaults delete` does on macOS: on
    /// Linux the suite is the plist file named after it, which the daemon reads at its next request.
    func deletePreference(_ key: String) throws {
        let script = """
            import os, plistlib, sys, tempfile
            path = sys.argv[1] + '.plist'
            try:
                with open(path, 'rb') as file: preferences = plistlib.load(file)
            except FileNotFoundError:
                preferences = {}
            preferences.pop(sys.argv[2], None)
            with tempfile.NamedTemporaryFile(dir=os.path.dirname(path), delete=False) as staging:
                plistlib.dump(preferences, staging)
            os.replace(staging.name, path)
            """
        try command("/usr/bin/python3", ["-c", script, preferencesSuiteName, key])
    }

    /// The width the app's text in its system font takes for `text` at `size` pixels, as the
    /// macOS cases measure a string with `NSString.size(withAttributes:)` at the system font.
    func renderedTextWidth(_ text: String, size: Double, weight: String = "normal") throws -> Double {
        try appTextLayout(text, size: size, weight: weight).width
    }

    /// How Pango lays `text` out in the app's system font as GTK draws it: the bundled family at
    /// `size` pixels and `weight` (a Pango weight name such as "Semi-Bold"), with the system
    /// font's tracking from `metrics.json` plus `tracking`, wrapped at `width` pixels when given.
    /// The tracking is `PHBundledFonts.Metrics.tracking`'s; change both together. GTK4 lays text
    /// out with unrounded glyph positions; rounded ones would wrap a line that fits the app's width.
    func appTextLayout(_ text: String, size: Double, weight: String = "normal", tracking: Double = 0,
                       width: Int? = nil) throws -> (width: Double, height: Double, lines: Int) {
        let script = """
            import ctypes, json, os, sys, gi
            gi.require_version('Pango', '1.0')
            gi.require_version('PangoCairo', '1.0')
            from gi.repository import Pango, PangoCairo
            text, size, weight, tracking, width, fonts = sys.argv[1], float(sys.argv[2]), sys.argv[3], float(sys.argv[4]), int(sys.argv[5]), sys.argv[6]
            metrics = json.load(open(os.path.join(fonts, 'metrics.json')))
            ctypes.CDLL('libfontconfig.so.1').FcConfigAppFontAddDir(None, fonts.encode())
            context = PangoCairo.FontMap.new().create_context()
            context.set_round_glyph_positions(False)
            layout = Pango.Layout.new(context)
            font = Pango.FontDescription.from_string(metrics['systemFamily'] + ' ' + weight)
            font.set_absolute_size(size * Pango.SCALE)
            layout.set_font_description(font)
            numeric = int(font.get_weight())
            key = 'bold' if numeric >= 700 else 'semibold' if numeric >= 600 else 'medium' if numeric >= 500 else 'regular'
            table = metrics['regularTracking']
            ems = table[0][1] if size <= table[0][0] else table[-1][1]
            for (s0, e0), (s1, e1) in zip(table, table[1:]):
                if s0 < size <= s1:
                    ems = e0 + (e1 - e0) * (size - s0) / (s1 - s0)
            spacing = (ems + metrics['weightTracking'].get(key, 0)) * size + tracking
            attributes = Pango.AttrList()
            attributes.insert(Pango.attr_letter_spacing_new(int(round(spacing * Pango.SCALE))))
            layout.set_attributes(attributes)
            if width > 0:
                layout.set_wrap(Pango.WrapMode.WORD_CHAR)
                layout.set_width(width * Pango.SCALE)
            layout.set_text(text, -1)
            extents = layout.get_pixel_extents()[1]
            print(extents.width, extents.height, layout.get_line_count())
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, text, String(size), weight, String(tracking),
                                                                    String(width ?? 0), bundledFontsDirectory]), as: UTF8.self)
        let parts = output.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        guard parts.count == 3 else { throw LinuxUITestFailure(message: "Pango gave no layout: \(output)") }
        return (parts[0], parts[1], Int(parts[2]))
    }

    /// Whether `condition` stays false for the whole of `seconds`, as the macOS cases'
    /// `XCTAssertFalse(waitUntil(condition, timeout:))`.
    func staysFalse(for seconds: TimeInterval, _ condition: () throws -> Bool) rethrows -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try condition() { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return try !condition()
    }

    // MARK: - Tooltips and the pointer (macOS PlayhouseUITestSupport03/04)

    /// The X cursor currently shown, by its theme name ("pointer" for the pointing hand,
    /// "left_ptr" for the arrow), read through XFixes as macOS reads `NSCursor.currentSystem`.
    func systemCursorName() throws -> String {
        let script = """
            import ctypes, ctypes.util
            x11 = ctypes.cdll.LoadLibrary(ctypes.util.find_library('X11'))
            xfixes = ctypes.cdll.LoadLibrary(ctypes.util.find_library('Xfixes'))
            class Image(ctypes.Structure):
                _fields_ = [('x', ctypes.c_short), ('y', ctypes.c_short), ('width', ctypes.c_ushort), ('height', ctypes.c_ushort),
                            ('xhot', ctypes.c_ushort), ('yhot', ctypes.c_ushort), ('serial', ctypes.c_ulong),
                            ('pixels', ctypes.c_void_p), ('atom', ctypes.c_ulong), ('name', ctypes.c_char_p)]
            x11.XOpenDisplay.restype = ctypes.c_void_p
            xfixes.XFixesGetCursorImage.restype = ctypes.POINTER(Image)
            xfixes.XFixesGetCursorImage.argtypes = [ctypes.c_void_p]
            image = xfixes.XFixesGetCursorImage(x11.XOpenDisplay(None))
            print((image.contents.name or b'').decode() if image else '')
            """
        return String(decoding: try command("/usr/bin/python3", ["-c", script]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The app's visible tooltip popup window, if one shows within `distance` pixels of `element`:
    /// GTK presents a widget's help as its own small X window beside it.
    func visibleTooltipWindow(near element: AccessibleElement, distance: Int = 80) throws -> [Int]? {
        let main = try mainWindowID()
        let ids = String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)], status: nil), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { $0 != main }
        for id in ids {
            let shape = String(decoding: try command("/usr/bin/xdotool", ["getwindowgeometry", "--shell", id], status: nil), as: UTF8.self)
            var values: [String: Int] = [:]
            for line in shape.split(separator: "\n") {
                let parts = line.split(separator: "=")
                if parts.count == 2 { values[String(parts[0])] = Int(parts[1]) }
            }
            guard let x = values["X"], let y = values["Y"], let width = values["WIDTH"], let height = values["HEIGHT"],
                  width > 1, height > 1 else { continue }
            let horizontalGap = max(0, max(element.left - (x + width), x - element.right))
            let verticalGap = max(0, max(element.top - (y + height), y - element.bottom))
            if horizontalGap <= distance && verticalGap <= distance { return [x, y, width, height] }
        }
        return nil
    }

    /// Hovers `id` until GTK presents its help as a tooltip, which must say `expected`, as the
    /// macOS `assertNativeHelpText`. GTK shows the accessible help text as the tooltip.
    func assertNativeHelpText(for id: String, equals expected: String) throws {
        for attempt in 0..<3 {
            let element = try waitFor(id)
            try moveMouseAway()
            Thread.sleep(forTimeInterval: 1)
            try hover(element)
            for dx in [0.35, 0.65, 0.45, 0.55] {
                Thread.sleep(forTimeInterval: 0.15)
                _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.left + Int(Double(element.width) * dx)),
                                                     String(element.top + Int(Double(element.height) * (0.5 + Double(attempt) * 0.05)))])
            }
            if (try? waitUntil(timeout: .seconds(6), "") { try visibleTooltipWindow(near: element) != nil }) == true {
                try assert(try waitFor(id).help == expected, "The tooltip shows the control's help ‘\(expected)’: \(String(describing: try query(id)?.help))")
                return
            }
        }
        throw LinuxUITestFailure(message: "Hovering should present the native help text ‘\(expected)’ beside \(id).")
    }

    /// While the tooltip is up the pointer stays the pointing hand, and the window's top edge
    /// shows the arrow, as the macOS `assertPointingHandCursor`.
    func assertPointingHandCursor(whileShowingHelpOf id: String, _ name: String) throws {
        let element = try waitFor(id)
        try assert(try visibleTooltipWindow(near: element) != nil, "\(name)'s tooltip should still be up while its cursor is read.")
        try waitUntil(timeout: .seconds(3), "\(name) should show the pointing hand while its tooltip is up: \((try? systemCursorName()) ?? "")") {
            try systemCursorName() == "pointer"
        }
        Thread.sleep(forTimeInterval: 1.5)
        try assert(try systemCursorName() == "pointer", "\(name) should keep the pointing hand while the pointer stays on it: \(try systemCursorName())")
        let window = try windowBounds()
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(window[0] + window[2] / 2), String(window[1] + max(2, window[3] * 2 / 100))])
        try waitUntil(timeout: .seconds(3), "The window's top edge should show the arrow, not the pointing hand: \((try? systemCursorName()) ?? "")") {
            let cursor = try systemCursorName()
            return !cursor.isEmpty && cursor != "pointer" && !cursor.contains("resize")
        }
    }

    /// Moving away dismisses the tooltip of `id`, as the macOS `dismissNativeHelpText`.
    func dismissNativeHelpText(of id: String) throws {
        let element = try waitFor(id)
        let window = try windowBounds()
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(window[0] + window[2] * 35 / 100), String(window[1] + window[3] * 85 / 100)])
        try waitUntil(timeout: .seconds(8), "Moving away should dismiss the native help text beside \(id).") {
            try visibleTooltipWindow(near: element) == nil
        }
    }

    /// Hovering `id` (wiggling as a person would) presents no tooltip, as the macOS `assertNoNativeHelpText`.
    func assertNoNativeHelpText(whileHovering id: String) throws {
        let element = try waitFor(id)
        try moveMouseAway()
        Thread.sleep(forTimeInterval: 1.5)
        try hover(element)
        for dx in [0.45, 0.55, 0.5, 0.52] {
            Thread.sleep(forTimeInterval: 0.15)
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.left + Int(Double(element.width) * dx)), String(element.midY)])
        }
        Thread.sleep(forTimeInterval: 2.5)
        try assert(try visibleTooltipWindow(near: element) == nil, "Hovering \(id) should not present a tooltip.")
    }

    /// Hovering inside the control's padded edge visibly changes it, as the macOS `assertHoverEmphasis`.
    func assertHoverEmphasis(for id: String) throws {
        let window = try windowBounds()
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(window[0] + window[2] / 2), String(window[1] + window[3] * 97 / 100)])
        Thread.sleep(forTimeInterval: 0.3)
        let element = try waitFor(id)
        try attach("hover-before-\(id)", elementID: id)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.left + max(1, element.width * 5 / 100)), String(element.midY)])
        let script = """
            import sys
            from PIL import Image, ImageChops
            with Image.open(sys.argv[1]) as before, Image.open(sys.argv[2]) as after:
                before = before.convert('RGB'); after = after.convert('RGB').resize(before.size)
                print(sum(1 for pixel in ImageChops.difference(before, after).getdata() if max(pixel) > 0.08 * 255))
            """
        // Under load the hover's repaint can land well after the pointer moves (two batch runs
        // captured the unchanged control 0.3 s after it), so the capture is retried until it differs.
        var changed = 0
        let deadline = Date().addingTimeInterval(4)
        repeat {
            Thread.sleep(forTimeInterval: 0.3)
            try attach("hover-after-\(id)", elementID: id)
            let output = String(decoding: try command("/usr/bin/python3", ["-c", script,
                artifacts.appendingPathComponent("hover-before-\(id).png").path, artifacts.appendingPathComponent("hover-after-\(id).png").path]), as: UTF8.self)
            changed = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        } while changed <= 5 && Date() < deadline
        try assert(changed > 5, "Hovering \(id) should visibly change its appearance: \(changed) pixels changed.")
    }

    /// The width of the ink in an element capture, as the macOS `inkWidth`: the span of columns
    /// holding a pixel that differs from the top-left background by more than `threshold`.
    func inkWidth(ofCapture name: String, threshold: Double = 0.25) throws -> Int {
        let script = """
            import sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB'); background = image.getpixel((0, 0)); limit = float(sys.argv[2]) * 255
                columns = [x for x in range(image.width) if any(sum(abs(a - b) for a, b in zip(image.getpixel((x, y)), background)) > limit for y in range(image.height))]
                print(columns[-1] - columns[0] + 1 if columns else 0)
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, artifacts.appendingPathComponent(name + ".png").path, String(threshold)]), as: UTF8.self)
        return try unwrap(Int(output.trimmingCharacters(in: .whitespacesAndNewlines)), "the ink width")
    }
}
