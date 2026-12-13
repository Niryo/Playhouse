#if os(Linux)
import SwiftCrossUI

package enum GTKAtomAppearance {
    package static func color(_ name: String?) -> Color {
        switch name {
        case "window": .adaptive(light: .white, dark: Color(white: 30.0 / 255))
        case "panel", "control": .adaptive(light: .white, dark: Color(red: 37.0 / 255, green: 37.0 / 255, blue: 38.0 / 255))
        case "input": .adaptive(light: .white, dark: Color(white: 0x3C / 255.0))
        case "text": .adaptive(light: Color(white: 0.10), dark: Color(white: 197.0 / 255))
        case "secondary": .adaptive(light: Color(white: 0.38), dark: Color(white: 0.58))
        case "tertiary": .adaptive(light: Color(white: 0.58), dark: Color(white: 0.45))
        // AppKit fills with `controlAccentColor` in a window (SwiftUI's windowless renderer uses
        // a lighter blue).
        case "accent", "blue": controlAccent
        case "themeAccent": Color(red: 0, green: 122.0 / 255, blue: 204.0 / 255)
        case "red": .red
        case "green": .green
        case "orange": .orange
        case "yellow": .yellow
        case "purple": Color(red: 0.64, green: 0.44, blue: 0.97)
        case "gray": .gray
        case "black": .black
        case "white": .white
        case "clear": .clear
        case let name? where name.hasPrefix("#") && name.count == 7:
            Self.rgb(name) ?? Self.labelColor
        default: Self.labelColor
        }
    }

    /// AppKit's effective text colors on the light and dark Catalog canvas.
    package static func contentColor(_ name: String?) -> Color {
        switch name {
        case "text": .adaptive(light: Color(white: 39.0 / 255), dark: Color(white: 197.0 / 255))
        case "primary", nil: .adaptive(light: Color(white: 39.0 / 255), dark: Color(white: 220.0 / 255))
        case "secondary": .adaptive(light: Color(white: 128.0 / 255), dark: Color(white: 151.0 / 255))
        case "tertiary": .adaptive(light: Color(white: 179.0 / 255), dark: Color(white: 101.0 / 255))
        case "accent", "blue": controlAccent
        default: color(name)
        }
    }

    /// AppKit's `controlAccentColor` for the default (blue) accent: the color of a control's
    /// selected state in a window with no `tint`.
    package static let controlAccent = Color.adaptive(light: Color(red: 0, green: 122.0 / 255, blue: 1),
                                                      dark: Color(red: 10.0 / 255, green: 132.0 / 255, blue: 1))

    private static let labelColor = Color.adaptive(light: Color(white: 0.10), dark: Color(white: 0.92))

    private static func rgb(_ hex: String) -> Color? {
        guard let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
#endif
