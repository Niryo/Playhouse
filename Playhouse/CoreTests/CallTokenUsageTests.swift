import Foundation
import XCTest
@testable import PlayhouseCore

final class CallTokenUsageTests: XCTestCase {
    private static let reportCommand = "'/Applications/Playhouse.app/Contents/MacOS/playhouse-cli' task progress publish 00000000-0000-0000-0000-000000000000 --type running"

    private static func usage(_ input: Int, _ cached: Int, _ written: Int, _ output: Int) -> [String: Any] {
        ["input_tokens": input, "cache_read_input_tokens": cached, "cache_creation_input_tokens": written, "output_tokens": output]
    }

    /// Claude Code's content-block events carry a call's usage as it stood when the call started;
    /// the final usage, in the `message_delta` that ends the call's stream, replaces it.
    @MainActor
    func testClaudeFinalCallUsageReplacesPartialStreamingUsage() async throws {
        let runner = ClaudeSessionRunner(sessionID: "session", executable: "/usr/bin/false", configDirectoryOverride: nil, persistsSessions: false, owner: nil)
        var calls: [ConversationLiveCall] = []
        runner.tokenUsageHandler = { if let call = $0.liveCall { calls.append(call) } }
        let partial = Self.usage(2, 13_162, 39_412, 8)
        await runner.handle(["type": "stream_event", "event": ["type": "message_start", "message": ["id": "msg_1", "usage": partial]]])
        for block in [["type": "thinking", "thinking": ""], ["type": "tool_use", "id": "toolu_1", "name": "Bash", "input": ["command": Self.reportCommand]]] {
            await runner.handle(["type": "assistant", "message": ["id": "msg_1", "content": [block], "usage": partial]])
        }
        await runner.handle(["type": "stream_event", "event": ["type": "message_delta", "usage": Self.usage(2, 13_162, 39_412, 383)]])
        // A partial block event arriving after the final usage does not take it back.
        await runner.handle(["type": "assistant", "message": ["id": "msg_1", "content": [], "usage": partial]])

        XCTAssertEqual(calls.reduce(0) { $0 + $1.calls }, 1, "The call is counted once.")
        XCTAssertEqual(calls.reduce(0) { $0 + $1.outputTokens }, 383, "The live counter ends on the call's final output.")
        XCTAssertEqual(calls.reduce(0) { $0 + $1.sentTokens }, 2 + 13_162 + 39_412, "The input is counted once.")
        let last = try XCTUnwrap(calls.last)
        XCTAssertEqual(last.callID, "msg_1")
        XCTAssertEqual(last.callUsage, ConversationTokenUsage(inputTokens: 2, outputTokens: 383, cacheReadTokens: 13_162, cacheCreationTokens: 39_412))
        XCTAssertEqual(calls.flatMap(\.itemIDs), ["toolu_1"], "The call names the tool call it produced.")
    }

    /// A final usage that leaves a count out keeps that count's earlier value.
    @MainActor
    func testClaudeFinalCallUsageKeepsCountsItLeavesOut() async throws {
        let runner = ClaudeSessionRunner(sessionID: "session", executable: "/usr/bin/false", configDirectoryOverride: nil, persistsSessions: false, owner: nil)
        var calls: [ConversationLiveCall] = []
        runner.tokenUsageHandler = { if let call = $0.liveCall { calls.append(call) } }
        await runner.handle(["type": "assistant", "message": ["id": "msg_2", "content": [["type": "text", "text": "Done."]], "usage": Self.usage(5, 1_200, 0, 1)]])
        await runner.handle(["type": "stream_event", "event": ["type": "message_delta", "usage": ["output_tokens": 8]]])
        XCTAssertEqual(calls.last?.callUsage, ConversationTokenUsage(inputTokens: 5, outputTokens: 8, cacheReadTokens: 1_200, cacheCreationTokens: 0))
        XCTAssertEqual(calls.reduce(0) { $0 + $1.sentTokens }, 1_205)
        XCTAssertEqual(calls.reduce(0) { $0 + $1.outputTokens }, 8)
    }

    /// Playhouse's own CLI calls are tool rows like any other, and each call's tokens stay on
    /// its own items rather than joining the next call's.
    @MainActor
    func testReportCallsAreShownWithTheirOwnUsage() {
        let report = ConversationActivity(id: "toolu_report", title: "Running \(Self.reportCommand)", detail: "", status: "completed", tool: "Bash", turnID: "turn", input: Self.reportCommand, afterMessageID: "msg_commentary")
        let stash = ConversationActivity(id: "toolu_stash", title: "Running git stash push", detail: "", status: "completed", tool: "Bash", turnID: "turn", input: "git stash push", afterMessageID: "msg_commentary")
        XCTAssertTrue(report.isTimelineToolCall, "A Playhouse report call is a timeline tool call.")
        XCTAssertEqual(ConversationActivity.visibleTimelineActivities([report, stash], visibleMessageIDs: ["msg_commentary"], excludedTurnIDs: []).map(\.id),
                       ["toolu_report", "toolu_stash"], "No call is left out of the timeline.")

        let reportUsage = ConversationTokenUsage(inputTokens: 2, outputTokens: 383, cacheReadTokens: 13_162, cacheCreationTokens: 39_412)
        let stashUsage = ConversationTokenUsage(inputTokens: 2, outputTokens: 364, cacheReadTokens: 52_574, cacheCreationTokens: 1_902)
        let answerUsage = ConversationTokenUsage(inputTokens: 5, outputTokens: 8, cacheReadTokens: 1_200, cacheCreationTokens: 0)
        let thinkingOnly = ConversationTokenUsage(inputTokens: 1, outputTokens: 50, cacheReadTokens: 900, cacheCreationTokens: 0)
        let answer = ConversationMessage(id: "msg_answer", role: .assistant, text: "Done.", turnID: "turn")
        let callUsage = ["turn": ConversationTranscript.TurnCallUsage(calls: [
            .init(id: "msg_1", turnID: "turn", usage: reportUsage, itemIDs: ["toolu_report"]),
            .init(id: "msg_2", turnID: "turn", usage: stashUsage, itemIDs: ["toolu_stash"]),
            // A call that produced nothing the conversation shows marks nothing.
            .init(id: "msg_3", turnID: "turn", usage: thinkingOnly, itemIDs: []),
            .init(id: "msg_4", turnID: "turn", usage: answerUsage, itemIDs: ["msg_answer"]),
        ])]
        let marked = ConversationManager.attachingCallTokenUsage(
            messages: [answer], activities: [report, stash], timelineActivities: [report, stash],
            callUsage: callUsage, shownItemIDs: ["turn": ["toolu_report", "toolu_stash", "msg_answer"]]
        )
        XCTAssertEqual(marked.timelineActivities.map(\.callTokenUsage), [
            ConversationItemTokenUsage(usage: reportUsage), ConversationItemTokenUsage(usage: stashUsage),
        ], "Each tool call carries only its own call.")
        XCTAssertEqual(marked.activities.map { $0.callTokenUsage }, marked.timelineActivities.map { $0.callTokenUsage })
        XCTAssertEqual(marked.messages.first?.callTokenUsage, ConversationItemTokenUsage(usage: answerUsage), "The answer carries only its own call.")
    }
}
