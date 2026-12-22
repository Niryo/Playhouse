#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

/// The glyphs the GTK app draws for `PHIcon`s, bundled with it (`Resources/LinuxIcons`, staged as
/// `Assets/Icons` beside the executables) so every icon matches its macOS SF Symbol whatever the
/// desktop's icon theme. Each is a symbolic SVG that GTK's own renderer (`GtkSvg`) draws in the
/// widget's CSS color and stroke weight. Its `width` and `height` are the SF Symbol's SwiftUI frame
/// at 100 points, so an icon takes the frame, ink box and baseline the symbol has on macOS.
package enum PHBundledIcons {
    package struct Glyph {
        /// The SF Symbol's frame at 100 points.
        package let width: Double
        package let height: Double
        fileprivate let data: Data

        /// The frame at `pointSize`, as SwiftUI sizes the symbol for a font of that size.
        package func size(pointSize: Double) -> (width: Double, height: Double) {
            (width * pointSize / 100, height * pointSize / 100)
        }
    }

    private struct Key: Hashable {
        let name: String
        let weight: Font.Weight
    }

    @MainActor private static var glyphs: [String: Glyph?] = [:]
    @MainActor private static var paintables: [Key: OpaquePointer] = [:]
    @MainActor private static var substituted: Set<String> = []

    private static let directory: URL? = PlayhouseAppIdentity.siblingExecutable("playhouse")?
        .deletingLastPathComponent().appendingPathComponent("Assets/Icons", isDirectory: true)

    /// The glyph drawn for a plugin's SF Symbol name the set has no glyph for. macOS draws any SF
    /// Symbol, but only Playhouse's own icons can be bundled here, so such a name keeps its place
    /// (an icon-only button stays visible) with the plugin symbol rather than drawing nothing.
    package static let substitute = PHIcon.puzzlepieceExtension

    /// The bundled icon that draws `icon`: itself, `substitute` for a plugin's name the set lacks,
    /// or nil for an empty name, which draws nothing as `Image(systemName: "")` does.
    @MainActor
    private static func bundled(_ icon: PHIcon) -> PHIcon? {
        guard case .named(let name) = icon else { return icon }
        guard !name.isEmpty else { return nil }
        if substituted.insert(name).inserted {
            PlayhouseDiagnostics.record("icons.bundled.substituted", fields: ["icon": name, "glyph": substitute.sfSymbolName])
        }
        return substitute
    }

    /// The icon's glyph: every `PHIcon` case has one (scripts/check-icon-glyphs.py fails the build
    /// otherwise), and a plugin's name the set lacks draws `substitute`'s.
    @MainActor
    package static func glyph(_ icon: PHIcon) -> Glyph? {
        guard let name = bundled(icon)?.sfSymbolName else { return nil }
        if let cached = glyphs[name] { return cached }
        let glyph = directory.flatMap { load($0.appendingPathComponent(name + ".svg")) }
        if glyph == nil {
            PlayhouseDiagnostics.record("icons.bundled.missing", fields: ["icon": name])
        }
        glyphs[name] = glyph
        return glyph
    }

    /// The glyph's `GtkSvg` at `weight`, shared by every widget that draws it. GTK recolors it with
    /// the drawing widget's CSS color.
    @MainActor
    package static func paintable(_ icon: PHIcon, weight: Font.Weight = .regular) -> OpaquePointer? {
        guard let glyph = glyph(icon), let name = bundled(icon)?.sfSymbolName else { return nil }
        let key = Key(name: name, weight: weight)
        if let paintable = paintables[key] { return paintable }
        let paintable = glyph.data.withUnsafeBytes { buffer in
            playhouse_icon_svg_new(buffer.baseAddress, buffer.count, gtkWeight(weight))
        }
        guard let paintable else { return nil }
        paintables[key] = paintable
        return paintable
    }

    /// A new GtkImage of the icon's glyph, sized by its CSS like any image in a menu row.
    @MainActor
    package static func image(_ icon: PHIcon) -> UnsafeMutablePointer<GtkWidget>? {
        paintable(icon).flatMap { gtk_image_new_from_paintable($0) }
    }

    /// A new GtkPicture of the icon's glyph fitted into a `side`-pixel square at its own aspect,
    /// leading-aligned, as an NSMenu item draws its image at its own width from the leading edge.
    /// A GtkImage would center a narrow glyph (arrow.triangle.pull) in its square. The glyph's SVG
    /// declares the fitted size, so the picture asks for no more than that.
    @MainActor
    package static func fittedPicture(_ icon: PHIcon, side: Double) -> UnsafeMutablePointer<GtkWidget>? {
        guard let glyph = glyph(icon), let name = bundled(icon)?.sfSymbolName else { return nil }
        // Whole pixels: a picture measures its width from its height, and a fractional size would
        // round up a pixel wider than the slot's.
        let scale = side / max(glyph.width, glyph.height)
        let size = (width: max(1, (glyph.width * scale).rounded()), height: max(1, (glyph.height * scale).rounded()))
        let key = "\(name)@\(size.width)x\(size.height)"
        if fitted[key] == nil, let data = resized(glyph.data, width: size.width, height: size.height) {
            fitted[key] = data.withUnsafeBytes { buffer in
                playhouse_icon_svg_new(buffer.baseAddress, buffer.count, gtkWeight(.regular))
            }
        }
        guard let paintable = fitted[key], let picture = gtk_picture_new_for_paintable(paintable) else { return nil }
        gtk_picture_set_content_fit(OpaquePointer(picture), GTK_CONTENT_FIT_CONTAIN)
        gtk_widget_set_halign(picture, GTK_ALIGN_START)
        gtk_widget_set_valign(picture, GTK_ALIGN_CENTER)
        return picture
    }

    @MainActor private static var fitted: [String: OpaquePointer] = [:]

    /// `svg` with its root element's width and height replaced.
    private static func resized(_ svg: Data, width: Double, height: Double) -> Data? {
        guard var text = String(data: svg, encoding: .utf8), let root = text.range(of: "<svg"),
              let rootEnd = text.range(of: ">", range: root.upperBound..<text.endIndex) else { return nil }
        var tag = String(text[root.lowerBound..<rootEnd.upperBound])
        for (name, value) in [("width", width), ("height", height)] {
            guard let start = tag.range(of: " \(name)=\""),
                  let end = tag.range(of: "\"", range: start.upperBound..<tag.endIndex) else { return nil }
            tag.replaceSubrange(start.upperBound..<end.lowerBound, with: String(Int(value)))
        }
        text.replaceSubrange(root.lowerBound..<rootEnd.upperBound, with: tag)
        return Data(text.utf8)
    }

    /// The `GtkSvg` weight that gives a glyph SF Symbols' stroke at `weight`. GtkSvg draws the
    /// authored stroke (SF's regular) at 400 and thickens it more slowly than SF Symbols above
    /// that; these were measured against SF's `circle` stroke at each weight (scripts/linux/icons).
    package static func gtkWeight(_ weight: Font.Weight) -> Double {
        switch weight {
        case .ultraLight: 100
        case .thin: 170
        case .light: 300
        case .regular: 400
        case .medium: 650
        case .semibold: 850
        case .bold, .heavy, .black: 1000
        }
    }

    private static func load(_ url: URL) -> Glyph? {
        guard let data = FileManager.default.contents(atPath: url.path),
              let text = String(data: data.prefix(512), encoding: .utf8),
              let width = attribute("width", in: text), let height = attribute("height", in: text),
              width > 0, height > 0 else { return nil }
        return Glyph(width: width, height: height, data: data)
    }

    private static func attribute(_ name: String, in text: String) -> Double? {
        guard let root = text.range(of: "<svg"),
              let start = text.range(of: " \(name)=\"", range: root.upperBound..<text.endIndex),
              let end = text.range(of: "\"", range: start.upperBound..<text.endIndex) else { return nil }
        return Double(text[start.upperBound..<end.lowerBound])
    }
}

/// A bundled glyph drawn at its SF Symbol frame in `color`.
package struct PHGtkGlyph: GtkWidgetRepresentable {
    let icon: PHIcon
    let weight: Font.Weight
    let width: Int
    let height: Int
    let color: Gtk.Color

    package func makeGtkWidget(context: Context) -> Gtk.Picture {
        let picture = Gtk.Picture()
        gtk_picture_set_content_fit(picture.opaquePointer, GTK_CONTENT_FIT_FILL)
        picture.canShrink = true
        return picture
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Picture, context: Context) -> ViewSize {
        ViewSize(Double(width), Double(height))
    }

    package func updateGtkWidget(_ picture: Gtk.Picture, context: Context) {
        if let paintable = PHBundledIcons.paintable(icon, weight: weight), picture.paintable != paintable {
            picture.setPaintable(paintable)
        }
        gtk_widget_set_size_request(picture.widgetPointer, Int32(width), Int32(height))
        // GTK draws a symbolic paintable at the widget's CSS weight where it reads one.
        picture.css.set(properties: [
            .foregroundColor(color),
            CSSProperty(key: "-gtk-icon-weight", value: "\(Int(PHBundledIcons.gtkWeight(weight)))"),
        ])
    }
}
#endif
