#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

package struct PHGtkAssetIcon: GtkWidgetRepresentable {
    private let assetPath: String
    private let width: Int32
    private let height: Int32

    package init?(asset: String, width: Double?, height: Double?) {
        guard asset == "PlayhouseLogo",
              let executable = PlayhouseAppIdentity.siblingExecutable("playhouse") else { return nil }
        let url = executable.deletingLastPathComponent()
            .appendingPathComponent("Assets", isDirectory: true).appendingPathComponent("PlayhouseLogo.png")
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        assetPath = url.path
        self.width = Self.dimension(width)
        self.height = Self.dimension(height)
    }

    private static func dimension(_ value: Double?) -> Int32 {
        guard let value, value.isFinite else { return 32 }
        return Int32(min(512, max(1, value)).rounded())
    }

    package func makeGtkWidget(context: Context) -> Gtk.Image { Gtk.Image() }

    package func updateGtkWidget(_ widget: Gtk.Image, context: Context) {
        guard let pixels = gdk_pixbuf_new_from_file_at_scale(assetPath, width, height, 1, nil) else { return }
        gtk_image_set_from_pixbuf(OpaquePointer(widget.widgetPointer), pixels)
        widget.pixelSize = Int(max(width, height))
        g_object_unref(UnsafeMutableRawPointer(pixels))
        gtk_widget_set_overflow(widget.widgetPointer, GTK_OVERFLOW_HIDDEN)
    }
}
#endif
