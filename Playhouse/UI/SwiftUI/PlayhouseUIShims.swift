#if canImport(SwiftUI)
import AppKit
import PlayhouseCore
import SwiftUI

// The view features SwiftCrossUI lacks, each behind one PlayhouseUI modifier. On macOS they are
// SwiftUI's own; a Linux build implements them with raw GTK (a context menu, hover tracking) or
// draws nothing where the toolkit can't (shadows, materials, continuous corners, masks).
// scripts/check-module-boundaries.py rejects the SwiftUI forms in atoms and composites.

extension PHImage {
    /// The image of a Playhouse icon.
    public init(icon: PHIcon) {
        self.init(systemName: icon.sfSymbolName)
    }
}

extension PHLabel where Title == PHText, Icon == PHImage {
    /// A title beside a Playhouse icon.
    public init(_ title: some StringProtocol, icon: PHIcon) {
        self.init(title, systemImage: icon.sfSymbolName)
    }
}

// Keep the native Button type for alerts, confirmation dialogs and command menus.
@MainActor
package func PHButton<Label: PHView>(
    role: PHButtonRole? = nil,
    diagnostic: PHControlDiagnostic = .init(),
    file: StaticString = #fileID, line: UInt = #line,
    action: @escaping () -> Void,
    @PHViewBuilder label: () -> Label
) -> SwiftUI.Button<Label> {
    SwiftUI.Button(role: role, action: {
        diagnostic.activate(file: file, line: line, perform: action)
    }, label: label)
}

@MainActor
package func PHButton(
    _ title: String,
    role: PHButtonRole? = nil,
    diagnostic: PHControlDiagnostic = .init(),
    file: StaticString = #fileID, line: UInt = #line,
    action: @escaping () -> Void
) -> SwiftUI.Button<PHText> {
    SwiftUI.Button(title, role: role) {
        var details = diagnostic
        details.control = details.control ?? title
        details.state["disabled"] = details.state["disabled"] ?? "false"
        if let role { details.state["role"] = String(describing: role) }
        details.activate(file: file, line: line, perform: action)
    }
}

@MainActor
package func PHButton(
    _ title: String, icon: PHIcon,
    role: PHButtonRole? = nil,
    diagnostic: PHControlDiagnostic = .init(),
    file: StaticString = #fileID, line: UInt = #line,
    action: @escaping () -> Void
) -> SwiftUI.Button<PHLabel<PHText, PHImage>> {
    SwiftUI.Button(title, systemImage: icon.sfSymbolName, role: role) {
        var details = diagnostic
        details.control = details.control ?? title
        details.state["disabled"] = details.state["disabled"] ?? "false"
        if let role { details.state["role"] = String(describing: role) }
        details.activate(file: file, line: line, perform: action)
    }
}

@MainActor
package func phDiagnosticWindow() -> String? {
    (NSApp?.currentEvent?.window ?? NSApp?.keyWindow).map { String($0.windowNumber) }
}

/// AppKit keeps currentEvent after dispatch. Only consider an event observed in
/// the current dispatch cycle, so a later programmatic activation cannot reuse it.
@MainActor
package enum PHInputOrigin {
    private static var monitor: Any?
    fileprivate static var event: NSEvent?

    package static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .keyDown, .keyUp
        ]) { current in
            MainActor.assumeIsolated {
                event = current
                DispatchQueue.main.async {
                    if event === current { event = nil }
                }
                return current
            }
        }
    }
}

/// When the input event being handled happened, in seconds since startup, or nil when the
/// action didn't come from one (accessibility, programmatic).
@MainActor
package func phInputEventTime() -> TimeInterval? {
    guard let event = PHInputOrigin.event, NSApp?.currentEvent === event else { return nil }
    return event.timestamp
}

/// The longest gap between two clicks of one double-click, as the user has set it.
@MainActor
package func phDoubleClickInterval() -> TimeInterval { NSEvent.doubleClickInterval }

@MainActor
package func phInputSource() -> String {
    guard let event = PHInputOrigin.event, NSApp?.currentEvent === event else { return "accessibility_or_programmatic" }
    switch event.type {
    case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
        return "mouse"
    case .keyDown, .keyUp:
        if event.keyCode == 36 || event.keyCode == 76 { return "return" }
        if event.keyCode == 53 { return "escape" }
        return event.modifierFlags.contains(.command) ? "keyboard_shortcut" : "keyboard"
    default: return "accessibility_or_programmatic"
    }
}

extension PHView {
    package func phLogLink(_ diagnostic: PHControlDiagnostic) -> some PHView {
        environment(\.openURL, OpenURLAction { _ in
            diagnostic.activate {}
            return .systemAction
        })
    }

    package func phLoggedTap(_ control: String, file: StaticString = #fileID, line: UInt = #line,
                             perform: @escaping () -> Void) -> some PHView {
        onTapGesture {
            PHControlDiagnostic(control: control).activate(file: file, line: line, perform: perform)
        }
    }
}

extension PHRoundedRectangle {
    /// A rounded rectangle with continuous (squircle) corners where the platform draws them.
    public static func phContinuous(cornerRadius: CGFloat) -> PHRoundedRectangle {
        PHRoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

extension PHUnevenRoundedRectangle {
    /// The same, with each corner its own radius.
    public static func phContinuous(cornerRadii: RectangleCornerRadii) -> PHUnevenRoundedRectangle {
        PHUnevenRoundedRectangle(cornerRadii: cornerRadii, style: .continuous)
    }
}

extension PHMaterial {
    package var shapeStyle: Material {
        switch self {
        case .ultraThin: .ultraThinMaterial
        case .regular: .regularMaterial
        case .bar: .bar
        }
    }
}

extension PHView {
    /// A context menu on right-click.
    public func phContextMenu<MenuItems: PHView>(@PHViewBuilder menuItems: () -> MenuItems) -> some PHView {
        contextMenu(menuItems: menuItems)
    }

    /// A drop shadow.
    public func phShadow(color: PHColor = .init(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some PHView {
        shadow(color: color, radius: radius, x: x, y: y)
    }

    /// Tells `action` when the pointer enters (true) and leaves (false) the view.
    public func phOnHover(perform action: @escaping (Bool) -> Void) -> some PHView {
        onHover(perform: action)
    }

    /// Masks the view with the alpha of `mask`.
    public func phMask<Mask: PHView>(alignment: PHAlignment = .center, @PHViewBuilder _ mask: () -> Mask) -> some PHView {
        self.mask(alignment: alignment, mask)
    }

    /// A translucent material behind the view, in `shape`.
    public func phMaterialBackground<S: PHShape>(_ material: PHMaterial, in shape: S) -> some PHView {
        background(material.shapeStyle, in: shape)
    }

    /// A translucent material behind the view.
    public func phMaterialBackground(_ material: PHMaterial) -> some PHView {
        background(material.shapeStyle)
    }
}
#endif
