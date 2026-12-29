import Foundation

// Pure-logic checks of a schedule's run time as the board words it
// (Playhouse/Core/Board/ScheduleFormatting.swift), compiled with it and run by
// scripts/test-e2e.sh before the bridge suite. They run under a 12-hour locale,
// where the evening run once read as a morning one ("05:15" for 17:15).

@main
struct ScheduleFormattingTests {
    static var failures: [String] = []
    static var checks = 0

    static func expect(_ actual: String, _ expected: String, _ message: String) {
        checks += 1
        if actual != expected { failures.append("\(message): expected \(expected), got \(actual)") }
    }

    static func main() {
        UserDefaults.standard.setVolatileDomain(["AppleLocale": "en_US", "AppleICUForce24HourTime": false], forName: UserDefaults.argumentDomain)
        let sample = Date(timeIntervalSince1970: 1_797_000_000).formatted(.dateTime.hour().minute())
        if !(sample.contains("AM") || sample.contains("PM")) { failures.append("The checks need a 12-hour locale, but it formats \(sample)") }

        let calendar = Calendar.current
        func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let now = date(29, 10, 0)
        func text(_ date: Date) -> String { ScheduleFormatting.relativeTime(date, now: now, calendar: calendar) }

        expect(text(date(29, 17, 15)), "Today 17:15", "an evening run today keeps its 24-hour time")
        expect(text(date(30, 9, 0)), "Tomorrow 09:00", "a morning run pads its hour")
        expect(text(date(30, 0, 5)), "Tomorrow 00:05", "midnight is hour 00, not 12")
        expect(text(date(29, 12, 30)), "Today 12:30", "noon stays 12")
        expect(text(date(32, 17, 15)), "Fri, Jan 1, 17:15", "a later run names its day in the display locale")

        if failures.isEmpty {
            print("Schedule formatting checks passed: \(checks)")
        } else {
            failures.forEach { print("FAIL \($0)") }
            exit(1)
        }
    }
}
