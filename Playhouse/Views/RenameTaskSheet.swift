import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct RenameTaskSheet: PHView {
    @PHEnvironment(\.dismiss) package var dismiss
    @PHState package var title: String

    private let dialogTitle: String
    private let actionTitle: String
    private let placeholder: String
    package let onSave: (String) -> Void

    package init(title: String, dialogTitle: String = "Rename task", actionTitle: String = "Save", placeholder: String = "Task title", onSave: @escaping (String) -> Void) {
        _title = PHState(wrappedValue: title)
        self.dialogTitle = dialogTitle
        self.actionTitle = actionTitle
        self.placeholder = placeholder
        self.onSave = onSave
    }

    package var normalizedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Composed only of plugin atoms (Plugins/Atoms).
    package var body: some PHView {
        AtomStack(props: StackProps(spacing: 16, align: "leading"), common: AtomCommon(width: 420, paddingX: 24, paddingY: 24)) {
            AtomText(props: TextProps(text: dialogTitle, size: 19, weight: "semibold", design: "rounded"))
            AtomTextField(
                props: TextFieldProps(text: title, placeholder: placeholder),
                common: AtomCommon(testID: "rename-task-title-field", fillWidth: true),
                onChange: { title = $0 }
            )
            AtomStack(props: StackProps(axis: "h")) {
                AtomSpacer()
                AtomButton(props: ButtonProps(style: "automatic", shortcut: "cancel"), common: AtomCommon(help: "Cancel"), action: { dismiss() }) {
                    AtomText(props: TextProps(text: "Cancel"))
                }
                AtomButton(
                    props: ButtonProps(style: "prominent", disabled: normalizedTitle.isEmpty),
                    common: AtomCommon(testID: "save-task-rename-button", help: actionTitle),
                    action: {
                        onSave(normalizedTitle)
                        dismiss()
                    }
                ) {
                    AtomText(props: TextProps(text: actionTitle))
                }
            }
        }
    }
}
