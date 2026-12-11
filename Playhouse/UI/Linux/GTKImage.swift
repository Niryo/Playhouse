#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import SwiftCrossUI

/// A decoded picture, Linux's counterpart of `NSImage`: the encoded bytes and
/// the GDK texture GTK draws them with.
public final class PHPlatformImage: NSObject, @unchecked Sendable {
    public let data: Data
    public let size: CGSize
    fileprivate let texture: OpaquePointer

    /// Decodes PNG, JPEG, GIF, WebP and the other formats GDK reads; nil when `data` isn't a picture.
    public init?(data: Data) {
        guard !data.isEmpty else { return nil }
        let bytes = data.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        guard let texture = gdk_texture_new_from_bytes(bytes, nil) else { return nil }
        self.texture = texture
        self.data = data
        size = CGSize(width: Double(gdk_texture_get_width(texture)), height: Double(gdk_texture_get_height(texture)))
    }

    public convenience init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(data: data)
    }

    package var pixelSize: CGSize { size }

    public var isValid: Bool { size.width > 0 && size.height > 0 }

    /// The picture as PNG bytes.
    public var pngData: Data? {
        guard let bytes = gdk_texture_save_to_png_bytes(texture) else { return nil }
        defer { g_bytes_unref(bytes) }
        var length: gsize = 0
        guard let start = g_bytes_get_data(bytes, &length) else { return nil }
        return Data(bytes: start, count: Int(length))
    }

    deinit { g_object_unref(UnsafeMutableRawPointer(texture)) }
}

/// A picture drawn by a `GtkPicture`, scaled to fit or fill the space it is given.
package struct PHGtkPicture: GtkWidgetRepresentable {
    private let image: PHPlatformImage
    private let fill: Bool

    package init(image: PHPlatformImage, fill: Bool) {
        self.image = image
        self.fill = fill
    }

    package func makeGtkWidget(context: Context) -> Gtk.Widget {
        Gtk.Widget(gtk_picture_new())
    }

    package func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        let picture = OpaquePointer(widget.widgetPointer)
        gtk_picture_set_paintable(picture, image.texture)
        gtk_picture_set_content_fit(picture, fill ? GTK_CONTENT_FIT_COVER : GTK_CONTENT_FIT_CONTAIN)
        gtk_picture_set_can_shrink(picture, 1)
        gtk_widget_set_overflow(widget.widgetPointer, GTK_OVERFLOW_HIDDEN)
    }

    /// The space it is offered, as SwiftUI's resizable image takes its frame: GTK's natural size
    /// is the picture's pixel size, which left a small picture at that size inside a larger frame.
    package func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        return ViewSize(finite(proposal.width) ?? image.size.width, finite(proposal.height) ?? image.size.height)
    }
}
#endif
