#if os(Linux)
import Foundation
import PlayhouseCore
import SwiftCrossUI

// Rich text styling on Linux: the same attributed strings as macOS (see
// RichTextStyling.swift), with PlayhouseUI's Linux font and color types, which
// the GTK text views turn into Pango markup.

/// Inline `code` in conversation text: a tinted run on a rounded pill.
package enum InlineCodeStyle {
    package static let attribute = NSAttributedString.Key("PlayhouseInlineCode")
    package static let horizontalPadding: CGFloat = 4

    package static let textColor = PHPlatformColor(.adaptive(
        light: SwiftCrossUI.Color(red: 0.66, green: 0.22, blue: 0.11),
        dark: SwiftCrossUI.Color(red: 0.91, green: 0.79, blue: 0.56)
    ))
    package static let backgroundColor = PHPlatformColor(.adaptive(
        light: SwiftCrossUI.Color.black.opacity(0.06),
        dark: SwiftCrossUI.Color.white.opacity(0.09)
    ))

    package static func apply(to text: NSMutableAttributedString, range: NSRange) {
        guard range.length > 0 else { return }
        text.addAttributes([.foregroundColor: textColor, attribute: backgroundColor], range: range)
    }
}

/// Styles one `MarkdownBlock`'s inline Markdown (bold, italic, inline code, links).
package enum MarkdownInlineText {
    /// The displayed text, for table cells. Linux styles inline Markdown only in the native text views.
    package static func attributed(_ markdown: String) -> AttributedString {
        AttributedString(MarkdownInline(markdown).text)
    }

    private static let cache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 500
        return cache
    }()

    package static func nsAttributedString(_ markdown: String, baseFont: PHPlatformFont) -> NSAttributedString {
        let key = "\(baseFont.isMonospaced)|\(baseFont.pointSize)|\(markdown)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let inline = MarkdownInline(markdown)
        let result = NSMutableAttributedString(string: inline.text)
        for run in inline.runs {
            if run.style.contains(.code) {
                result.addAttribute(.font, value: PHPlatformFont.monospacedSystemFont(ofSize: baseFont.pointSize - 1), range: run.range)
                InlineCodeStyle.apply(to: result, range: run.range)
            } else if run.style.contains(.strong) || run.style.contains(.emphasized) {
                result.addAttribute(.font, value: baseFont.phAdding(bold: run.style.contains(.strong), italic: run.style.contains(.emphasized)), range: run.range)
            }
            if run.style.contains(.strikethrough) {
                result.addAttribute(.strikethroughStyle, value: PHUnderlineStyle.single.rawValue, range: run.range)
            }
            if let link = run.link {
                result.addAttribute(.link, value: link, range: run.range)
            }
        }
        cache.setObject(result, forKey: key)
        return result
    }
}
#endif

#if os(Linux)
/// The workspace palette, the same values as macOS's (MacInteractionShims.swift).
package enum WorkspaceTheme {
    package static let windowBackground = GTKAtomAppearance.color("window")
    package static let panelBackground = GTKAtomAppearance.color("panel")
    package static let inputBackground = GTKAtomAppearance.color("input")
    package static let conversationText = GTKAtomAppearance.color("text")
    package static let accent = GTKAtomAppearance.color("themeAccent")
}
#endif
