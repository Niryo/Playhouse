#if os(Linux)
import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct LinuxComposerSchedulePicker: PHView {
    @PHBinding var selection: ComposerSchedule
    @PHState private var dateIsValid = true
    let taskTitle: String
    let allowsRecurring: Bool
    let canRemove: Bool
    let remove: () -> Void
    let confirm: () -> Void

    package var body: some PHView {
        let validation = dateIsValid ? selection.validationMessage() : "Enter a valid date and time."
        return AtomStack(props: StackProps(spacing: 12, align: "leading"),
                         common: AtomCommon(testID: "schedule-hint", width: 300, padding: 14)) {
            if allowsRecurring {
                AtomMenu(props: MenuProps(text: selection.kind == .once ? "Once" : "Recurring", items: [[
                    .init(id: "once", title: "Once", testID: "schedule-kind-once"),
                    .init(id: "recurring", title: "Recurring", testID: "schedule-kind-recurring"),
                ]]), common: AtomCommon(testID: "schedule-kind-picker", label: "Schedule"), onMenu: {
                    if let kind = TaskScheduleKind(rawValue: $0), kind != selection.kind {
                        dateIsValid = true
                        selection.select(kind, taskTitle: taskTitle)
                    }
                })
            } else {
                AtomText(props: TextProps(text: "One-time message", size: 12, weight: "medium"),
                         common: AtomCommon(testID: "schedule-one-time-only"))
            }
            if selection.kind == .recurring && allowsRecurring {
                recurringFields
            } else {
                AtomDatePicker(
                    props: DatePickerProps(date: selection.fireAt.timeIntervalSince1970, min: Date.now.timeIntervalSince1970),
                    common: AtomCommon(testID: "schedule-date-picker", label: "Run at", fillWidth: true),
                    onValidityChange: { dateIsValid = $0 },
                    onChange: { selection.fireAt = Date(timeIntervalSince1970: $0) }
                )
            }
            AtomText(props: TextProps(text: validation ?? selection.summary(), size: 11,
                                      color: validation == nil ? "secondary" : "red"),
                     common: AtomCommon(testID: "schedule-summary"))
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(fillWidth: true)) {
                if canRemove {
                    AtomButton(props: ButtonProps(style: "automatic"),
                               common: AtomCommon(testID: "schedule-remove-button",
                                                  help: allowsRecurring ? "Stop scheduling; Send runs the task now"
                                                      : "Cancel the scheduled message; it stays in the composer"),
                               action: remove) {
                        AtomText(props: TextProps(text: "Remove"))
                    }
                }
                AtomSpacer()
                AtomButton(props: ButtonProps(style: "prominent", disabled: validation != nil),
                           common: AtomCommon(testID: "schedule-done-button"), action: confirm) {
                    AtomText(props: TextProps(text: "Done"))
                }
            }
        }
    }

    private var recurringFields: some PHView {
        AtomStack(props: StackProps(spacing: 8, align: "leading")) {
            AtomTextField(props: TextFieldProps(text: selection.title, placeholder: "Title", autoFocus: true),
                          common: AtomCommon(testID: "schedule-title-field", fillWidth: true),
                          onChange: { selection.title = $0 })
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomMenu(props: MenuProps(text: selection.preset.label, items: [
                    TaskRecurrence.Preset.allCases.map { .init(id: $0.rawValue, title: $0.label) }
                ]), common: AtomCommon(testID: "schedule-repeat-picker", label: "Repeat"), onMenu: {
                    if let preset = TaskRecurrence.Preset(rawValue: $0), preset != selection.preset {
                        dateIsValid = true
                        selection.preset = preset
                    }
                })
                if selection.preset == .weekly {
                    let days = Calendar.current.weekdaySymbols
                    AtomMenu(props: MenuProps(text: days[selection.weekday - 1], items: [
                        days.enumerated().map { .init(id: String($0.offset + 1), title: $0.element) }
                    ]), common: AtomCommon(testID: "schedule-weekday-picker", label: "Day"), onMenu: {
                        if let day = Int($0), (1...7).contains(day) { selection.weekday = day }
                    })
                }
                if selection.preset == .hourly {
                    AtomMenu(props: MenuProps(text: String(format: ":%02d", selection.minute), items: [
                        [0, 15, 30, 45].map { .init(id: String($0), title: String(format: ":%02d", $0)) }
                    ]), common: AtomCommon(testID: "schedule-minute-picker", label: "Minute"), onMenu: {
                        if let minute = Int($0) { selection.minute = minute }
                    })
                } else {
                    AtomDatePicker(props: DatePickerProps(date: selection.time.timeIntervalSince1970, components: "time"),
                                   common: AtomCommon(testID: "schedule-time-picker", label: "Time"),
                                   onValidityChange: { dateIsValid = $0 },
                                   onChange: { selection.time = Date(timeIntervalSince1970: $0) })
                }
            }
        }
    }
}
#endif
