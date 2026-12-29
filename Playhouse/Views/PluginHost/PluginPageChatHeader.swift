import PlayhouseCore
import PlayhouseAtoms
import PlayhouseUI

/// The header the app draws over the native chat beside a plugin page (`Playhouse.ui.showChat`).
/// It reads the task's title itself, so a rename redraws only this row.
struct PluginPageChatHeader: PHView {
    /// The task the pane shows; nil for the main chat.
    let task: BoardTask?
    let onShowMainChat: () -> Void
    let onExpand: () -> Void
    let onClose: () -> Void

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0), common: AtomCommon(fillWidth: true)) {
            AtomStack(props: StackProps(axis: "h", spacing: 10), common: AtomCommon(fillWidth: true, paddingX: 14, paddingY: 9)) {
                if task != nil {
                    AtomButton(
                        props: ButtonProps(style: "bordered"),
                        common: AtomCommon(testID: "plugin-page-chat-main", label: "Main chat", help: "Return to the main chat"),
                        action: onShowMainChat
                    ) {
                        AtomText(props: TextProps(text: "← Main chat", size: 12, lineLimit: 1))
                    }
                }
                AtomText(
                    props: TextProps(text: task?.title ?? "Main chat", size: 13, weight: "semibold", lineLimit: 1, truncation: "tail"),
                    common: AtomCommon(testID: "plugin-page-chat-title", help: task?.title ?? "Main chat")
                )
                AtomSpacer(props: SpacerProps(minLength: 0))
                if task != nil {
                    AtomButton(
                        props: ButtonProps(style: "bordered"),
                        common: AtomCommon(testID: "plugin-page-chat-expand", label: "Expand", help: "Open the full task"),
                        action: onExpand
                    ) {
                        AtomText(props: TextProps(text: "Expand", size: 12, lineLimit: 1))
                    }
                }
                AtomButton(
                    common: AtomCommon(testID: "plugin-page-chat-close", label: "Close chat", help: "Hide the chat", width: 26, height: 26),
                    action: onClose
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.xmark.name, size: 11, weight: "semibold"))
                }
            }
            AtomDivider()
        }
    }
}
