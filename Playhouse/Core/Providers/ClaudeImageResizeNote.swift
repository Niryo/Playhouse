import Foundation

/// The note Claude Code adds after a tool call returns an image larger than it sends to the
/// model, so the model can map coordinates back to the original:
/// `[Image: original 2560x1640, displayed at 2404x1540. Multiply coordinates by 1.06 to map to original image.]`
///
/// Claude Code sends it as a synthetic user message of its own right after the call's
/// `tool_result`, with no link to the call in stream-json; the `tool_result` message itself
/// carries the same sizes as structured data (`tool_use_result.file.dimensions`). Playhouse matches
/// the two by those sizes and records the note on the call (`ConversationActivity.resultNote`)
/// instead of as an automatic message. In the session's JSONL the note's `parentUuid` names the
/// `tool_result` line directly.
package struct ClaudeImageResizeNote: Equatable, Sendable {
    package let originalWidth: Int
    package let originalHeight: Int
    package let displayWidth: Int
    package let displayHeight: Int
    /// The multiplier as Claude Code wrote it ("1.06"); nil when read from the structured sizes.
    package let factor: String?

    /// Reads the note's text; nil for any other synthetic message.
    package init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(
            of: #/\[Image: original (\d+)x(\d+), displayed at (\d+)x(\d+)\. Multiply coordinates by ([0-9]+(?:\.[0-9]+)?) to map to original image\.\]/#
        ), let ow = Int(match.1), let oh = Int(match.2), let dw = Int(match.3), let dh = Int(match.4) else { return nil }
        originalWidth = ow
        originalHeight = oh
        displayWidth = dw
        displayHeight = dh
        factor = String(match.5)
    }

    /// Reads the sizes a `tool_result` message reports for the image its call returned
    /// (`tool_use_result.file.dimensions`); nil unless Claude Code shrank the image.
    package init?(toolUseResult: Any?) {
        guard let result = toolUseResult as? [String: Any], result["type"] as? String == "image",
              let dimensions = (result["file"] as? [String: Any])?["dimensions"] as? [String: Any],
              let ow = dimensions["originalWidth"] as? Int, let oh = dimensions["originalHeight"] as? Int,
              let dw = dimensions["displayWidth"] as? Int, let dh = dimensions["displayHeight"] as? Int,
              ow != dw || oh != dh else { return nil }
        originalWidth = ow
        originalHeight = oh
        displayWidth = dw
        displayHeight = dh
        factor = nil
    }

    /// The sizes alone, which a note and the `tool_result` it follows share.
    package var sizeKey: String { "\(originalWidth)x\(originalHeight)>\(displayWidth)x\(displayHeight)" }

    /// The caption a tool call shows for its note: "Image resized 2560×1640 → 2404×1540 (×1.06)".
    package var caption: String {
        let sizes = "Image resized \(originalWidth)×\(originalHeight) → \(displayWidth)×\(displayHeight)"
        return factor.map { "\(sizes) (×\($0))" } ?? sizes
    }

    /// The caption for a recorded note, or the note itself when it is not in the form above.
    package static func caption(for note: String) -> String {
        ClaudeImageResizeNote(text: note)?.caption ?? note.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
