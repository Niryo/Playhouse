import Foundation
import XCTest
@testable import PlayhouseCore

/// Linux reads the display locale from the environment, as Foundation there doesn't.
final class DisplayLocaleTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_797_000_000)
    private let utc = TimeZone(identifier: "UTC")!

    private func medium(_ environment: [String: String]) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
                                        locale: Locale.displayLocale(environment: environment), timeZone: utc))
    }

    func testUnsetOrPOSIXLocaleShowsUSMediumDates() {
        XCTAssertEqual(medium([:]), "Dec 11, 2026")
        XCTAssertEqual(medium(["LANG": ""]), "Dec 11, 2026")
        XCTAssertEqual(medium(["LANG": "C.UTF-8"]), "Dec 11, 2026")
        XCTAssertEqual(medium(["LC_ALL": "POSIX"]), "Dec 11, 2026")
    }

    func testUserLocaleWinsInPOSIXOrder() {
        XCTAssertEqual(Locale.displayLocale(environment: ["LANG": "de_DE.UTF-8@euro"]).identifier, "de_DE")
        XCTAssertEqual(medium(["LANG": "en_GB.UTF-8"]), "11 Dec 2026")
        XCTAssertEqual(Locale.displayLocale(environment: ["LANG": "de_DE.UTF-8", "LC_TIME": "fr_FR.UTF-8"]).identifier, "fr_FR")
        XCTAssertEqual(Locale.displayLocale(environment: ["LC_TIME": "fr_FR.UTF-8", "LC_ALL": "en_US.UTF-8"]).identifier, "en_US")
    }

    func testMacOSKeepsTheUsersLocale() {
        #if os(macOS)
        XCTAssertEqual(Locale.playhouseDisplay, .autoupdatingCurrent)
        XCTAssertEqual(date.playhouseFormatted(date: .abbreviated, time: .omitted),
                       date.formatted(date: .abbreviated, time: .omitted))
        #endif
    }
}
