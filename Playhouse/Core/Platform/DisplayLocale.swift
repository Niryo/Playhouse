import Foundation

extension Locale {
    /// The locale the app shows dates in. On macOS it is the user's (`autoupdatingCurrent`).
    /// Linux Foundation's current locale is always `en_001` whatever the environment says, so
    /// Linux reads the user's locale itself: the one `LC_ALL`, `LC_TIME` or `LANG` names, in
    /// POSIX's order, and US English, macOS's default, when that is unset, C or POSIX.
    package static var playhouseDisplay: Locale {
        #if os(Linux)
        linuxDisplay
        #else
        .autoupdatingCurrent
        #endif
    }

    #if os(Linux)
    private static let linuxDisplay = displayLocale(environment: ProcessInfo.processInfo.environment)
    #endif

    /// The display locale `environment`'s locale variables name (`de_DE.UTF-8@euro` is `de_DE`).
    package static func displayLocale(environment: [String: String]) -> Locale {
        let named = ["LC_ALL", "LC_TIME", "LANG"].lazy.compactMap { environment[$0] }.first { !$0.isEmpty }
        let identifier = named.map { name in
            String(name.prefix { $0 != "." && $0 != "@" })
        } ?? ""
        guard !identifier.isEmpty, identifier != "C", identifier != "POSIX" else {
            return Locale(identifier: "en_US")
        }
        return Locale(identifier: identifier)
    }
}

extension Date {
    /// The date in `Locale.playhouseDisplay`, as `formatted(date:time:)` shows it on macOS.
    package func playhouseFormatted(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle) -> String {
        formatted(Date.FormatStyle(date: date, time: time, locale: .playhouseDisplay))
    }

    /// The date in `style`, in `Locale.playhouseDisplay`.
    package func playhouseFormatted(_ style: Date.FormatStyle) -> String {
        formatted(style.locale(.playhouseDisplay))
    }
}
