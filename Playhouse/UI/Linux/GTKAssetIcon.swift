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

    package final class Coordinator {
        fileprivate var requested: AssetVariant?
        fileprivate var requestGeneration: UInt64 = 0
    }

    package func makeCoordinator() -> Coordinator { Coordinator() }

    package func makeGtkWidget(context: Context) -> Gtk.Image {
        let widget = Gtk.Image()
        gtk_widget_set_overflow(widget.widgetPointer, GTK_OVERFLOW_HIDDEN)
        return widget
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Image, context: Context) -> ViewSize {
        ViewSize(Double(width), Double(height))
    }

    package func updateGtkWidget(_ widget: Gtk.Image, context: Context) {
        let tint = template ? AssetTint(color: GTKAtomAppearance.color(color).resolve(in: context.environment)) : nil
        let variant = AssetVariant(path: assetPath, width: width, height: height, tint: tint)
        let coordinator = context.coordinator
        guard coordinator.requested != variant else { return }
        coordinator.requested = variant
        coordinator.requestGeneration &+= 1
        let generation = coordinator.requestGeneration
        widget.pixelSize = Int(max(width, height))
        AssetBitmaps.load(variant) { [weak widget, weak coordinator] bitmap in
            guard let widget, let coordinator, coordinator.requestGeneration == generation else { return }
            guard let bitmap else {
                coordinator.requested = nil
                return
            }
            gtk_image_set_from_pixbuf(OpaquePointer(widget.widgetPointer), bitmap.pixels)
        }
    }
}

@MainActor
private enum AssetBitmaps {
    /// Bundled assets stay fixed for this process. Share rendered variants across widgets so
    /// new pages and repeated layout probes do not reopen a file or launch its decoder.
    private static let cache: NSCache<NSString, AssetBitmap> = {
        let cache = NSCache<NSString, AssetBitmap>()
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1_024 * 1_024
        return cache
    }()
    private static var waiting: [AssetVariant: [(AssetBitmap?) -> Void]] = [:]
    private static var queued: ArraySlice<AssetVariant> = []
    private static var activeDecodes = 0

    static func load(_ variant: AssetVariant, completion: @escaping (AssetBitmap?) -> Void) {
        if let cached = cache.object(forKey: variant.cacheKey) {
            completion(cached)
            return
        }
        if waiting[variant] != nil {
            waiting[variant, default: []].append(completion)
            return
        }
        waiting[variant] = [completion]
        queued.append(variant)
        startNext()
    }

    private static func startNext() {
        // A plugin can request a different size or tint in every row. Limit how many
        // native decoders can run at once when a layout misses the cache.
        guard activeDecodes < 3, let variant = queued.popFirst() else { return }
        if queued.isEmpty { queued = [] }
        activeDecodes += 1
        Task {
            // GdkPixbuf can wait for an image decoder process. Keep that wait off the GTK thread.
            let bitmap = try? await PlayhouseBackgroundOperation.run(priority: .userInitiated) {
                AssetBitmap.decode(variant)
            }
            if let bitmap {
                cache.setObject(bitmap, forKey: variant.cacheKey,
                                cost: Int(gdk_pixbuf_get_byte_length(bitmap.pixels)))
            }
            let completions = waiting.removeValue(forKey: variant) ?? []
            for completion in completions { completion(bitmap) }
            activeDecodes -= 1
            startNext()
        }
    }
}

private struct AssetVariant: Hashable, Sendable {
    var path: String
    var width: Int32
    var height: Int32
    var tint: AssetTint?

    var cacheKey: NSString {
        let paint = tint.map { "\($0.red),\($0.green),\($0.blue),\($0.opacity.bitPattern)" } ?? "original"
        return "\(path)|\(width)x\(height)|\(paint)" as NSString
    }
}

private struct AssetTint: Hashable, Sendable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
    var opacity: Double

    init(color: SwiftCrossUI.Color.Resolved) {
        red = Self.channel(color.red)
        green = Self.channel(color.green)
        blue = Self.channel(color.blue)
        opacity = Double(max(0, min(1, color.opacity)))
    }

    private static func channel(_ value: Float) -> UInt8 {
        UInt8(max(0, min(255, (value * 255).rounded())))
    }

    func apply(to pixels: OpaquePointer) {
        guard gdk_pixbuf_get_n_channels(pixels) == 4, let bytes = gdk_pixbuf_get_pixels(pixels) else { return }
        let rowStride = Int(gdk_pixbuf_get_rowstride(pixels))
        let columns = Int(gdk_pixbuf_get_width(pixels))
        let rows = Int(gdk_pixbuf_get_height(pixels))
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

/// Pixel data is configured on the decoding worker before publication, then read-only.
private final class AssetBitmap: @unchecked Sendable {
    let pixels: OpaquePointer

    init(pixels: OpaquePointer) { self.pixels = pixels }

    static func decode(_ variant: AssetVariant) -> AssetBitmap? {
        guard let loaded = gdk_pixbuf_new_from_file_at_scale(variant.path, variant.width, variant.height, 1, nil) else {
            return nil
        }
        if let tint = variant.tint, let alpha = gdk_pixbuf_add_alpha(loaded, 0, 0, 0, 0) {
            g_object_unref(UnsafeMutableRawPointer(loaded))
            tint.apply(to: alpha)
            return AssetBitmap(pixels: alpha)
        }
        return AssetBitmap(pixels: loaded)
    }

    deinit { g_object_unref(UnsafeMutableRawPointer(pixels)) }
}
#endif
