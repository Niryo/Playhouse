#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import SwiftCrossUI

/// The text field atom's Up, Down (and, while `horizontalArrows` is on, Left and Right) and Escape keys, as macOS's `onKeyPress` in `AtomTextField`:
/// a key goes to its handler, which consumes it, only while that handler is given; otherwise
/// the entry handles it as usual (GTK moves focus on Up and Down).
private final class PHTextFieldKeyHandlers {
    var onArrow: ((String) -> Void)?
    var horizontalArrows = false
    var onEscape: (() -> Void)?
}

private struct PHTextFieldKeysView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let onArrow: ((String) -> Void)?
    let horizontalArrows: Bool
    let onEscape: (() -> Void)?
    @State private var handlers = PHTextFieldKeyHandlers()

    var body: some SwiftCrossUI.View {
        // The handlers change with the owner's state, so the controller reads the latest ones.
        handlers.onArrow = onArrow
        handlers.horizontalArrows = horizontalArrows
        handlers.onEscape = onEscape
        let handlers = handlers
        return inspectedNode(content) { widget in
            let box = Unmanaged.passRetained(handlers).toOpaque()
            // A capture-phase controller on the field's container sees the focused entry's keys first.
            playhouse_gtk_add_key_handler(widget.widgetPointer, box, { context, keyval, _ in
                let handlers = Unmanaged<PHTextFieldKeyHandlers>.fromOpaque(context!).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    switch keyval {
                    case UInt32(GDK_KEY_Down), UInt32(GDK_KEY_KP_Down), UInt32(GDK_KEY_Up), UInt32(GDK_KEY_KP_Up):
                        guard let onArrow = handlers.onArrow else { return 0 }
                        let down = keyval == UInt32(GDK_KEY_Down) || keyval == UInt32(GDK_KEY_KP_Down)
                        onArrow(down ? "down" : "up")
                        return 1
                    case UInt32(GDK_KEY_Left), UInt32(GDK_KEY_KP_Left), UInt32(GDK_KEY_Right), UInt32(GDK_KEY_KP_Right):
                        guard handlers.horizontalArrows, let onArrow = handlers.onArrow else { return 0 }
                        let right = keyval == UInt32(GDK_KEY_Right) || keyval == UInt32(GDK_KEY_KP_Right)
                        onArrow(right ? "right" : "left")
                        return 1
                    case UInt32(GDK_KEY_Escape):
                        guard let onEscape = handlers.onEscape else { return 0 }
                        onEscape()
                        return 1
                    default:
                        return 0
                    }
                }
            }, { context in
                Unmanaged<PHTextFieldKeyHandlers>.fromOpaque(context!).release()
            })
        }
    }
}

extension SwiftCrossUI.View {
    /// Hands the field's Up/Down arrows (and Left/Right with `horizontalArrows`) to `onArrow` and
    /// Escape to `onEscape` while they are given.
    package func phTextFieldKeys(onArrow: ((String) -> Void)?, horizontalArrows: Bool = false, onEscape: (() -> Void)?) -> some SwiftCrossUI.View {
        PHTextFieldKeysView(content: self, onArrow: onArrow, horizontalArrows: horizontalArrows, onEscape: onEscape)
    }

    /// As macOS's `.textFieldStyle(.plain)`: the entry draws no border, bezel or background, so
    /// it is only as tall as its text. The class goes on when the entry is made, before its first
    /// measurement, and follows `plain` on every update.
    package func phPlainTextField(_ plain: Bool) -> some SwiftCrossUI.View {
        inspect([.onCreate, .afterUpdate]) { widget in
            PHPlainTextFieldStyle.install()
            if plain { gtk_widget_add_css_class(widget.widgetPointer, PHPlainTextFieldStyle.cssClass) }
            else { gtk_widget_remove_css_class(widget.widgetPointer, PHPlainTextFieldStyle.cssClass) }
        }
    }
}

@MainActor
private enum PHPlainTextFieldStyle {
    static let cssClass = "playhouse-plain"
    /// Above the application priority of the per-widget rules SwiftCrossUI gives every control,
    /// which set an entry's background: GTK takes a property from the highest-priority provider
    /// with a matching rule, whatever the selectors' specificity.
    private static var provider: Gtk.CSSProvider?

    static func install() {
        guard provider == nil else { return }
        let provider = Gtk.CSSProvider(priority: UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER))
        provider.loadCss(from: """
            entry.\(cssClass) { border: none; box-shadow: none; outline: none; background: none; \
            min-height: 0; padding: 0; }
            """)
        self.provider = provider
    }
}
#endif
