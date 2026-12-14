import Foundation
import XCTest
@testable import PlayhouseCore

/// A running card's clock text, and the next moment it reads differently: the card's timeline
/// wakes only then, so a wrong date leaves the label stale or wakes it for nothing.
final class WorkingDurationTests: XCTestCase {
    func testShortDurationSteps() {
        XCTAssertEqual(WorkingDuration.short(0), "0s")
        XCTAssertEqual(WorkingDuration.short(59.9), "59s")
        XCTAssertEqual(WorkingDuration.short(60), "1m")
        XCTAssertEqual(WorkingDuration.short(3_599), "59m")
        XCTAssertEqual(WorkingDuration.short(3_600), "1h")
        XCTAssertEqual(WorkingDuration.short(3_660), "1h 1m")
        XCTAssertEqual(WorkingDuration.short(86_400), "1d")
        XCTAssertEqual(WorkingDuration.short(90_000), "1d 1h")
    }

    func testNextChangeIsTheFirstMomentTheTextDiffers() {
        let start = 1_000_000.0
        for elapsed in [0.0, 0.4, 12.5, 58.9, 59.5, 60.0, 61.0, 125.3, 3_599.0, 3_600.0, 7_259.9, 86_399.5, 86_400.0, 90_123.0] {
            let date = Date(timeIntervalSince1970: start + elapsed)
            let next = WorkingDuration.nextChange(after: date, workingSince: start, workedSeconds: 0)
            let text = WorkingDuration.short(elapsed)
            XCTAssertGreaterThan(next, date, "after \(elapsed)s")
            XCTAssertNotEqual(WorkingDuration.short(next.timeIntervalSince1970 - start), text, "the text changes at the date given after \(elapsed)s")
            // Just before it, the text is still the same: no change is skipped.
            XCTAssertEqual(WorkingDuration.short(next.timeIntervalSince1970 - start - 0.01), text, "nothing changes before the date given after \(elapsed)s")
        }
    }

    func testStepsGrowPastAMinuteAndADay() {
        let start = 0.0
        func wait(_ elapsed: Double) -> Double {
            WorkingDuration.nextChange(after: Date(timeIntervalSince1970: start + elapsed), workingSince: start, workedSeconds: 0)
                .timeIntervalSince1970 - (start + elapsed)
        }
        XCTAssertEqual(wait(10), 1, accuracy: 0.01, "each second under a minute")
        XCTAssertEqual(wait(60), 60, accuracy: 0.01, "each minute past the first")
        XCTAssertEqual(wait(3_630), 30, accuracy: 0.01, "on the minute")
        XCTAssertEqual(wait(86_400), 3_600, accuracy: 0.01, "each hour past a day")
    }

    func testTotalChangesCountToo() {
        // 30 s into this run after 50 s of earlier runs: the total ("1m 20s" reads "1m") changes
        // at 60 s total only when the run's own seconds don't change first.
        let start = 0.0
        let date = Date(timeIntervalSince1970: start + 30)
        let next = WorkingDuration.nextChange(after: date, workingSince: start, workedSeconds: 50)
        XCTAssertEqual(next.timeIntervalSince1970 - date.timeIntervalSince1970, 1, accuracy: 0.01, "the run's own seconds tick first")
        // 90 s into this run after 50.5 s: the run reads "1m" until 120 s, the total "2m" until 180 s total (129.5 s run).
        let later = Date(timeIntervalSince1970: start + 90)
        let total = WorkingDuration.nextChange(after: later, workingSince: start, workedSeconds: 50.5)
        XCTAssertEqual(total.timeIntervalSince1970 - start, 120, accuracy: 0.01, "whichever of the two changes first")
        let afterRun = WorkingDuration.nextChange(after: Date(timeIntervalSince1970: start + 125), workingSince: start, workedSeconds: 50.5)
        XCTAssertEqual(afterRun.timeIntervalSince1970 - start, 129.5, accuracy: 0.01, "the total's minute when it comes first")
    }

    func testNoStartNeverChanges() {
        XCTAssertEqual(WorkingDuration.nextChange(after: Date(), workingSince: nil, workedSeconds: 40), .distantFuture)
    }
}
