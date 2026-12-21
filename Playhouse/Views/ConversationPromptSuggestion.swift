import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The suggested next prompt (`PromptSuggestions`): a chip above the composer that sends the
/// suggestion in one click, shown while the conversation waits for the user's next message.
extension TaskConversationView {
    /// Shown between turns, whatever the composer holds; the next send clears it. An agent's
    /// window covering the conversation holds it back until the window closes: the composer
    /// is hidden from accessibility under the window, and a composer that grows while hidden
    /// keeps its earlier accessibility frame when shown again, one that covers the transcript.
    package var visiblePromptSuggestion: PromptSuggestion? {
        guard let promptSuggestion = composerDraft.promptSuggestion, !isReadOnly, !isResponding, !providerTurnIsActive,
              selectedSubagent == nil, userInputRequest == nil else { return nil }
        return promptSuggestion
    }

    @PHViewBuilder
    package var promptSuggestionChip: some PHView {
        if let suggestion = visiblePromptSuggestion {
            AtomButton(
                props: ButtonProps(style: "plain"),
                common: AtomCommon(
                    testID: "prompt-suggestion-chip", label: "Send suggested prompt: \(suggestion.text)",
                    help: "Send this as your next message"
                ),
                action: { sendPromptSuggestion(suggestion) }
            ) {
                AtomPanel(
                    props: PanelProps(fill: "accent", fillOpacity: 0.1, cornerRadius: 13, stroke: "accent", strokeOpacity: 0.25),
                    common: AtomCommon(padding: 0, paddingX: 12, paddingY: 7)
                ) {
                    AtomStack(props: StackProps(axis: "h", spacing: 7, group: true)) {
                        AtomIcon(props: IconProps(name: PHIcon.sparkles.name, size: 12, weight: "medium", color: "accent"))
                        AtomText(
                            props: TextProps(text: suggestion.text, size: 13, weight: "medium", color: "primary", lineLimit: 2),
                            common: AtomCommon(testID: "prompt-suggestion-text")
                        )
                        // Clicking anywhere on the chip sends it; the arrow says so.
                        AtomIcon(
                            props: IconProps(name: PHIcon.arrowUp.name, size: 11, weight: "bold", color: "accent"),
                            common: AtomCommon(testID: "prompt-suggestion-send-icon")
                        )
                    }
                }
            }
        }
    }

    /// Sends the suggestion as the user's message, through the composer's own send, and leaves
    /// whatever the user typed in the composer. The send clears the chip, and the daemon clears
    /// the stored suggestion as the turn starts.
    package func sendPromptSuggestion(_ suggestion: PromptSuggestion) {
        sendMessage(overrideText: suggestion.text)
    }
}
