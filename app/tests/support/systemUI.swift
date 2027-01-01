// What the tests read and press outside the page (menu bar menus, file panel sheets, keys), through
// the Accessibility API and key events. The VM's runner has the Accessibility permission these need;
// scripting System Events needs Automation too, which macOS asks for in a dialog nobody answers.
// Usage: system-ui <command> <pid> [arguments]; the result is one line of JSON.
import AppKit
import ApplicationServices

struct Failure: Error { let text: String }

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
}
func text(_ element: AXUIElement, _ name: String) -> String? { value(element, name) as? String }
func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { text(element, kAXRoleAttribute) ?? "" }
func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
    guard let found = value(parent, name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
    return (found as! AXUIElement)
}
func frame(_ element: AXUIElement) throws -> [String: Any] {
    var origin = CGPoint.zero, size = CGSize.zero
    guard let position = value(element, kAXPositionAttribute), let extent = value(element, kAXSizeAttribute),
          AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size)
    else { throw Failure(text: "\(role(element)) \(text(element, kAXTitleAttribute) ?? "") has no frame") }
    return ["x": origin.x, "y": origin.y, "width": size.width, "height": size.height]
}
func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func until<T>(_ what: String, seconds: Double = 5, _ read: () throws -> T?) throws -> T {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
        if let found = try read() { return found }
        guard Date() < deadline else { throw Failure(text: "\(what) did not appear") }
        wait(0.05)
    }
}

func press(_ element: AXUIElement) throws {
    // An open menu holds the app in its own event loop, so the press that opens it can go unanswered.
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    guard result == .success || result == .cannotComplete else { throw Failure(text: "Press failed: \(result.rawValue)") }
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        event.post(tap: .cghidEventTap)
        wait(0.03)
    }
}
func type(_ string: String) {
    for character in string {
        let units = Array(String(character).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.post(tap: .cghidEventTap)
            wait(0.005)
        }
    }
}

func sheets(_ parent: AXUIElement) -> [AXUIElement] { children(parent).filter { role($0) == kAXSheetRole } }
/// A part of a panel by test, without walking its file list.
func find(_ parent: AXUIElement, depth: Int = 0, _ test: (AXUIElement) -> Bool) -> AXUIElement? {
    let lists = ["AXScrollArea", "AXOutline", "AXBrowser", "AXTable", "AXList"]
    for child in children(parent) {
        if test(child) { return child }
        if depth > 6 || lists.contains(role(child)) { continue }
        if let found = find(child, depth: depth + 1, test) { return found }
    }
    return nil
}

@main struct SystemUI {
    static func main() {
        do {
            guard AXIsProcessTrusted() else { throw Failure(text: "This process has no Accessibility permission.") }
            let data = try JSONSerialization.data(withJSONObject: run(Array(CommandLine.arguments.dropFirst())), options: [.fragmentsAllowed])
            print(String(decoding: data, as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("\((error as? Failure)?.text ?? "\(error)")\n".utf8))
            exit(1)
        }
    }

    static func run(_ arguments: [String]) throws -> Any {
        guard arguments.count >= 2, let pid = pid_t(arguments[1]) else { throw Failure(text: "Usage: system-ui <command> <pid>") }
        let rest = Array(arguments.dropFirst(2))
        if arguments[0] == "front-finder" {
            // A rapid switch can race the previous activation. Request focus only
            // while Finder is not frontmost, within the usual AX deadline.
            return try until("Finder in front") { () -> Bool? in
                guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
                    throw Failure(text: "Finder is not running.")
                }
                let target = AXUIElementCreateApplication(finder.processIdentifier)
                AXUIElementSetMessagingTimeout(target, 5)
                if value(target, kAXFrontmostAttribute) as? Bool == true { return true }
                let result = AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                guard result == .success || result == .cannotComplete else {
                    throw Failure(text: "Finder activation failed (AX error \(result.rawValue)).")
                }
                return nil
            }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 5)

        func menuBarItems() throws -> [AXUIElement] {
            try until("The menu bar of \(pid)") { element(app, kAXMenuBarAttribute).map(children) }
        }
        func menuBarItem(_ title: String) throws -> AXUIElement {
            let items = try menuBarItems()
            guard let item = items.first(where: { text($0, kAXTitleAttribute) == title })
            else { throw Failure(text: "No \(title) menu: \(items.map { text($0, kAXTitleAttribute) ?? "" })") }
            return item
        }
        func open(_ item: AXUIElement) throws -> AXUIElement {
            AXUIElementSetMessagingTimeout(item, 1)
            try press(item)
            AXUIElementSetMessagingTimeout(item, 5)
            wait(0.6)
            return try until("The menu") { children(item).first { role($0) == kAXMenuRole } }
        }
        // Any window's: the folder chooser is a sheet of Settings' window, not always the front one.
        func windowSheets() -> [AXUIElement] {
            (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).flatMap(sheets)
        }
        func panelSheet() -> AXUIElement? { windowSheets().first }
        /// A pop-up button's open menu, which hangs from no menu bar title: the element its window shows.
        func popUpMenu() throws -> AXUIElement {
            try until("The pop-up menu") {
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                for window in windows where window[kCGWindowOwnerPID as String] as? Int == Int(pid)
                    && window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) {
                    guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
                    var hit: AXUIElement?
                    let point = (x: bounds["X"]! + bounds["Width"]! / 2, y: bounds["Y"]! + bounds["Height"]! / 2 + 4)
                    guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { continue }
                    var found = hit
                    while let current = found, role(current) != kAXMenuRole { found = element(current, kAXParentAttribute) }
                    if let found { return found }
                }
                return nil
            }
        }

        switch arguments[0] {
        case "front":
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            return try until("The app in front") { value(app, kAXFrontmostAttribute) as? Bool == true ? true : nil }
        case "menu-titles":
            return try rest.map { try frame(menuBarItem($0)) }
        case "open-menu":
            let item = try rest[0] == "Playhouse" ? menuBarItems()[1] : menuBarItem(rest[0])
            let menu = try open(item)
            return ["title": try frame(item), "menu": try frame(menu), "rows": try children(menu).map { row in
                try frame(row).merging(["name": text(row, kAXTitleAttribute) as Any? ?? NSNull()]) { $1 }
            }] as [String: Any]
        case "menu-open":
            // The menu's own window: a title can stay selected to accessibility after its menu closed.
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return windows.contains {
                $0[kCGWindowOwnerPID as String] as? Int == Int(pid) && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow))
            }
        case "help-windows":
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return windows.compactMap { window -> [String: CGFloat]? in
                guard window[kCGWindowOwnerPID as String] as? Int == Int(pid),
                      let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      let x = bounds["X"], let y = bounds["Y"],
                      let width = bounds["Width"], let height = bounds["Height"],
                      width >= 40, (14...55).contains(height) else { return nil }
                return ["x": x, "y": y, "width": width, "height": height]
            }
        case "pop-up-menu":
            let menu = try popUpMenu()
            return ["menu": try frame(menu), "rows": try children(menu).map { row in
                try frame(row).merging(["name": text(row, kAXTitleAttribute) ?? "", "checked": text(row, kAXMenuItemMarkCharAttribute)?.isEmpty == false]) { $1 }
            }] as [String: Any]
        case "pop-up-item":
            guard let row = children(try popUpMenu()).first(where: { text($0, kAXTitleAttribute) == rest[0] }) else { throw Failure(text: "No \(rest[0]) in the menu") }
            try press(row)
            return true
        case "app-menu-item":
            // The app menu follows the Apple menu.
            let menu = try open(menuBarItems()[1])
            guard let row = children(menu).first(where: { text($0, kAXTitleAttribute) == rest[0] }) else { throw Failure(text: "No \(rest[0]) in the app menu") }
            guard value(row, kAXEnabledAttribute) as? Bool == true else { throw Failure(text: "\(rest[0]) is disabled") }
            try press(row)
            return true
        case "menu-item":
            // Opens a menu bar menu and presses the item its remaining titles lead to, through submenus.
            let menu = try open(menuBarItem(rest[0]))
            var rows = children(menu)
            for (index, name) in rest.dropFirst().enumerated() {
                guard let row = rows.first(where: { text($0, kAXTitleAttribute) == name })
                else { throw Failure(text: "No \(name) in \(rest[0]): \(rows.map { text($0, kAXTitleAttribute) ?? "" })") }
                guard value(row, kAXEnabledAttribute) as? Bool == true else { throw Failure(text: "\(name) is disabled") }
                if index == rest.count - 2 { try press(row); return true }
                rows = children(row).first { role($0) == kAXMenuRole }.map(children) ?? []
            }
            throw Failure(text: "No menu item named")
        case "sheets":
            return windowSheets().count
        case "panel-sheets":
            return panelSheet().map { sheets($0).count } ?? 0
        case "panel-location":
            let location = panelSheet().flatMap { find($0) { text($0, kAXIdentifierAttribute) == "where popup" } }
            return location.flatMap { text($0, kAXValueAttribute) } ?? ""
        case "confirm-alert":
            for window in value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                guard find(window, { text($0, kAXValueAttribute) == rest[0] || text($0, kAXTitleAttribute) == rest[0] }) != nil,
                      let button = find(window, { role($0) == kAXButtonRole && text($0, kAXTitleAttribute) == "OK" }) else { continue }
                try press(button)
                return true
            }
            return false
        case "panel-confirm":
            guard let button = panelSheet().flatMap({ find($0) { role($0) == kAXButtonRole && text($0, kAXTitleAttribute) == rest[0] } }),
                  value(button, kAXEnabledAttribute) as? Bool == true else { return false }
            try press(button)
            return true
        case "escape": key(53)
        case "command-key":
            guard let code = CGKeyCode(rest[0]) else { throw Failure(text: "command-key takes a key code") }
            key(code, .maskCommand)
        case "go-to-folder": key(5, [.maskCommand, .maskShift])
        case "type-path":
            key(0, .maskCommand)
            type(rest[0])
            wait(0.5)
            key(36)
        default: throw Failure(text: "Unknown command \(arguments[0])")
        }
        return true
    }
}
