import Foundation

package enum ScheduleFormatting {
    /// "Today 15:00", "Tomorrow 09:00", or "Mon, Nov 9, 09:00": the day in the display locale and
    /// the time on the 24-hour clock whatever the locale, as `TaskRecurrence.summary` beside it
    /// shows ("Fridays at 17:15").
    package static func relativeTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow \(time)"
        }
        return "\(date.playhouseFormatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))), \(time)"
    }
}
