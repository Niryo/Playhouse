#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

/// A compact GTK field that uses the DatePicker atom's controlled interval.
package struct AtomDatePicker: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: DatePickerProps
    package var common: AtomCommon
    package let onValidityChange: (Bool) -> Void
    package let onChange: (Double) -> Void
    @PHState private var input: String?

    package init(props: DatePickerProps, common: AtomCommon = AtomCommon(),
                 onValidityChange: @escaping (Bool) -> Void = { _ in }, onChange: @escaping (Double) -> Void) {
        self.props = props
        self.common = common
        self.onValidityChange = onValidityChange
        self.onChange = onChange
    }

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.datePicker)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        let formatter = dateFormatter
        let current = Date(timeIntervalSince1970: props.date)
        AtomTextField(
            props: TextFieldProps(text: input ?? formatter.string(from: current), placeholder: placeholder),
            common: fieldCommon,
            onChange: { value in
                input = value
                let date = acceptedDate(value, replacing: current)
                onValidityChange(date != nil)
                if let date, date.timeIntervalSince1970 != props.date {
                    PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID,
                                        state: ["kind": "date_picker"]).activate(source: "date_edit") {
                        onChange(date.timeIntervalSince1970)
                    }
                }
            },
            onSubmit: {
                if let input, acceptedDate(input, replacing: current) != nil {
                    self.input = nil
                }
            },
            onArrow: { direction in
                let amount = direction == "up" ? 1 : -1
                let component: Calendar.Component = props.components == "date" ? .day : .minute
                if let date = calendar.date(byAdding: component, value: amount, to: current),
                   date.timeIntervalSince1970 >= (props.min ?? -.infinity) {
                    input = nil
                    onValidityChange(true)
                    onChange(date.timeIntervalSince1970)
                }
            }
        )
        .phDatePickerEntryAppearance()
        .onChange(of: props.date) {
            if let input, acceptedDate(input, replacing: current)?.timeIntervalSince1970 != props.date {
                self.input = nil
                onValidityChange(true)
            }
        }
    }

    private var fieldCommon: AtomCommon {
        var field = common
        if field.width == nil {
            switch props.components {
            case "date": field.width = 92
            case "time": field.width = 64
            default: field.width = 144
            }
        }
        return field
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    private var placeholder: String {
        switch props.components {
        case "date": "YYYY-MM-DD"
        case "time": "HH:MM"
        default: "YYYY-MM-DD HH:MM"
        }
    }

    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        switch props.components {
        case "date": formatter.dateFormat = "yyyy-MM-dd"
        case "time": formatter.dateFormat = "HH:mm"
        default: formatter.dateFormat = "yyyy-MM-dd HH:mm"
        }
        return formatter
    }

    private func acceptedDate(_ value: String, replacing current: Date) -> Date? {
        let formatter = dateFormatter
        guard let typed = formatter.date(from: value), formatter.string(from: typed) == value else { return nil }
        let time = calendar.dateComponents([.hour, .minute], from: props.components == "date" ? current : typed)
        let day = props.components == "time" ? current : typed
        guard let hour = time.hour, let minute = time.minute,
              let combined = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                           matchingPolicy: .strict, direction: .forward),
              calendar.isDate(combined, inSameDayAs: day),
              combined.timeIntervalSince1970 >= (props.min ?? -.infinity) else { return nil }
        return combined
    }
}
#endif
