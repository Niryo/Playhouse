import Foundation

/// The text the transcript shows for a message: an assistant reply without its plan tags, a user
/// message without the comment envelope Playhouse sends with it, and an automatic message's text
/// with its sender. The native views and the daemon's history presentation (which the Electron
/// transcript reads) both use these, so every window shows a message the same way.
package enum ConversationDisplayText {
    package static func assistant(_ text: String) -> String {
        // Runs for every assistant row on every transcript pass: most replies have no
        // plan tags and no surrounding whitespace, so skip building copies for them.
        // A byte scan for the tags' "<", because a substring search costs more here
        // than the replacements it would skip.
        let whitespace = CharacterSet.whitespacesAndNewlines
        if !text.utf8.contains(UInt8(ascii: "<")),
           text.unicodeScalars.first.map({ !whitespace.contains($0) }) ?? true,
           text.unicodeScalars.last.map({ !whitespace.contains($0) }) ?? true {
            return text
        }
        return text
            .replacingOccurrences(of: "<proposed_plan>", with: "")
            .replacingOccurrences(of: "</proposed_plan>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func user(_ text: String) -> String {
        let text = MentionText.displayText(text)
        let commentEnvelopeStart = text.range(of: "<playhouse-comment-context>")
            ?? text.range(of: "<playhouse-annotation-context>")
        let commentEnvelopeEnd = commentEnvelopeStart.flatMap { envelope in
            text.range(of: "</playhouse-comment-context>", range: envelope.upperBound..<text.endIndex)
                ?? text.range(of: "</playhouse-annotation-context>", range: envelope.upperBound..<text.endIndex)
        }
        if let envelope = commentEnvelopeStart, commentEnvelopeEnd != nil,
           containsSerializedAnnotations(text) {
            return String(text[..<envelope.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let legacyHeader = "# Response annotations:\nThe following JSON contains comments on selected conversation text, in array order."
        if let header = text.range(of: legacyHeader), containsSerializedAnnotations(text) {
            return String(text[..<header.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let commentHeader = "# Response comments:\nThe following JSON contains comments on selected conversation text, in array order."
        if let header = text.range(of: commentHeader), containsSerializedAnnotations(text) {
            return String(text[..<header.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    package static func containsSerializedAnnotations(_ text: String) -> Bool {
        let start = text.range(of: "<response-comments>") ?? text.range(of: "<response-annotations>")
        guard let start,
              let end = text.range(of: "</response-comments>", range: start.upperBound..<text.endIndex)
                ?? text.range(of: "</response-annotations>", range: start.upperBound..<text.endIndex),
              let data = String(text[start.upperBound..<end.lowerBound]).data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !items.isEmpty else { return false }
        return items.allSatisfy { item in
            guard item["text"] is String, (item["comment"] is String || item["annotation"] is String),
                  let source = item["source"] as? [String: Any] else { return false }
            return source["messageId"] is String && source["blockID"] is Int
                && source["startOffset"] is Int && source["endOffset"] is Int
        }
    }

    /// What the transcript shows for `message`: its text, and for a message Playhouse or the
    /// provider's runtime sent on its own, who sent it.
    package static func presentation(of message: ConversationMessage) -> (text: String, automaticSender: String?) {
        if message.role == .assistant { return (assistant(message.text), nil) }
        if message.isPlayhouseSent {
            return (PlayhouseSentMessage.displayText(message.text), PlayhouseSentMessage.senderLabel(message.text))
        }
        return (user(message.text), nil)
    }
}
