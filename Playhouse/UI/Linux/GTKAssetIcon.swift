#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

/// An asset-catalog image (`Assets.xcassets/<name>.imageset`), staged beside the executable as
/// `Assets/<name>.png` or `.svg` (scripts/linux/stage-desktop-assets.sh). As macOS draws an
/// asset in template mode unless it is `original`, a template image is drawn in `color`.
package struct PHGtkAssetIcon: GtkWidgetRepresentable {
    private let assetPath: String
    private let width: Int32
    private let height: Int32
    private let template: Bool
    private let color: String?

    package init?(asset: String, width: Double?, height: Double?, original: Bool = true, color: String? = nil) {
        guard let executable = PlayhouseAppIdentity.siblingExecutable("playhouse") else { return nil }
        let directory = executable.deletingLastPathComponent().appendingPathComponent("Assets", isDirectory: true)
        guard let url = ["png", "svg"].lazy.map({ directory.appendingPathComponent("\(asset).\($0)") })
                .first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else { return nil }
        assetPath = url.path
        self.width = Self.dimension(width)
        self.height = Self.dimension(height)
        template = !original
        self.color = color
    }

    private static func dimension(_ value: Double?) -> Int32 {
        guard let value, value.isFinite else { return 32 }
        return Int32(min(512, max(1, value)).rounded())
    }

    package func makeGtkWidget(context: Context) -> Gtk.Image { Gtk.Image() }

    package func updateGtkWidget(_ widget: Gtk.Image, context: Context) {
        guard let loaded = gdk_pixbuf_new_from_file_at_scale(assetPath, width, height, 1, nil) else { return }
        var pixels = loaded
        if template, let alpha = gdk_pixbuf_add_alpha(loaded, 0, 0, 0, 0) {
            g_object_unref(UnsafeMutableRawPointer(loaded))
            pixels = alpha
            let tint = GTKAtomAppearance.color(color).resolve(in: context.environment)
            let rowStride = Int(gdk_pixbuf_get_rowstride(pixels))
            let channels = Int(gdk_pixbuf_get_n_channels(pixels))
            let columns = Int(gdk_pixbuf_get_width(pixels)), rows = Int(gdk_pixbuf_get_height(pixels))
            if channels == 4, let bytes = gdk_pixbuf_get_pixels(pixels) {
                let red = UInt8(max(0, min(255, (tint.red * 255).rounded())))
                let green = UInt8(max(0, min(255, (tint.green * 255).rounded())))
                let blue = UInt8(max(0, min(255, (tint.blue * 255).rounded())))
                let opacity = Double(max(0, min(1, tint.opacity)))
                for row in 0..<rows {
                    for column in 0..<columns {
                        let pixel = bytes + row * rowStride + column * 4
                        pixel[0] = red
                        pixel[1] = green
                        pixel[2] = blue
                        pixel[3] = UInt8((Double(pixel[3]) * opacity).rounded())
                    }
                }
            }
        }
        gtk_image_set_from_pixbuf(OpaquePointer(widget.widgetPointer), pixels)
        widget.pixelSize = Int(max(width, height))
        g_object_unref(UnsafeMutableRawPointer(pixels))
        gtk_widget_set_overflow(widget.widgetPointer, GTK_OVERFLOW_HIDDEN)
    }
}
#endif
