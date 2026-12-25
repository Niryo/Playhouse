import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The suggested next prompt (`PromptSuggestions`): a chip above the composer that sends the
/// suggestion in one click, shown while the conversation waits for the user's next message.
extension TaskConversationView {
    package var waitingReplyTurnID: String? {
        conversationRuntime.snapshot.waitingReplyTurns?[task.id.uuidString]
    }

    /// Shown after an answer, whatever the composer holds; the next send clears it. An agent's
    /// window covering the conversation holds it back until the window closes: the composer
    /// is hidden from accessibility under the window, and a composer that grows while hidden
    /// keeps its earlier accessibility frame when shown again, one that covers the transcript.
    package var visiblePromptSuggestion: PromptSuggestion? {
        guard let promptSuggestion = composerDraft.promptSuggestion, !isReadOnly,
              selectedSubagent == nil, userInputRequest == nil else { return nil }
        if let waitingReplyTurnID {
            guard promptSuggestion.turnID == waitingReplyTurnID else { return nil }
        } else if isResponding || providerTurnIsActive {
            return nil
        }
        return promptSuggestion
    }

    @PHViewBuilder
    package var promptSuggestionChip: some PHView {
        if let suggestion = visiblePromptSuggestion {
            let waitingTurn = waitingReplyTurnID
            AtomButton(
                props: ButtonProps(style: "plain"),
                common: AtomCommon(
                    testID: "prompt-suggestion-chip", label: "Send suggested prompt: \(suggestion.text)",
                    help: "Send this as your next message"
                ),
                action: { sendPromptSuggestion(suggestion, waitingTurn: waitingTurn) }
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
    package func sendPromptSuggestion(_ suggestion: PromptSuggestion, waitingTurn: String?) {
        guard let waitingTurn else {
            sendMessage(overrideText: suggestion.text)
            return
        }
        let taskID = task.id
        composerDraft.promptSuggestion = nil
        Task { @MainActor in
            do {
                try await conversationManager.sendWaitingReply(taskID: taskID, turnID: waitingTurn)
                if task.id == taskID { refreshQueuedMessages() }
            } catch {
                guard task.id == taskID else { return }
                errorMessage = error.localizedDescription
                refreshPromptSuggestion()
            }
        }
    }
}
