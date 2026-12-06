import PlayhouseAtoms
import PlayhouseUI
import SwiftUI

/// The AppKit text views and controls behind the `PHNative…` stand-ins that atoms draw: the
/// composer, selectable and code text, the skill editor and the effort slider. `MacNativeViews`
/// adopts them, and so does the atom snapshot tool, which compiles these files without the app.
@MainActor
protocol MacTextNativeViews: NativeViewFactory {}

extension MacTextNativeViews {
    func chatEditor(_ editor: PHNativeChatEditor) -> AnyView {
        AnyView(NativeChatEditor(
            text: editor.$text, height: editor.$height, isFocused: editor.$isFocused, focusRequest: editor.focusRequest,
            isEnabled: editor.isEnabled, autofocusOnAppear: editor.autofocusOnAppear, accessibilityHelp: editor.accessibilityHelp,
            inputTestID: editor.inputTestID, inputLabel: editor.inputLabel, onSubmit: editor.onSubmit,
            onSteerSubmit: editor.onSteerSubmit, onPasteImage: editor.onPasteImage, onCancel: editor.onCancel,
            onSelectionChange: editor.onSelectionChange, mentions: editor.mentions
        ))
    }

    func effortSlider(_ slider: PHNativeEffortSlider) -> AnyView {
        AnyView(EffortAccessibilitySlider(selection: slider.$selection, choices: slider.choices))
    }

    func selectableText(_ text: PHNativeSelectableText) -> AnyView {
        AnyView(SelectableAnnotationText(
            text: text.text, highlightedRanges: text.highlightedRanges, mentionRanges: text.mentionRanges,
            chatRanges: text.chatRanges, onHighlightClick: text.onHighlightClick, responseAnnotations: text.responseAnnotations,
            responseCommentSourcePrefix: text.responseCommentSourcePrefix, isAssistantText: text.isAssistantText,
            textColor: text.textColor, onSelection: text.onSelection, formattedText: text.formattedText, font: text.font,
            wholeMessageText: text.wholeMessageText, accessibilityBlocks: text.accessibilityBlocks,
            allowsSelection: text.allowsSelection, restrictsLinks: text.restrictsLinks, blocksAreText: text.blocksAreText,
            accessibilityIdentifier: text.accessibilityIdentifier
        ))
    }

    func codeBlockText(_ text: PHNativeCodeBlockText) -> AnyView {
        AnyView(CodeBlockTextView(attributedText: text.attributedText))
    }

    func textEditor(_ editor: PHNativeTextEditor) -> AnyView {
        AnyView(SkillTextEditor(text: editor.$text, identifier: editor.identifier, isEditable: editor.isEditable))
    }
}
