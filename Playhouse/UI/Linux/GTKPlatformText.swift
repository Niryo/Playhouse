#if os(Linux)
import Foundation
import SwiftCrossUI

// The platform font, color and paragraph types rich text carries in its
// attributes, Linux's counterparts of AppKit's. The GTK native text views turn
// an attributed string styled with them into Pango markup.

/// The base of the values rich text carries in its attributes: equal only to itself, as an
/// NSObject is. They aren't NSObjects because swift-corelibs Foundation traps (CFRunArrayReplace)
/// when it compares two different NSObject-subclass values of adjacent runs, as setting a font
/// beside a run with another font does; Hashable Swift values compare normally.
open class PHAttributeValue: Hashable, CustomStringConvertible, @unchecked Sendable {
    public init() {}

    /// Names the instance, as NSObject's description does (a cache key tells colors apart by it).
    open var description: String { "<\(type(of: self)): \(ObjectIdentifier(self))>" }

    public static func == (lhs: PHAttributeValue, rhs: PHAttributeValue) -> Bool { lhs === rhs }

    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A font: a size, a weight, and whether it is monospaced, bold or italic.
public final class PHPlatformFont: PHAttributeValue, @unchecked Sendable {
    public enum Weight: Sendable { case regular, medium, semibold, bold }

    public let pointSize: CGFloat
    public let weight: Weight
    public let isMonospaced: Bool
    public let isItalic: Bool

    public init(pointSize: CGFloat, weight: Weight = .regular, monospaced: Bool = false, italic: Bool = false) {
        self.pointSize = pointSize
        self.weight = weight
        isMonospaced = monospaced
        isItalic = italic
    }

    public static var systemFontSize: CGFloat { 13 }

    public static func systemFont(ofSize size: CGFloat, weight: Weight = .regular) -> PHPlatformFont {
        PHPlatformFont(pointSize: size, weight: weight)
    }

    public static func boldSystemFont(ofSize size: CGFloat) -> PHPlatformFont {
        PHPlatformFont(pointSize: size, weight: .bold)
    }

    public static func monospacedSystemFont(ofSize size: CGFloat, weight: Weight = .regular) -> PHPlatformFont {
        PHPlatformFont(pointSize: size, weight: weight, monospaced: true)
    }

    /// This font with bold and/or italic added.
    public func phAdding(bold: Bool, italic: Bool) -> PHPlatformFont {
        PHPlatformFont(pointSize: pointSize, weight: bold ? .bold : weight, monospaced: isMonospaced, italic: italic || isItalic)
    }

    public var isBold: Bool { weight == .bold || weight == .semibold }

    /// Pango's description of the font, for markup.
    public var pangoWeight: String {
        switch weight {
        case .regular: "normal"
        case .medium: "500"
        case .semibold: "600"
        case .bold: "bold"
        }
    }
}

/// A color with a light and a dark appearance, resolved when a native text view draws it.
public final class PHPlatformColor: PHAttributeValue, @unchecked Sendable {
    public let color: SwiftCrossUI.Color

    public init(_ color: SwiftCrossUI.Color) {
        self.color = color
    }

    public convenience init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(SwiftCrossUI.Color(red: Double(red), green: Double(green), blue: Double(blue), opacity: Double(alpha)))
    }

    public convenience init(white: CGFloat, alpha: CGFloat) {
        self.init(srgbRed: white, green: white, blue: white, alpha: alpha)
    }

    static func adaptive(light: Double, dark: Double) -> PHPlatformColor {
        let lightColor = SwiftCrossUI.Color(white: light)
        let darkColor = SwiftCrossUI.Color(white: dark)
        return PHPlatformColor(.adaptive(light: lightColor, dark: darkColor))
    }

    public func withAlphaComponent(_ alpha: CGFloat) -> PHPlatformColor {
        PHPlatformColor(color.opacity(Double(alpha)))
    }

    /// `#RRGGBBAA` in `environment`, as Pango markup takes it.
    @MainActor
    public func hex(in environment: EnvironmentValues) -> String {
        let value = color.resolve(in: environment)
        let channel = { (component: Float) in Int((min(1, max(0, component)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", channel(value.red), channel(value.green), channel(value.blue), channel(value.opacity))
    }

    public static let labelColor = adaptive(light: 0.10, dark: 0.92)
    public static let textColor = labelColor
    public static let secondaryLabelColor = adaptive(light: 0.38, dark: 0.58)
    public static let tertiaryLabelColor = adaptive(light: 0.58, dark: 0.45)
    public static let controlBackgroundColor = adaptive(light: 1, dark: 37.0 / 255)
    public static let controlAccentColor = PHPlatformColor(srgbRed: 0, green: 122.0 / 255, blue: 1, alpha: 1)
    public static let linkColor = controlAccentColor
    public static let white = PHPlatformColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    public static let black = PHPlatformColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    public static let clear = PHPlatformColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
    public static let systemOrange = PHPlatformColor(srgbRed: 1, green: 0.58, blue: 0, alpha: 1)
    public static let systemPurple = PHPlatformColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1)
    public static let systemBlue = controlAccentColor
}

extension SwiftCrossUI.Color {
    /// The SwiftCrossUI color of a platform color.
    public init(platformColor: PHPlatformColor) {
        self = platformColor.color
    }
}

public enum PHTextAlignmentValue: Sendable { case left, center, right, natural }

/// Paragraph layout in an attributed string, read by the GTK text views.
public class PHParagraphStyle: PHAttributeValue, @unchecked Sendable {
    public var lineSpacing: CGFloat = 0
    public var paragraphSpacing: CGFloat = 0
    public var paragraphSpacingBefore: CGFloat = 0
    public var headIndent: CGFloat = 0
    public var firstLineHeadIndent: CGFloat = 0
    public var tailIndent: CGFloat = 0
    public var alignment: PHTextAlignmentValue = .natural
    public var tabStops: [PHTextTab] = []
    public var defaultTabInterval: CGFloat = 0
    public var minimumLineHeight: CGFloat = 0
    public var maximumLineHeight: CGFloat = 0
    public var lineHeightMultiple: CGFloat = 0
    public static let `default` = PHParagraphStyle()
}

public final class PHMutableParagraphStyle: PHParagraphStyle, @unchecked Sendable {}

public final class PHTextTab: PHAttributeValue, @unchecked Sendable {
    public let alignment: PHTextAlignmentValue
    public let location: CGFloat

    public init(textAlignment alignment: PHTextAlignmentValue, location: CGFloat, options: [String: Any] = [:]) {
        self.alignment = alignment
        self.location = location
    }
}

/// A picture inline in rich text.
public final class PHTextAttachment: PHAttributeValue, @unchecked Sendable {
    public var image: PHPlatformImage?
    public var bounds = CGRect.zero
}

public struct PHUnderlineStyle: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let single = PHUnderlineStyle(rawValue: 0x01)
    public static let thick = PHUnderlineStyle(rawValue: 0x02)
    public static let double = PHUnderlineStyle(rawValue: 0x09)
    public static let patternDot = PHUnderlineStyle(rawValue: 0x0100)
    public static let patternDash = PHUnderlineStyle(rawValue: 0x0200)
}

extension NSAttributedString.Key {
    public static let font = NSAttributedString.Key("NSFont")
    public static let foregroundColor = NSAttributedString.Key("NSColor")
    public static let backgroundColor = NSAttributedString.Key("NSBackgroundColor")
    public static let paragraphStyle = NSAttributedString.Key("NSParagraphStyle")
    public static let link = NSAttributedString.Key("NSLink")
    public static let underlineStyle = NSAttributedString.Key("NSUnderline")
    public static let underlineColor = NSAttributedString.Key("NSUnderlineColor")
    public static let strikethroughStyle = NSAttributedString.Key("NSStrikethrough")
    public static let kern = NSAttributedString.Key("NSKern")
    public static let expansion = NSAttributedString.Key("NSExpansion")
    public static let baselineOffset = NSAttributedString.Key("NSBaselineOffset")
    public static let attachment = NSAttributedString.Key("NSAttachment")
    public static let toolTip = NSAttributedString.Key("NSToolTip")
}
#endif
