#if os(Linux)
import SwiftCrossUI

package enum GTKAtomAppearance {
    package static func color(_ name: String?) -> Color {
        switch name {
        case "window": .adaptive(light: Color(white: 0.93), dark: Color(white: 30.0 / 255))
        case "panel", "control": .adaptive(light: .white, dark: Color(red: 37.0 / 255, green: 37.0 / 255, blue: 38.0 / 255))
        case "input": .adaptive(light: .white, dark: Color(white: 0x3C / 255.0))
        case "text": .adaptive(light: Color(white: 0.10), dark: Color(white: 197.0 / 255))
        case "secondary": .adaptive(light: Color(white: 0.38), dark: Color(white: 0.58))
        case "tertiary": .adaptive(light: Color(white: 0.58), dark: Color(white: 0.45))
        case "accent": .blue
        case "themeAccent": Color(red: 0, green: 122.0 / 255, blue: 204.0 / 255)
        case "red": .red
        case "green": .green
        case "orange": .orange
        case "yellow": .yellow
        case "blue": .blue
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

    private static let labelColor = Color.adaptive(light: Color(white: 0.10), dark: Color(white: 0.92))

    private static func rgb(_ hex: String) -> Color? {
        guard let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
#endif
