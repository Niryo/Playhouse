#if os(Linux)
import CGtkPlayhouse
import Foundation
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

/// The fonts the GTK app draws its text in, bundled with it (`Resources/LinuxFonts`, staged as
/// `Assets/Fonts` beside the executables) so text has macOS's widths and weights on every desktop:
/// Inter for the system font, with SF Pro's size-dependent tracking, and JetBrains Mono, which
/// has SF Mono's advance, for the monospaced one. They are loaded for this process only.
package enum PHBundledFonts {
    /// The families and tracking in `metrics.json` beside the fonts, which the GTK tests'
    /// own text measurements read too.
    package struct Metrics: Decodable, Sendable {
        package var systemFamily: String
        package var monospacedFamily: String
        /// Regular weight's tracking in ems by point size, as [size, ems] pairs in size order;
        /// linear between them. SF Pro tracks small text looser and large text tighter (its
        /// `trak` table); the values were fitted to Core Text's SF Pro widths of UI strings.
        package var regularTracking: [[Double]]
        /// The ems each weight adds to regular's tracking.
        package var weightTracking: [String: Double]

        /// The tracking, in pixels per character, that brings the system family's advances to
        /// SF Pro's at `size` and `weight`. The GTK tests' `appTextLayout` computes it the same
        /// way in Python; change both together.
        package func tracking(size: Double, weight: Font.Weight) -> Double {
            let key = switch weight {
            case .medium: "medium"
            case .semibold: "semibold"
            case .bold, .heavy, .black: "bold"
            default: "regular"
            }
            return (regularEms(size) + (weightTracking[key] ?? 0)) * size
        }

        private func regularEms(_ size: Double) -> Double {
            let table = regularTracking
            guard let first = table.first, let last = table.last else { return 0 }
            guard size > first[0] else { return first[1] }
            for (lower, upper) in zip(table, table.dropFirst()) where size <= upper[0] {
                return lower[1] + (upper[1] - lower[1]) * (size - lower[0]) / (upper[0] - lower[0])
            }
            return last[1]
        }
    }

    /// Loads the fonts and makes them GTK's system and monospaced fonts. Call it before the app's
    /// main loop starts. Without the staged fonts GTK keeps the desktop's.
    @MainActor
    package static func install() {
        guard let executable = PlayhouseAppIdentity.siblingExecutable("playhouse") else { return }
        let directory = executable.deletingLastPathComponent().appendingPathComponent("Assets/Fonts", isDirectory: true)
        guard let data = FileManager.default.contents(atPath: directory.appendingPathComponent("metrics.json").path),
              let metrics = try? JSONDecoder().decode(Metrics.self, from: data),
              !metrics.regularTracking.isEmpty, metrics.regularTracking.allSatisfy({ $0.count == 2 }),
              playhouse_add_app_fonts(directory.path, metrics.monospacedFamily) != 0 else {
            PlayhouseDiagnostics.record("fonts.bundled.missing", fields: ["directory": directory.path])
            return
        }
        GtkBackend.systemFontFamily = metrics.systemFamily
        GtkBackend.systemFontTracking = { size, weight in metrics.tracking(size: size, weight: weight) }
    }

    /// Pango markup attributes for a run in `font` at `pointsPerPixel`: the monospaced family for
    /// a monospaced font, and otherwise the system family and its tracking, as GTK's labels get.
    package static func markupAttributes(_ font: PHPlatformFont, pointsPerPixel: Double) -> [String] {
        if font.isMonospaced { return ["font_family=\"monospace\"", "letter_spacing=\"0\""] }
        guard let family = GtkBackend.systemFontFamily, let tracking = GtkBackend.systemFontTracking else { return [] }
        let weight: Font.Weight = switch font.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        let spacing = Int((tracking(font.pointSize, weight) * pointsPerPixel * 1024).rounded())
        return ["font_family=\"\(family)\"", "letter_spacing=\"\(spacing)\""]
    }
}
#endif
