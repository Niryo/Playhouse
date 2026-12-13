#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import SwiftCrossUI

/// The window's own title bar, the GNOME counterpart of a macOS window's title bar: `content`
/// (the title and the commands macOS keeps in its menu bar) over a GtkWindowHandle, so dragging
/// its empty parts moves the window and double-clicking them maximizes it, followed by the
/// desktop's window buttons (GtkWindowControls, laid out by its `gtk-decoration-layout`).
///
/// The window draws no other title bar: it takes a hidden titlebar widget before GTK realizes it,
/// which turns on client-side decorations, so neither GTK's default header bar nor the window
/// manager's frame is drawn, and the window's content starts with this bar as on macOS.
package struct PHGtkWindowTitleBar<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: Content

    package init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    package var body: some SwiftCrossUI.View {
        HStack(spacing: 0) {
            WindowControls(side: GTK_PACK_START)
            content
            WindowControls(side: GTK_PACK_END)
        }
        .background(WindowHandle())
        .inspectWindow { window in playhouse_gtk_hide_window_titlebar(window.widgetPointer) }
    }

    private struct WindowHandle: GtkWidgetRepresentable {
        func makeGtkWidget(context: Context) -> Gtk.Widget {
            let widget = Gtk.Widget(gtk_window_handle_new())
            widget.expandHorizontally = true
            widget.expandVertically = true
            return widget
        }

        func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {}
    }

    /// The window buttons on one side; empty, and so of no size, when the desktop puts none there.
    private struct WindowControls: GtkWidgetRepresentable {
        let side: GtkPackType

        func makeGtkWidget(context: Context) -> Gtk.Widget {
            Gtk.Widget(gtk_window_controls_new(side))
        }

        func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {}
    }
}
#endif
