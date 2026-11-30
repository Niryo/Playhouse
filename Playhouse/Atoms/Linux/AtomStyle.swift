#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

/// The colors a prop may name, as the Linux atoms draw them (see the macOS `AtomColor`).
package enum AtomColor {
    package static func style(_ name: String?, opacity: Double? = nil) -> PHAnyShapeStyle? {
        guard let name else { return nil }
        let color = PHColor.atom(name)
        return PHAnyShapeStyle(opacity.map { color.opacity($0) } ?? color)
    }

    /// A color name as the native text views draw it.
    package static func nsColor(_ name: String?) -> PHPlatformColor? {
        switch name {
        case nil: return nil
        case "primary": return .labelColor
        case "secondary": return .secondaryLabelColor
        case "tertiary": return .tertiaryLabelColor
        default: return PHPlatformColor(PHColor.atom(name))
        }
    }
}

package enum AtomAlignment {
    package static func alignment(_ name: String?) -> PHAlignment? {
        PHAlignment(atomName: name)
    }
}

package enum AtomFont {
    package static func font(size: Double?, weight: String?, design: String? = nil, monospacedDigits: Bool = false, textStyle: String? = nil) -> PHFont? {
        guard size != nil || weight != nil || design != nil || textStyle != nil else { return nil }
        var font = PHFont.system(size: size ?? 13, weight: self.weight(weight))
        if design == "monospaced" { font = font.monospaced() }
        return font
    }

    private static func weight(_ name: String?) -> PHFont.Weight {
        switch name {
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: .regular
        }
    }
}

package struct Applied<Modified: PHView>: PHViewModifier {
    package let when: Bool
    package let transform: (PHAnyView) -> Modified

    package init(when: Bool, _ transform: @escaping (PHAnyView) -> Modified) {
        self.when = when
        self.transform = transform
    }

    package func body(content: Content) -> some PHView {
        if when { transform(PHAnyView(content)) } else { content }
    }
}

extension PHView {
    @PHViewBuilder
    package func atomForeground(_ color: String?) -> some PHView {
        if let style = AtomColor.style(color) { foregroundStyle(style) } else { self }
    }

    @PHViewBuilder
    package func atomFont(_ font: PHFont?) -> some PHView {
        if let font { self.font(font) } else { self }
    }
}
#endif

#if os(Linux)
extension AtomColor {
    /// `color` as the #RRGGBB a prop carries: its light appearance's components.
    package static func hex(_ color: PHColor) -> String {
        let (red, green, blue) = rgb(color) ?? (0.5, 0.5, 0.5)
        let channel = { (value: Double) in Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(red), channel(green), channel(blue))
    }

    /// Reads an RGB color's components, or an adaptive color's light ones.
    private static func rgb(_ value: Any) -> (Double, Double, Double)? {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .enum, let payload = mirror.children.first {
            let components = Mirror(reflecting: payload.value).children.compactMap { $0.value as? Double }
            if components.count == 3 { return (components[0], components[1], components[2]) }
            if let light = Mirror(reflecting: payload.value).children.first?.value { return rgb(light) }
        }
        for child in mirror.children where child.label == "representation" {
            return rgb(child.value)
        }
        return nil
    }
}
#endif
