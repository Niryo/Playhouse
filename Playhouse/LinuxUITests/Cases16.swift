import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases16.swift.
extension LinuxUIFixture {
    // case-contract: test_conversation_steers_and_queues_active_turn | When a steer misses its active turn, CLI/XPC and UI accept it into the durable queue for its own turn; opening an empty task waits for the model-aware prompt and omits the generic Start a conversation heading; with no active turn, missed composer and queued-row steers start their own turns without blocking other steering and leave the queue; queued fallback survives process exit or app relaunch and is drained exactly once; a missed regular or queued-row steer arriving during targeted queue dispatch is drained afterward exactly once; a follow-up being delivered stays claimed as dispatching and leaves the visible queue while its own turn runs, its message entering the conversation before that turn's reply; a missed queued-row steer from the CLI returns to the waiting queue and shows its row again in the app before the targeted turn ends; a failed targeted turn remains needs-action, stays out of the conversation history, and does not drain later messages; malformed steer images fail validation; CLI/XPC steering routes image data to a UI-owned active turn and appears in the conversation. Send and Return steer the active turn. An accepted steer delivers its text and attached images, leaves the waiting queue intact, and clears the draft and image preview; if the active turn changes before delivery, it clears the draft and queues the complete message for its own turn; a steer the provider refuses for any other reason reports the provider's error, is not queued, and returns its text and image to the composer with no message left in the transcript. In the UI, Queue appears only during an active turn with nonblank draft text. Send replaces Stop when there is a submittable draft, and Queue sits to the right of Send at a smaller size. Queue saves the follow-up with its attached image, clears the draft and preview so Stop returns, and marks the row with its image count; the queued image persists across reopening without returning to the composer, and malformed queued images fail validation. Its row Steer uses the active turn ID, delivers both text and image to the provider, appears in the transcript with its image, and removes the item only after acceptance. The active response control is labeled Stop response. Follow-ups persist across reopening, expose per-row Steer, Edit, Copy, and Remove actions, and a distinct after-turn follow-up dispatches once after a matching completion and is removed only after successful delivery; removing an unknown queue ID fails without changing the queue.
    func test_conversation_steers_and_queues_active_turn() throws {
        let sharedFixture = fixture.root.appendingPathComponent("codex-fixture-steer-queue-serial-success-wait")
        let fixtureOwner = try String(contentsOf: fixture.root.appendingPathComponent(LinuxWorkspaceFixture.ownerMarker), encoding: .utf8)
        try assert(fixtureOwner == LinuxWorkspaceFixture.ownerContents, "Only the prepared, owned fixture root may contain the executable app-server fixture.")
        try assert(FileManager.default.isExecutableFile(atPath: sharedFixture.path), "The focused active-turn fixture should be prepared as an executable by the UI runner.")
        let marker = { (suffix: String) in sharedFixture.path + ".\(suffix)" }
        for suffix in ["resolve-ready", "resolve-continue", "serial-first-turn", "serial-second-turn-started", "history", "reject-next-steer", "hold-next-queued-turn", "queued-turn-ready", "queued-turn-release", "fail-next-turn-start", "steers-received", "thread-start-pause", "thread-start-ready", "thread-start-release"] {
            try? FileManager.default.removeItem(atPath: marker(suffix))
        }
        func writeMarker(_ suffix: String, _ text: String) throws { try text.write(toFile: marker(suffix), atomically: true, encoding: .utf8) }
        try writeMarker("reject-next-steer", "no active turn to steer\n")
        codexFixtureExecutable = sharedFixture.path
        launchWindowTitle = "Playhouse · steer-queue-test"
        try launchApp(defaultParent: fixture.parent.path)
        let windowTitle = String(decoding: try command("/usr/bin/xdotool", ["getwindowname", try mainWindowID()]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try assert(windowTitle == "Playhouse · steer-queue-test", "The configured launch title should identify the worktree in the window chrome: \(windowTitle)")
        try createTaskFixture(title: "Active turn message controls", roots: [fixture.primary.path])
        try openTask(named: "Active turn message controls")
        let taskID = try taskID(named: "Active turn message controls")
        let firstPrompt = "Start the active turn before steering and queueing."
        let steeringText = "Keep the current approach and simplify the final change."
        let missedRowSteerText = "Queue this missed row steer for its own turn."
        let rowSteeringText = "Send this queued follow-up into the active turn."
        let queuedText = "After the current work, verify the saved follow-up."
        func queue() -> [[String: Any]] { ((try? runCLI(["conversation", "queue-list", taskID]))?["result"] as? [[String: Any]]) ?? [] }
        func queueItem(text: String) throws -> [String: Any] { try unwrap(queue().first { $0["text"] as? String == text }, "queued \(text)") }
        func composerText() -> String { ((try? query("message-composer")) ?? nil)?.text ?? "" }
        // A user bubble's accessible label is its text.
        func userBubbles(_ text: String) -> [AccessibleElement] {
            ((try? queryAll("user-message-*")) ?? []).filter { accessibleLabelOrValue(of: $0) == text && $0.width > 0 }
        }
        func userMessageID(_ text: String) -> String {
            userBubbles(text).first.map { String(($0.id ?? "").dropFirst("user-message-".count)) } ?? ""
        }
        func transcriptImages() -> [AccessibleElement] {
            ((try? queryAll("chat-image-*")) ?? []).filter { $0.id != "chat-image-full-size" && $0.width > 0 }
        }

        try waitUntil(timeout: .seconds(15), "Conversation history should finish loading before the composer is used.") { try self.modelPrompt() != nil }
        try assert(try query("name:Start a conversation") == nil, "The empty state should not include the removed generic heading.")
        let composer = try waitFor("message-composer", timeout: .seconds(15)) { $0.enabled }
        try click(composer)
        try type(firstPrompt)
        try waitUntil(timeout: .seconds(5), "The first prompt must be present before starting the fixture turn.") { composerText() == firstPrompt }
        try assert(try query("composer-queue-message-button") == nil, "Queue should be hidden before a turn begins.")
        let sendButton = try waitFor("send-message-button")
        try assert(sendButton.enabled, "The exact first prompt should enable Send before starting the fixture turn.")
        try click(sendButton)
        let ready = marker("resolve-ready")
        let release = marker("resolve-continue")
        try waitUntil(timeout: .seconds(15), "The fixture should hold the current turn active.") { self.fileExists(ready) }
        try assert(try query("steer-current-turn-button") == nil, "The old footer Steer button should be absent.")
        try assert(try query("composer-queue-message-button") == nil, "Queue should be hidden for an empty composer.")
        let stop = try waitFor("pause-response-button", timeout: .seconds(10))
        try assert(stop.name == "Stop response", "The active-turn control should match the reference stop affordance: \(stop.name)")
        try waitUntil(timeout: .seconds(5), "The active composer should identify follow-up changes.") {
            self.accessibleLabelOrValue(of: try self.query("composer-placeholder")) == "Ask for follow-up changes"
        }
        try attach("Active turn with an empty composer")
        let preservedDraft = "Keep this unsent draft while steering."
        try click(waitFor("message-composer"))
        try type(preservedDraft)
        let missedSteer = try cli(["conversation", "steer", taskID, "--message", "Queue this missed steer."])
        try assert(missedSteer["accepted"] as? Bool == true && missedSteer["queued"] as? Bool == true, "A missed CLI steer is accepted into the queue: \(missedSteer)")
        try assert(composerText() == preservedDraft, "A CLI steer should leave a non-empty composer draft unchanged.")
        let missedQueueItem = try queueItem(text: "Queue this missed steer.")
        try assert(missedQueueItem["state"] as? String == "queued", "The missed steer waits in the queue.")
        _ = try runCLI(["conversation", "queue-remove", taskID, try unwrap(missedQueueItem["id"] as? String)])
        try click(waitFor("message-composer"))
        try keys("ctrl+a", "BackSpace")
        let invalidImage = dataDirectory.appendingPathComponent("invalid-steer.png")
        try Data("not an image".utf8).write(to: invalidImage)
        try assertCLIError(try runCLI(["conversation", "steer", taskID, "--message", steeringText, "--image", invalidImage.path], expectedStatus: 2,
                                      extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": sharedFixture.path]), code: "invalid_argument")
        try assertCLIError(try runCLI(["conversation", "queue", taskID, "--message", "Reject this queued image.", "--image", invalidImage.path], expectedStatus: 2),
                           code: "invalid_argument")
        let cliImage = dataDirectory.appendingPathComponent("cli-steer.png")
        try writeImage(cliImage, width: 1, height: 1)
        let remoteSteer = try cli(["conversation", "steer", taskID, "--message", steeringText, "--image", cliImage.path])
        try assert(remoteSteer["accepted"] as? Bool == true, "CLI/XPC steering should route to the UI-owned active turn.")
        try waitUntil(timeout: .seconds(10), "The CLI steer shows in the transcript.") { try self.transcriptMessage(steeringText) != nil }
        let cliSteerID = userMessageID(steeringText)
        try assert(!cliSteerID.isEmpty, "The CLI/XPC steer should render as a user message.")
        try waitUntil(timeout: .seconds(5), "An image-bearing CLI/XPC steer should render in the visible transcript.") { !transcriptImages().isEmpty }
        try assert(transcriptImages().count == 1, "One image is in the transcript.")
        let uiSteeringText = "Make the final change concise and focused."
        let uiPNG = try Data(contentsOf: cliImage)
        try setClipboardPNG(uiPNG)
        try click(waitFor("message-composer"))
        try type(uiSteeringText)
        try keys("ctrl+v")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        let steersReceived = marker("steers-received")
        try? FileManager.default.removeItem(atPath: steersReceived)
        let queueBeforeSend = queue().compactMap { $0["id"] as? String }
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(2), "Send should show the steer in the transcript at once.") { try self.transcriptMessage(uiSteeringText) != nil }
        try waitUntil(timeout: .seconds(10), "Send should steer the active turn with the composer text and image.") { self.fileExists(steersReceived) }
        try assert(queue().compactMap { $0["id"] as? String } == queueBeforeSend, "Send should leave the waiting queue intact.")
        // The bubble's ID is looked up again on each poll: it changes when the saved message
        // replaces the one the window showed first.
        var uiSteerID = ""
        try waitUntil(timeout: .seconds(10), "The Send-button steer should render as a user message with its image.") {
            uiSteerID = userMessageID(uiSteeringText)
            return try !uiSteerID.isEmpty && self.query("chat-image-\(uiSteerID)-0") != nil
        }
        try attach("Send steers the conversation during an active turn")
        try assert(try query("chat-image-\(uiSteerID)-1") == nil, "The Send-button steer should show its one image once.")
        try assert(userBubbles(uiSteeringText).count == 1, "The Send-button steer should render once.")
        try assert(transcriptImages().filter { !($0.id ?? "").hasPrefix("chat-image-\(cliSteerID)-") }.count == 1,
                   "Only the Send-button steer's image should join the transcript.")
        try assert(try scrollTranscriptUntilExists("chat-image-\(cliSteerID)-0") != nil, "The earlier CLI/XPC steer should keep its image.")
        try assert(try query("chat-image-\(cliSteerID)-1") == nil, "The earlier CLI/XPC steer should keep exactly its one image.")
        try assert(try query("pending-chat-images") == nil, "An accepted steer should clear its image preview.")
        try assert(composerText() == "", "An accepted Send-button steer should clear the draft.")
        let missedUISteerText = "Queue this missed UI steer with its image."
        // A refusal that is not a missed turn is an error: the steer returns to the composer.
        let queueBeforeRefusal = queue().count
        try writeMarker("reject-next-steer", "The fixture refused this steer.\n")
        try setClipboardPNG(uiPNG)
        try click(waitFor("message-composer"))
        try type(missedUISteerText)
        try keys("ctrl+v")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try keys("Return")
        let refusedSteerError = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: refusedSteerError).lowercased().contains("refused this steer"), "The error should be the provider's: \(refusedSteerError)")
        try waitUntil(timeout: .seconds(5), "A refused steer's text should return to the composer.") { composerText() == missedUISteerText }
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "A refused steer should leave the transcript.") { userBubbles(missedUISteerText).isEmpty }
        try assert(queue().count == queueBeforeRefusal, "A refused steer must not be queued.")
        try attach("Refused steer returns to the composer with its error")
        // The same steer again, now missing the turn: it is queued for a turn of its own.
        try writeMarker("reject-next-steer", "no active turn to steer\n")
        try click(waitFor("message-composer"))
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(10), "Codex should miss the steer.") { !self.fileExists(marker("reject-next-steer")) }
        try waitUntil(timeout: .seconds(10), "A missed UI steer should be accepted into the follow-up queue.") { queue().contains { $0["text"] as? String == missedUISteerText } }
        try assert(composerText() == "", "A missed UI steer should leave the composer clear.")
        try waitUntil(timeout: .seconds(5), "A missed steer waits in the queue, not in the transcript.") { userBubbles(missedUISteerText).isEmpty }
        try assert(try query("codex-chat-error") == nil, "A missed UI steer should not show an error.")
        let missedUISteerItem = try queueItem(text: missedUISteerText)
        try assert(missedUISteerItem["state"] as? String == "queued", "The missed UI steer waits in the queue.")
        let queuedImages = try unwrap(missedUISteerItem["imageDataURLs"] as? [String], "queued images")
        try assert(queuedImages.count == 1 && queuedImages[0].hasPrefix("data:image/png;base64,"), "The queued fallback should preserve its attached image.")
        try assert(try query("pending-chat-images") == nil, "Queue acceptance should clear the attached image preview.")
        try click(waitFor("message-composer"))
        try type(missedRowSteerText)
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(5), "Both the missed composer steer and the ordinary follow-up should be queued.") { queue().count == 2 }
        let queuedID = try unwrap(try queueItem(text: missedRowSteerText)["id"] as? String)
        let queuedRowText = try waitFor("queued-message-text-\(queuedID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: queuedRowText).contains(missedRowSteerText) || queuedRowText.value == missedRowSteerText,
                   "The queue row should expose the actual follow-up text: \(queuedRowText)")
        try assert(try query("steer-queued-message-\(queuedID)") != nil, "A queued follow-up should offer a per-row steer action.")
        for action in ["edit", "copy", "remove"] {
            try assert(try query("\(action)-queued-message-\(queuedID)") != nil, "A queued follow-up should offer its \(action) action on the row.")
        }
        try assert(try query("queued-message-more-\(queuedID)") == nil, "Row actions replace the more-actions menu.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Active turn message controls")
        let reopenedQueuedRow = try waitFor("queued-message-text-\(queuedID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: reopenedQueuedRow).contains(missedRowSteerText) || reopenedQueuedRow.value == missedRowSteerText,
                   "The reopened row shows its text.")
        try assert(try query("steer-queued-message-\(queuedID)") != nil, "Reopening should restore the queued row Steer action.")
        try writeMarker("reject-next-steer", "expected active turn id stale-turn but found fixture-turn\n")
        try click(waitFor("steer-queued-message-\(queuedID)"))
        try waitUntil(timeout: .seconds(10), "Codex should miss the row's steer.") { !self.fileExists(marker("reject-next-steer")) }
        _ = try waitFor("queued-message-text-\(queuedID)", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "A missed row steer waits in the queue, not in the transcript.") { userBubbles(missedRowSteerText).isEmpty }
        try assert(try query("codex-chat-error") == nil, "A missed queued steer should not surface an error.")
        var missedRowFallback: [String: Any]?
        try waitUntil(timeout: .seconds(10), "A missed row steer should remain queued for its own turn.") {
            missedRowFallback = queue().first { $0["id"] as? String == queuedID }
            return missedRowFallback?["state"] as? String == "queued"
        }
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Active turn message controls")
        _ = try waitFor("queued-message-text-\(queuedID)", timeout: .seconds(10))
        try assert(missedRowFallback?["text"] as? String == missedRowSteerText, "The fallback keeps its text.")
        let retainedQueueID = try unwrap(try cli(["conversation", "queue", taskID, "--message", "Keep this queued after an unknown removal."])["id"] as? String)
        try assertCLIError(try runCLI(["conversation", "queue-remove", taskID, "00000000-0000-0000-0000-000000000000"], expectedStatus: 1), code: "invalid_transition")
        try assert(queue().compactMap { $0["id"] as? String }.contains(retainedQueueID), "Removing an unknown ID must leave existing queued follow-ups unchanged.")
        try setClipboardPNG(uiPNG)
        try assert(composerText() == "", "The composer should be empty before typing the second follow-up.")
        try assert(try waitFor("pause-response-button").name == "Stop response", "The fixture turn should still be active, showing Stop, before typing a second follow-up.")
        try assert(try query("send-message-button") == nil, "An empty composer during an active turn shows Stop, not Send.")
        try click(waitFor("message-composer"))
        try keys("ctrl+v")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try assert(try query("composer-queue-message-button") == nil, "An attachment alone should leave Queue hidden.")
        try type(rowSteeringText)
        try assert(composerText() == rowSteeringText, "The native composer should contain the second follow-up before queueing.")
        // With a draft, Send takes Stop's place while the turn is still running.
        let activeTurnSend = try waitFor("send-message-button", timeout: .seconds(5))
        try assert(try query("pause-response-button") == nil, "Stop should give way to Send while the composer has a draft.")
        try assert(activeTurnSend.enabled, "Send should be enabled during the active turn when the composer has a draft.")
        let queueButton = try waitFor("composer-queue-message-button")
        try assert(queueButton.enabled && queueButton.bounds[0] > activeTurnSend.bounds[0] + activeTurnSend.bounds[2], "Queue should be enabled to the right of Send.")
        try assert(queueButton.bounds[2] < activeTurnSend.bounds[2] && queueButton.bounds[3] < activeTurnSend.bounds[3], "Queue should be smaller than Send.")
        try attach("Send and Queue during an active turn")
        try attach("Queue button during an active turn", elementID: "composer-queue-message-button")
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(5), "Queue should save the typed follow-up while the active turn is held.") { queue().contains { $0["text"] as? String == rowSteeringText } }
        try waitUntil(timeout: .seconds(5), "Queue should clear the queued draft.") { composerText() == "" }
        let activeTurnControl = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(try query("composer-queue-message-button") == nil, "Queue should disappear after the draft clears.")
        try assert(activeTurnControl.name == "Stop response", "Stop returns once the queued draft clears the composer.")
        try assert(activeTurnControl.enabled, "Stop should still pause the running turn after Queue saves a follow-up.")
        let acceptedQueueItem = try queueItem(text: rowSteeringText)
        let acceptedQueueID = try unwrap(acceptedQueueItem["id"] as? String)
        let acceptedQueueImages = try unwrap(acceptedQueueItem["imageDataURLs"] as? [String], "Queue should save the attached image with the follow-up.")
        try assert(acceptedQueueImages.count == 1 && acceptedQueueImages[0].hasPrefix("data:image/png;base64,"), "The queued follow-up keeps its PNG.")
        try assert(try query("pending-chat-images") == nil, "Queueing a follow-up should clear its image preview.")
        let imagesLabel = try waitFor("queued-message-images-\(acceptedQueueID)", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: imagesLabel) == "1 attached image", "A queued row should show that it carries an image: \(imagesLabel)")
        try attach("Queued follow-up with an attached image")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Active turn message controls")
        _ = try waitFor("queued-message-images-\(acceptedQueueID)", timeout: .seconds(10))
        try assert(try query("pending-chat-images") == nil, "A queued image must not return to the composer after reopening.")
        try click(waitFor("steer-queued-message-\(acceptedQueueID)"))
        try waitUntil(timeout: .seconds(10), "Steering a queued row should remove it after successful delivery.") { !queue().contains { $0["id"] as? String == acceptedQueueID } }
        try waitForAbsence("queued-message-text-\(acceptedQueueID)", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "Per-row steering should appear in the active conversation.") { try self.transcriptMessage(rowSteeringText) != nil }
        let rowSteerID = userMessageID(rowSteeringText)
        try assert(!rowSteerID.isEmpty, "The steered queued row should render as a user message.")
        _ = try waitFor("chat-image-\(rowSteerID)-0", timeout: .seconds(10))
        try assert(try query("chat-image-\(rowSteerID)-1") == nil, "A steered queued row should show its one image once.")
        // The steered row starts the newest turn, which renders in full, and every earlier row lies
        // above it, so every image at or below its bubble must be its own one image.
        let rowSteerBubble = try waitFor("user-message-\(rowSteerID)")
        let imagesFromRowSteerDown = transcriptImages().filter { $0.top >= rowSteerBubble.top - 1 }
        try assert(imagesFromRowSteerDown.map(\.id) == ["chat-image-\(rowSteerID)-0"],
                   "Only the steered row's image should join the transcript from its message down: \(imagesFromRowSteerDown.map(\.id))")
        try attach("Steered queued follow-up shows its image")
        try click(waitFor("message-composer"))
        try type("Remove this queued row.")
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(5), "The row to remove is queued.") { queue().contains { $0["text"] as? String == "Remove this queued row." } }
        let removableID = try unwrap(try queueItem(text: "Remove this queued row.")["id"] as? String)
        try click(waitFor("remove-queued-message-\(removableID)", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(10), "Removing a queued row should persist through CLI/XPC.") { !queue().contains { $0["id"] as? String == removableID } }
        try waitForAbsence("queued-message-text-\(removableID)", timeout: .seconds(5))
        try click(waitFor("message-composer"))
        try type(queuedText)
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(5), "The after-turn follow-up is queued.") { queue().contains { $0["text"] as? String == queuedText } }
        let afterTurnRowID = try unwrap(try queueItem(text: queuedText)["id"] as? String)
        _ = try waitFor("queued-message-text-\(afterTurnRowID)", timeout: .seconds(10))

        try "Release the active turn.\n".write(toFile: release, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(20), "The queued message should dispatch once after the matching completed notification.") { queue().isEmpty }
        try waitForAbsence("queued-message-text-\(afterTurnRowID)", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The accepted after-turn follow-up should appear in the conversation transcript.") { try self.transcriptMessage(queuedText) != nil }
        try waitForAbsence("composer-queue-message-button", timeout: .seconds(10))
        // No turn is running now, so the composer would send; queue the row directly.
        let targetedText = "Retry this row as its own turn."
        let targetedID = try unwrap(try cli(["conversation", "queue", taskID, "--message", targetedText])["id"] as? String)
        try writeMarker("hold-next-queued-turn", "hold targeted delivery\n")
        try click(waitFor("steer-queued-message-\(targetedID)", timeout: .seconds(5)))
        let targetedReady = marker("queued-turn-ready")
        let targetedRelease = marker("queued-turn-release")
        try waitUntil(timeout: .seconds(10), "A row steer with no active turn should start a targeted own-turn delivery.") { self.fileExists(targetedReady) }
        try assert(queue().first { $0["id"] as? String == targetedID }?["state"] as? String == "dispatching", "A follow-up stays durably claimed while its own turn runs.")
        try waitForAbsence("queued-message-text-\(targetedID)", timeout: .seconds(5))
        try assert(try query("steer-queued-message-\(targetedID)") == nil, "A follow-up being delivered should not offer Steer.")
        try waitUntil(timeout: .seconds(5), "A follow-up being delivered should enter the conversation before its held turn replies.") { !userBubbles(targetedText).isEmpty }
        let availableID = try unwrap(try cli(["conversation", "queue", taskID, "--message", "Another follow-up remains steerable."])["id"] as? String)
        let availableSteer = try waitFor("steer-queued-message-\(availableID)", timeout: .seconds(10)) { $0.enabled }
        try attach("Delivering follow-up leaves other steering available")
        try attach("Follow-up steering remains available", elementID: "steer-queued-message-\(availableID)")
        try click(availableSteer)
        try waitUntil(timeout: .seconds(10), "The available button must deliver its message during the held fallback turn.") {
            try self.transcriptMessage("Another follow-up remains steerable.") != nil
        }
        let overlapText = "Queue this steer behind the targeted turn."
        try writeMarker("reject-next-steer", "no active turn to steer\n")
        let overlapSteer = try cli(["conversation", "steer", taskID, "--message", overlapText], extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": sharedFixture.path])
        try assert(overlapSteer["accepted"] as? Bool == true, "The overlapping steer is accepted.")
        try assert(overlapSteer["queued"] as? Bool == true, "A missed steer during targeted dispatch should queue for the deferred full drain.")
        try assert(try queueItem(text: overlapText)["state"] as? String == "queued", "The overlapping steer waits in the queue.")
        try "Release targeted delivery.\n".write(toFile: targetedRelease, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(20), "The deferred full drain should deliver the overlapping missed steer after targeted dispatch.") { queue().isEmpty }
        let targetedRowText = "Retry another row as its own turn."
        let targetedRowID = try unwrap(try cli(["conversation", "queue", taskID, "--message", targetedRowText])["id"] as? String)
        // Keep the fixture alive through accessibility queries, capture and app relaunch.
        try writeMarker("hold-next-queued-turn", "120\n")
        try click(waitFor("steer-queued-message-\(targetedRowID)", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(10), "The targeted row turn should be held while a second row steer is submitted.") { self.fileExists(targetedReady) }
        let missedRowOverlapText = "Queue this missed row steer behind targeted dispatch."
        try click(waitFor("message-composer"))
        try type(missedRowOverlapText)
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(5), "The row is queued behind targeted dispatch.") { queue().contains { $0["text"] as? String == missedRowOverlapText } }
        let missedRowOverlapID = try unwrap(try queueItem(text: missedRowOverlapText)["id"] as? String)
        try writeMarker("reject-next-steer", "expected active turn id stale-turn but found fixture-turn\n")
        _ = try waitFor("steer-queued-message-\(missedRowOverlapID)", timeout: .seconds(5))
        // Steer from the CLI, so this window learns of the requeue only through the bridge.
        let missedRowSteer = try cli(["conversation", "queue-steer", taskID, missedRowOverlapID])
        try assert(missedRowSteer["queued"] as? Bool == true, "A missed queued-row steer should stay queued while targeted dispatch is active.")
        try waitUntil(timeout: .seconds(10), "The missed queued-row steer should remain queued until the targeted turn ends.") {
            queue().first { $0["id"] as? String == missedRowOverlapID }?["state"] as? String == "queued"
        }
        _ = try waitFor("queued-message-text-\(missedRowOverlapID)", timeout: .seconds(5))
        try assert(try query("steer-queued-message-\(missedRowOverlapID)") != nil, "The returned row should offer Steer again.")
        try attach("Missed row steer returns to the queue")
        try relaunchApp()
        try openTask(named: "Active turn message controls")
        let relaunchedMissedRow = try waitFor("queued-message-text-\(missedRowOverlapID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: relaunchedMissedRow).contains(missedRowOverlapText) || relaunchedMissedRow.value == missedRowOverlapText,
                   "The relaunched row shows its text.")
        try assert(queue().first { $0["id"] as? String == missedRowOverlapID }?["state"] as? String == "queued",
                   "App relaunch must not turn a durable queued steer into Needs action.")
        try "Release targeted row delivery.\n".write(toFile: targetedRelease, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(20), "The pending drain should deliver the missed queued-row steer after targeted delivery.") { queue().isEmpty }
        try assert(try query("codex-chat-error") == nil, "A missed queued-row steer during targeted delivery should not show an error.")
        let regularFallbackText = "Deliver a missed regular steer without blocking."
        let raceID = try unwrap(try cli(["conversation", "queue", taskID, "--message", "Start the turn that will finish during steering."])["id"] as? String)
        try writeMarker("hold-next-queued-turn", "hold race turn\n")
        try click(waitFor("steer-queued-message-\(raceID)", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(10), "The race turn is held.") { self.fileExists(targetedReady) }
        try writeMarker("hold-next-queued-turn", "hold regular fallback\n")
        try writeMarker("complete-before-steer-rejection", "complete before rejecting\n")
        try click(waitFor("message-composer"))
        try type(regularFallbackText)
        // The race turn's marker is still there; without it, its return means the fallback turn is held.
        try FileManager.default.removeItem(atPath: targetedReady)
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(15), "The missed composer steer should run as a held turn of its own.") { self.fileExists(targetedReady) }
        try assert(composerText() == "", "A missed composer steer should leave the composer clear while its fallback is held.")
        let regularAvailableID = try unwrap(try cli(["conversation", "queue", taskID, "--message", "Steer while regular fallback runs."])["id"] as? String)
        let regularButton = try waitFor("steer-queued-message-\(regularAvailableID)", timeout: .seconds(10))
        try assert(regularButton.enabled, "Steering stays available while the regular fallback runs.")
        try click(regularButton)
        try waitUntil(timeout: .seconds(10), "The steer delivers during the regular fallback.") { try self.transcriptMessage("Steer while regular fallback runs.") != nil }
        try "Release regular fallback.\n".write(toFile: targetedRelease, atomically: true, encoding: .utf8)
        try waitUntil(timeout: .seconds(20), "The queue drains.") { queue().isEmpty }
        try waitUntil(timeout: .seconds(10), "The regular fallback shows in the transcript.") { try self.transcriptMessage(regularFallbackText) != nil }
        let immediateSteerText = "Deliver this missed row immediately as its own turn."
        let immediateRowID = try unwrap(try cli(["conversation", "queue", taskID, "--message", immediateSteerText])["id"] as? String)
        try click(waitFor("steer-queued-message-\(immediateRowID)", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(10), "A missed steer with no active turn should be delivered visibly in its own turn.") { try self.transcriptMessage(immediateSteerText) != nil }
        try waitUntil(timeout: .seconds(10), "The synchronous own-turn drain should remove the queued row before completion is reported.") { queue().isEmpty }
        let immediateMessages = (try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []).filter { $0["role"] as? String == "user" }
        try assert(immediateMessages.filter { $0["text"] as? String == immediateSteerText }.count == 1, "The immediate steer is in history once.")
        let failedTargetText = "This targeted queued turn should need action."
        let laterText = "Keep this later message queued after a failure."
        // No turn is running now, so the composer would send; queue the rows directly.
        _ = try runCLI(["conversation", "queue", taskID, "--message", failedTargetText])
        _ = try runCLI(["conversation", "queue", taskID, "--message", laterText])
        let failedTargetID = try unwrap(try queueItem(text: failedTargetText)["id"] as? String)
        let laterID = try unwrap(try queueItem(text: laterText)["id"] as? String)
        try writeMarker("fail-next-turn-start", "fail targeted turn start\n")
        try click(waitFor("steer-queued-message-\(failedTargetID)", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(10), "A failed targeted turn should need action while later follow-ups stay queued.") {
            let items = queue()
            return items.first { $0["id"] as? String == failedTargetID }?["state"] as? String == "needsAction"
                && items.first { $0["id"] as? String == laterID }?["state"] as? String == "queued"
        }
        let needsActionIndicator = try waitFor("queued-message-needs-action-\(failedTargetID)", timeout: .seconds(5))
        // macOS's accessibility label is the GTK accessible name; the indicator draws "Needs action".
        try assert(needsActionIndicator.name == "Follow-up needs your action", "The failed row asks for action: \(needsActionIndicator)")
        try assert(try query("retry-queued-message-\(failedTargetID)") != nil, "The failed targeted row should expose its retry action.")
        try waitUntil(timeout: .seconds(5), "A follow-up whose turn never started should not stay in the transcript.") { userBubbles(failedTargetText).isEmpty }
        try assert(try query("queued-message-text-\(laterID)") != nil, "The later queued row should remain visible after the targeted failure.")
        let userMessages = (try cli(["conversation", "history", taskID], extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": sharedFixture.path])["messages"] as? [[String: Any]] ?? [])
            .filter { $0["role"] as? String == "user" }
        let userTexts = userMessages.compactMap { $0["text"] as? String }
        try assert(userTexts.filter { $0 == queuedText }.count == 1, "The after-turn follow-up is in history once.")
        try assert(!userTexts.contains(failedTargetText), "A queued follow-up whose turn never started must not be recorded as sent.")
        try assert(userTexts.filter { $0 == missedUISteerText }.count == 1, "The missed composer steer should be in the conversation once, from its own turn.")
        let fixtureHistory = fixtureHistory(sharedFixture)
        let deliveredTurns = try unwrap(fixtureHistory["messages"] as? [[String: Any]], "delivered turns")
        func deliveries(_ text: String) -> Int { deliveredTurns.filter { $0["userMessage"] as? String == text }.count }
        try assert(deliveries(missedRowSteerText) == 1, "A missed row steer should dispatch exactly once as its own turn.")
        try assert(deliveries(targetedText) == 1, "A targeted row dispatch should be delivered exactly once.")
        try assert(deliveries(overlapText) == 1, "A missed steer queued during targeted dispatch should be delivered exactly once afterward.")
        try assert(deliveries(targetedRowText) == 1, "A second targeted row dispatch should be delivered exactly once.")
        try assert(deliveries(missedRowOverlapText) == 1, "A missed queued-row steer during targeted dispatch should be delivered exactly once afterward.")
        try assert(deliveries(immediateSteerText) == 1, "A missed no-active-turn steer should be delivered exactly once before its request returns.")
        let imageFallbackTurn = try unwrap(deliveredTurns.first { $0["userMessage"] as? String == missedUISteerText }, "image fallback turn")
        let deliveredImages = try unwrap(imageFallbackTurn["images"] as? [String], "delivered images")
        try assert(deliveredImages.count == 1 && deliveredImages[0].hasPrefix("data:image/png;base64,"), "The missed composer steer should retain its image through normal queued delivery.")
        let steerRequests = try unwrap(fixtureHistory["steerRequests"] as? [[String: Any]], "steer requests")
        let rejectedSteerRequests = fixtureHistory["rejectedSteerRequests"] as? [[String: Any]] ?? []
        // The daemon owns the targeted turns too, so both CLI steers sent during them reach Codex
        // and are rejected before they queue.
        try assert(rejectedSteerRequests.count == 7, "Rejected steers: \(rejectedSteerRequests.map { ($0["input"] as? [[String: Any]])?.first?["text"] as? String ?? "?" })")
        try assert(steerRequests.count == 5, "Five steers reached Codex: \(steerRequests.count)")
        try assert((steerRequests[3]["input"] as? [[String: String]])?.first?["text"] == "Another follow-up remains steerable.", "The fourth steer is the available row.")
        try assert(steerRequests[3]["expectedTurnId"] as? String == deliveredTurns.first { $0["userMessage"] as? String == targetedText }?["turnID"] as? String,
                   "The available row steers the targeted turn.")
        let activeTurnID = deliveredTurns.first?["turnID"] as? String
        try assert(steerRequests[0]["expectedTurnId"] as? String == activeTurnID, "The CLI steer targets the active turn.")
        let remoteSteerInput = try unwrap(steerRequests[0]["input"] as? [[String: String]], "remote steer input")
        try assert(remoteSteerInput[0] == ["type": "text", "text": steeringText], "The CLI steer sends its text.")
        try assert(remoteSteerInput[1]["type"] == "image" && remoteSteerInput[1]["url"]?.hasPrefix("data:image/png;base64,") == true, "The CLI steer sends its image.")
        try assert(steerRequests[1]["expectedTurnId"] as? String == activeTurnID, "Send-button steering must include the current turn ID.")
        let uiSteerInput = try unwrap(steerRequests[1]["input"] as? [[String: String]], "UI steer input")
        try assert(uiSteerInput[0] == ["type": "text", "text": uiSteeringText], "The Send-button steer sends its text.")
        try assert(uiSteerInput[1]["type"] == "image" && uiSteerInput[1]["url"]?.hasPrefix("data:image/png;base64,") == true, "The Send-button steer sends its image.")
        try assert(steerRequests[2]["expectedTurnId"] as? String == activeTurnID, "Queued-row Steer must target the current turn.")
        try assert(steerRequests[2]["input"] as? [[String: String]] == [["type": "text", "text": rowSteeringText], ["type": "image", "url": acceptedQueueImages[0]]],
                   "Steering a queued row should deliver its image to the active turn, not only its text.")
    }

    // case-contract: test_conversation_sends_image_attachments | Backlog draft images persist through fresh CLI/XPC reads and reopening the conversation, with the preview restored; saving more than 8 draft images fails with invalid_argument and preserves the existing attachment. The composer's attach button, left of the Plan button, opens a file panel limited to images, and the chosen image appears in the composer preview and persists as a draft image until removed; with several images attached, any one, including the first, can be removed by its own remove badge, leaving the others attached and persisted in order; a non-image file picked anyway (through Go to Folder) is refused with an image-only error and adds no draft image. The conversation composer also accepts pasted images, compresses large clipboard images to fit the 10 MB payload limit, sends PNG and JPEG data URLs through CLI/XPC and to Codex using the tagged image URL payload, stores those image URLs with the turn in Playhouse's transcript store, and keeps earlier images visible after a later text turn and history refresh. The provider-neutral conversation present-image API is included in agent instructions, validates and persists agent-produced PNG and JPEG files as assistant messages, and reopening the conversation renders each image visibly. Diagnostics record image MIME and encoded size without storing image payloads. Clicking a composer attachment, a user transcript attachment, or an agent-published assistant image opens the original image in a large viewer, which can be closed with its Close button or by clicking the window outside it to return to the conversation; a published assistant image preserves the original file bytes. Large draft image data survives a fresh read. The viewer opens fitted and immediately accepts mouse-wheel zoom in both directions. Clicking the fitted image leaves its scale unchanged. Wheel zoom keeps the image point under the pointer in place. At higher zoom, horizontal scrolling, dragging the image with the mouse, and dragging the vertical scrollbar pan the image. Dragging the sheet borders resizes the viewport and the fitted image follows it. Reopening restores the fitted view and its initial dimensions.
    func test_conversation_sends_image_attachments() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Image conversation", roots: [fixture.primary.path])
        try openTask(named: "Image conversation")
        let taskID = try taskID(named: "Image conversation")
        func draftImages() -> [String] { ((try? taskRecord(id: taskID))??["draftImageDataURLs"] as? [String]) ?? [] }
        let image = dataDirectory.appendingPathComponent("chat-image.png")
        try writeImage(image, width: 1, height: 1)
        // The attach button opens a file panel that takes images; the chosen image joins the draft.
        // A larger, coloured image keeps the attached preview visible in the screenshot.
        let attachImage = dataDirectory.appendingPathComponent("attach-image.png")
        try writeImage(attachImage, width: 64, height: 64, color: (51, 115, 242))
        let notAnImage = dataDirectory.appendingPathComponent("notes.txt")
        try "Not an image".write(to: notAnImage, atomically: true, encoding: .utf8)
        let attachButton = try waitFor("composer-attach-button", timeout: .seconds(10))
        try assert(attachButton.name == "Attach files", "The attach button is labeled Attach files: \(attachButton.name)")
        try assert(attachButton.right <= (try waitFor("conversation-plan-button")).left, "The attach button sits left of the Plan button.")
        // The GTK file dialog's location field (Ctrl-L) is its Go to Folder: Return there picks
        // any path, past the dialog's image filter, and confirms the dialog as Attach does (a
        // click on Attach while the field's completions show only closes them). The path is
        // pasted: the field's inline completion swallows typed keystrokes.
        func goTo(_ path: String) throws {
            try setClipboard(path)
            try keys("ctrl+l")
            Thread.sleep(forTimeInterval: 0.3)
            try keys("ctrl+a", "ctrl+v")
            Thread.sleep(forTimeInterval: 1.5)
            try keys("Return")
        }
        try click(attachButton)
        // The panel lists images only, but Go to Folder can still pick another file; the composer refuses it.
        _ = try waitFor("name:Attach", timeout: .seconds(10))
        try goTo(notAnImage.path)
        try waitForAbsence("name:Attach", timeout: .seconds(5))
        let attachError = try waitFor("codex-chat-error", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: attachError).contains("Only images can be attached"), "The error names the image-only limit: \(attachError)")
        try assert(try query("pending-chat-images") == nil, "A refused non-image file adds no preview.")
        try assert(draftImages().isEmpty, "A refused non-image file adds no draft image.")
        try click(attachButton)
        _ = try waitFor("name:Attach", timeout: .seconds(10))
        try goTo(attachImage.path)
        try waitForAbsence("name:Attach", timeout: .seconds(5))
        let preview = try waitFor("pending-chat-images", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The attached image persists as a draft image.") { draftImages().first?.hasPrefix("data:image/png;base64,") == true }
        try attach("Composer: an image attached with the attach button")
        try attachRegionScreenshot([attachButton, preview], named: "Composer close-up: the attach button and the attached image")
        let removeBadge = try waitFor("remove-pending-chat-image-*")
        try assert(removeBadge.name == "Remove image", "The badge removes the image: \(removeBadge.name)")
        try click(removeBadge)
        try waitForAbsence("pending-chat-images", timeout: .seconds(5))
        let pasteComposer = try waitFor("message-composer", timeout: .seconds(10))
        // With several images attached, any one can be removed by its own badge. A wide image fills
        // its thumbnail past both sides, and that overflow used to swallow the earlier badge's click.
        let wideDraftImage = dataDirectory.appendingPathComponent("wide-draft-image.png")
        try writeImage(wideDraftImage, width: 1600, height: 860, color: (242, 140, 51))
        func pendingImages() -> [AccessibleElement] {
            ((try? queryAll("pending-chat-image-*")) ?? []).filter { $0.width > 0 }.sorted { $0.left < $1.left }
        }
        for (index, pasted) in [attachImage, wideDraftImage].enumerated() {
            try setClipboardPNG(try Data(contentsOf: pasted))
            try click(pasteComposer)
            try keys("ctrl+v")
            try waitUntil(timeout: .seconds(5), "Pasted image \(index + 1) should appear in the composer preview.") { pendingImages().count == index + 1 }
        }
        var twoDraftImages: [String] = []
        try waitUntil(timeout: .seconds(5), "Both pasted images persist as draft images.") {
            twoDraftImages = draftImages()
            return twoDraftImages.count == 2
        }
        try assert(twoDraftImages.first != twoDraftImages.last, "The two drafts differ.")
        let firstPendingID = String(try unwrap(pendingImages()[0].id).dropFirst("pending-chat-image-".count))
        let secondPendingID = String(try unwrap(pendingImages()[1].id).dropFirst("pending-chat-image-".count))
        try attach("Composer: two images attached, each with its own remove badge")
        try attachRegionScreenshot([try waitFor("pending-chat-images")], named: "Composer close-up: two attached images before removing the first")
        try click(waitFor("remove-pending-chat-image-\(firstPendingID)"))
        Thread.sleep(forTimeInterval: 1)
        try assert(try query("chat-image-full-size") == nil, "The first image's remove badge must not open the next image instead.")
        try waitUntil(timeout: .seconds(5), "The first image's remove badge removes it while another image is attached.") { pendingImages().count == 1 }
        try assert(try query("pending-chat-image-\(firstPendingID)") == nil, "The first image should be the one removed.")
        try assert(try query("pending-chat-image-\(secondPendingID)") != nil, "The later image stays attached.")
        try waitUntil(timeout: .seconds(5), "Removing the first image persists a draft with only the later image.") { draftImages() == [twoDraftImages[1]] }
        try attachRegionScreenshot([try waitFor("pending-chat-images")], named: "Composer close-up: the later image remains after removing the first")
        let pendingImage = try waitFor("pending-chat-image-\(secondPendingID)", timeout: .seconds(5))
        try click(pendingImage)
        let pendingFullSizeImage = try waitFor("chat-image-full-size", timeout: .seconds(5))
        try assert(pendingFullSizeImage.width > pendingImage.width, "The composer attachment viewer should be larger than its thumbnail.")
        let initialSheet = try activeWindowBounds()
        let zoomViewport = try waitFor("zoomable-chat-image")
        let fittedZoom = try waitFor("chat-image-zoom-level").label
        try attach("Image viewer - fitted")
        try click(pendingFullSizeImage)
        try assert(try waitFor("chat-image-full-size").width == pendingFullSizeImage.width,
                   "Clicking the image should keep its fitted scale.")
        func wheel(_ button: String, count: String = "4") throws {
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(zoomViewport.midX), String(zoomViewport.midY),
                                                "click", "--repeat", count, "--delay", "35", button])
        }
        try wheel("5")
        try waitUntil(timeout: .seconds(5), "Wheel down should shrink the image below its fitted size.") {
            guard let image = try? query("chat-image-full-size") else { return false }
            return image.height < pendingFullSizeImage.height - 10
        }
        try click(waitFor("fit-chat-image"))
        try wheel("4")
        try waitUntil(timeout: .seconds(5), "Wheel up should enlarge the fitted image.") {
            guard let image = try? query("chat-image-full-size") else { return false }
            return image.height > pendingFullSizeImage.height + 10
        }
        let zoomedImage = try waitFor("chat-image-full-size")
        try assert(try waitFor("chat-image-zoom-level").label != fittedZoom, "The displayed scale should change.")
        try wheel("7")
        try waitUntil(timeout: .seconds(5), "Horizontal scrolling should pan the zoomed image.") {
            guard let image = try? query("chat-image-full-size") else { return false }
            return image.left < zoomedImage.left
        }
        let verticalX = zoomViewport.right - 7
        let thumbY = zoomViewport.top + zoomViewport.height / 5
        let initialImageTop = try waitFor("chat-image-full-size").top
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(verticalX), String(thumbY), "mousedown", "1",
                                            "sleep", "0.2", "mousemove_relative", "--sync", "0", "80", "sleep", "0.2", "mouseup", "1"])
        try waitUntil(timeout: .seconds(5), "Dragging the vertical scrollbar should pan the zoomed image.") {
            guard let image = try? query("chat-image-full-size") else { return false }
            return image.top < initialImageTop - 10
        }
        try attach("Image viewer - wheel zoomed")
        try wheel("5")
        try waitUntil(timeout: .seconds(5), "Wheel down should reduce the rendered image size.") {
            guard let image = try? query("chat-image-full-size") else { return false }
            return image.height < zoomedImage.height - 10
        }
        try click(waitFor("fit-chat-image"))
        func dragBorder(_ id: String, dx: Int, dy: Int) throws {
            let edge = try waitFor(id)
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(edge.midX), String(edge.midY), "mousedown", "1",
                                                "sleep", "0.2", "mousemove_relative", "--sync", "--", String(dx), String(dy),
                                                "sleep", "0.2", "mouseup", "1"])
        }
        try dragBorder("chat-image-resize-right", dx: -70, dy: 0)
        try waitUntil(timeout: .seconds(5), "Dragging the right border should narrow the sheet.") {
            ((try? activeWindowBounds()[2]) ?? initialSheet[2]) < initialSheet[2] - 30
        }
        try assert(try waitFor("zoomable-chat-image").width < zoomViewport.width - 30, "The viewport should narrow with the sheet.")
        try assert(try waitFor("chat-image-full-size").width < pendingFullSizeImage.width - 30, "Fit should follow the viewport.")
        try dragBorder("chat-image-resize-bottom", dx: 0, dy: -60)
        try waitUntil(timeout: .seconds(5), "Dragging the bottom border should make the sheet shorter.") {
            ((try? activeWindowBounds()[3]) ?? initialSheet[3]) < initialSheet[3] - 25
        }
        try assert(try waitFor("zoomable-chat-image").height < zoomViewport.height - 25, "The viewport should shorten with the sheet.")
        try attach("Image viewer - resized")
        try click(waitFor("close-chat-image-viewer"))
        try click(waitFor("pending-chat-image-\(secondPendingID)"))
        try assert(try waitFor("chat-image-full-size").width == pendingFullSizeImage.width, "Reopening should start fitted.")
        try assert(Array(try activeWindowBounds()[2...3]) == Array(initialSheet[2...3]), "Reopening should restore the original size.")
        // A click on the window outside the viewer dismisses it, as the Close button does.
        let sheetFrame = try activeWindowBounds()
        let windowFrame = try windowBounds(excluding: sheetFrame)
        let outsidePoint = windowFrame[1] + windowFrame[3] - (sheetFrame[1] + sheetFrame[3]) > 24
            ? (windowFrame[0] + windowFrame[2] / 2, (sheetFrame[1] + sheetFrame[3] + windowFrame[1] + windowFrame[3]) / 2)
            : ((windowFrame[0] + sheetFrame[0]) / 2, sheetFrame[1] + sheetFrame[3] / 2)
        try assert(!(outsidePoint.0 >= sheetFrame[0] && outsidePoint.0 < sheetFrame[0] + sheetFrame[2]
                     && outsidePoint.1 >= sheetFrame[1] && outsidePoint.1 < sheetFrame[1] + sheetFrame[3]),
                   "The outside click point must miss the viewer: \(outsidePoint) in \(sheetFrame)")
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(outsidePoint.0), String(outsidePoint.1), "click", "1"])
        try waitForAbsence("chat-image-full-size", timeout: .seconds(5))
        try assert(try query("pending-chat-image-\(secondPendingID)") != nil, "Dismissing the viewer by an outside click leaves the attachment in place.")
        let freshImageTask = try cli(["task", "get", taskID])
        let persistedDraftImages = try unwrap(freshImageTask["draftImageDataURLs"] as? [String], "draft images")
        try assert(persistedDraftImages.count == 1, "The backlog task should persist its unsent image attachment.")
        try assert(persistedDraftImages[0].hasPrefix("data:image/png;base64,"), "The draft image is a PNG data URL.")
        let excessImageArguments = (0..<9).flatMap { _ in ["--image", image.path] }
        try assertCLIError(try runCLI(["task", "prompt", taskID, "--text", ""] + excessImageArguments, expectedStatus: 2), code: "invalid_argument")
        try assert(draftImages() == persistedDraftImages, "A rejected draft keeps the existing attachment.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Image conversation")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try click(waitFor("message-composer"))
        try type("What is shown in this screenshot?")
        try click(waitFor("send-message-button"))
        _ = try waitFor("ai-question-form-title", timeout: .seconds(10))
        let codexExecutable = URL(fileURLWithPath: try unwrap(codexFixtureExecutable))
        var pickedTurn: [String: Any] = [:]
        try waitUntil(timeout: .seconds(5), "The fixture should persist the sent text before the question response is inspected.") {
            pickedTurn = self.fixtureHistory(codexExecutable)
            return pickedTurn["userMessage"] as? String == "What is shown in this screenshot?"
        }
        try assert((pickedTurn["threadStartDeveloperInstructions"] as? String)?.contains("conversation present-image") == true,
                   "The agent should receive instructions for publishing images into chat.")
        try assert((pickedTurn["images"] as? [String])?.count == 1, "The fixture should receive the pasted image alongside the text prompt.")
        let pickedImage = try unwrap((pickedTurn["images"] as? [String])?.first)
        try assert(pickedImage.hasPrefix("data:image/png;base64,"), "The fixture should receive the image as a data URL.")
        try assert(pickedTurn["imageInputs"] as? [[String: String]] == [["type": "image", "url": pickedImage]], "The Codex request should use the tagged image URL payload.")
        var imageDiagnostics: [[String: Any]] = []
        try waitUntil(timeout: .seconds(5), "The visible attachment send should leave diagnostics.") {
            imageDiagnostics = (try? self.diagnosticEvents()) ?? []
            return !imageDiagnostics.isEmpty
        }
        try assert(!String(decoding: try JSONSerialization.data(withJSONObject: imageDiagnostics), as: UTF8.self).contains(pickedImage), "Diagnostics hold no image payload.")
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button"))
        try waitStatus(taskID, "Waiting Response", timeout: .seconds(10))
        // Playhouse names stored messages after its own turns, so read the IDs from the store.
        let firstMessages = try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []
        let imagePromptID = try unwrap(firstMessages.first {
            $0["role"] as? String == "user" && !($0["imageDataURLs"] as? [String] ?? []).isEmpty
        }?["id"] as? String, "image prompt")
        let firstAnswerID = try unwrap(firstMessages.first {
            $0["role"] as? String == "assistant" && $0["text"] as? String == "Answers received: Blue / fixture-secret."
        }?["id"] as? String, "first answer")
        let firstAnswer = try waitFor("assistant-message-\(firstAnswerID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: firstAnswer).contains("Answers received: Blue / fixture-secret."), "The answer renders: \(firstAnswer)")
        _ = try waitFor("user-message-\(imagePromptID)", timeout: .seconds(10))
        _ = try waitFor("chat-image-\(imagePromptID)-0", timeout: .seconds(10))

        let followupPrompt = "Continue using the earlier image as context."
        // A draft shows Send even while a turn runs, so wait for idle before typing it.
        try waitUntil(timeout: .seconds(10), "The first image turn should settle before the follow-up.") { try self.noTurnIsRunning() }
        try click(waitFor("message-composer"))
        try type(followupPrompt)
        try click(waitFor("send-message-button", timeout: .seconds(10)) { $0.enabled })
        _ = try waitFor("ai-question-form-title", timeout: .seconds(10))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button"))
        try waitUntil(timeout: .seconds(10), "The follow-up prompt should appear in the conversation.") { try self.transcriptMessage(followupPrompt) != nil }
        // Visible replies to hidden outcome reminders are assistant rows too, so match the answer itself.
        try waitUntil(timeout: .seconds(10), "The follow-up answer should render as its own assistant message.") {
            try self.queryAll("assistant-message-*", containing: "Answers received: Blue / fixture-secret.")
                .contains { $0.id != "assistant-message-\(firstAnswerID)" && ($0.id ?? "").count > "assistant-message-".count + 8 }
        }
        try assert(try revealWholeTranscript(), "The earlier image turn should load as the reader scrolls up.")
        try assert(try scrollTranscriptUntilExists("chat-image-\(imagePromptID)-0") != nil, "Refreshing history after another turn should keep the earlier image visible.")
        let refreshedUserMessages = (try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]] ?? []).filter { $0["role"] as? String == "user" }
        try assert(refreshedUserMessages.first?["imageDataURLs"] as? [String] == [pickedImage], "A fresh XPC history read should retain the earlier image after a later turn.")

        let agentCaption = "Agent generated screenshot"
        // A wide image makes the viewer's width depend on the sheet's own width.
        let wideAgentImage = dataDirectory.appendingPathComponent("agent-wide-image.png")
        try writeImage(wideAgentImage, width: 1600, height: 400)
        let agentImage = try cli(["conversation", "present-image", taskID, "--image", wideAgentImage.path, "--caption", agentCaption])
        try assert(agentImage["role"] as? String == "assistant", "A published image is an assistant message.")
        try assert(agentImage["text"] as? String == agentCaption, "The published image keeps its caption.")
        let agentDataURL = try unwrap((agentImage["imageDataURLs"] as? [String])?.first)
        try assert(agentDataURL.hasPrefix("data:image/png;base64,"), "The published image is a PNG.")
        try assert(Data(base64Encoded: String(agentDataURL.split(separator: ",", maxSplits: 1)[1])) == (try Data(contentsOf: wideAgentImage)),
                   "A published assistant image preserves the original file bytes.")
        let agentImageID = try unwrap(agentImage["id"] as? String)
        let agentJPEG = dataDirectory.appendingPathComponent("agent-chat-image.jpg")
        try writeImage(agentJPEG, width: 1, height: 1, format: "JPEG")
        let agentJPEGMessage = try cli(["conversation", "present-image", taskID, "--image", agentJPEG.path, "--caption", "Agent JPEG screenshot"])
        try assert((agentJPEGMessage["imageDataURLs"] as? [String])?.first?.hasPrefix("data:image/jpeg;base64,") == true, "The published JPEG is a JPEG data URL.")
        let agentJPEGID = try unwrap(agentJPEGMessage["id"] as? String)

        try click(waitFor("back-to-board-button"))
        try openTask(named: "Image conversation")
        try waitUntil(timeout: .seconds(10), "The agent image caption should appear as an assistant message after reopening.") { self.transcriptContains(agentCaption) }
        // An image out of sight loads as the reader scrolls to it (macOS reads off-screen rows too).
        try assert(try scrollTranscriptUntilExists("chat-image-\(agentImageID)-0") != nil,
                   "The specific agent-published image should render in its assistant message after reopening.")
        let agentJPEGThumbnail = try unwrap(try scrollTranscriptUntilExists("chat-image-\(agentJPEGID)-0"),
                                            "The specific agent-published JPEG should render in its assistant message after reopening.")
        // A 1×1 picture fills its 520×420 box at its aspect ratio, as macOS's aspect-fit frame
        // draws it, rather than a single pixel behind its button.
        try assert(agentJPEGThumbnail.width >= 300 && abs(agentJPEGThumbnail.width - agentJPEGThumbnail.height) <= 4,
                   "The 1×1 agent JPEG should fill its square thumbnail box: \(agentJPEGThumbnail.bounds)")
        try assert(try revealInConversation("chat-image-\(agentImageID)-0"), "The agent-published image should scroll into view before it is clicked.")
        let agentThumbnail = try waitFor("chat-image-\(agentImageID)-0", timeout: .seconds(5))
        try click(agentThumbnail)
        let agentFullSizeImage = try waitFor("chat-image-full-size", timeout: .seconds(5))
        try assert(agentFullSizeImage.width > agentThumbnail.width, "The viewer should display the assistant image larger than its transcript thumbnail.")
        try assert(agentFullSizeImage.width > 800, "The full-size viewer must stay large enough to be a real preview (\(agentFullSizeImage.bounds)).")
        try click(waitFor("close-chat-image-viewer"))
        try waitForAbsence("chat-image-full-size", timeout: .seconds(5))
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try FileManager.default.removeItem(atPath: codexExecutable.path + ".history")
        try createTaskFixture(title: "Pasted image conversation", roots: [fixture.primary.path])
        try openTask(named: "Pasted image conversation")
        let pastedTaskID = try self.taskID(named: "Pasted image conversation")

        let largeImage = dataDirectory.appendingPathComponent("large-clipboard.png")
        try writeImage(largeImage, width: 3000, height: 1500, random: true)
        let rawClipboardPNG = try Data(contentsOf: largeImage)
        try assert(rawClipboardPNG.count > 10_000_000, "The clipboard source PNG should exceed the encoded payload limit (\(rawClipboardPNG.count)).")
        // macOS pastes from its Edit menu; the GTK window has no menu bar, so the text view's own
        // paste shortcut takes the image-only clipboard.
        try setClipboardPNG(rawClipboardPNG)
        try click(waitFor("message-composer"))
        try keys("ctrl+v")
        // Decoding and re-encoding the oversized clipboard payload can delay the first accessible preview.
        _ = try waitFor("pending-chat-images", timeout: .seconds(25))
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("ai-question-form-title", timeout: .seconds(10))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button"))
        // Playhouse's outcome nudge can follow at once and push the answer out of the rendered rows.
        try waitUntil(timeout: .seconds(10), "The pasted image's answer should be in the transcript.") {
            try self.transcriptMessage("Answers received: Blue / fixture-secret.") != nil
                || self.transcriptScan { try self.transcriptMessage("Answers received: Blue / fixture-secret.") != nil }
        }
        let pastedPromptID = try unwrap((try cli(["conversation", "history", pastedTaskID])["messages"] as? [[String: Any]] ?? []).first {
            $0["role"] as? String == "user" && !($0["imageDataURLs"] as? [String] ?? []).isEmpty
        }?["id"] as? String, "pasted prompt")
        _ = try waitFor("user-message-\(pastedPromptID)", timeout: .seconds(10))
        _ = try waitFor("chat-image-\(pastedPromptID)-0", timeout: .seconds(10))
        // The answer's turn ends with an outcome nudge whose reply reloads the transcript; the
        // thumbnail is clicked once that has settled the task, after scrolling it into view.
        try waitStatus(pastedTaskID, "Waiting Response", timeout: .seconds(15))
        try assert(try revealInConversation("chat-image-\(pastedPromptID)-0"), "The pasted image should scroll into view before it is clicked.")
        let transcriptImage = try waitFor("chat-image-\(pastedPromptID)-0", timeout: .seconds(5))
        try click(transcriptImage)
        let fullSizeImage = try waitFor("chat-image-full-size", timeout: .seconds(5))
        try assert(fullSizeImage.name == "Full-size attached image" || fullSizeImage.label == "Full-size attached image", "The viewer is labeled: \(fullSizeImage)")
        try assert(fullSizeImage.width > transcriptImage.width, "The viewer should display the image larger than its transcript thumbnail.")
        try click(waitFor("close-chat-image-viewer"))
        try waitForAbsence("chat-image-full-size", timeout: .seconds(5))
        let pastedTurn = fixtureHistory(codexExecutable)
        try assert(pastedTurn["userMessage"] is NSNull, "The fixture should receive no text for the pasted image-only turn.")
        try assert((pastedTurn["images"] as? [String])?.count == 1, "The fixture should receive the pasted image.")
        let pastedImage = try unwrap((pastedTurn["images"] as? [String])?.first)
        try assert(pastedImage.hasPrefix("data:image/jpeg;base64,"), "An oversized clipboard image should be compressed and reach Codex as JPEG.")
        let pastedPayload = try unwrap(Data(base64Encoded: String(pastedImage.split(separator: ",", maxSplits: 1)[1])))
        try assert(pastedPayload.count <= 10_000_000, "The full-size clipboard image should fit the 10 MB payload limit.")
        try assert(pastedTurn["imageInputs"] as? [[String: String]] == [["type": "image", "url": pastedImage]], "Image-only requests should use the tagged image URL payload.")
        imageDiagnostics = try diagnosticEvents()
        try assert(imageDiagnostics.contains {
            $0["event"] as? String == "bridge.request.succeeded" && $0["command"] as? String == "conversation.send"
                && $0["argument.images.0.mime"] as? String == "image/jpeg"
        }, "The compressed image-only request should retain JPEG MIME metadata in diagnostics.")
        let serializedImageDiagnostics = String(decoding: try JSONSerialization.data(withJSONObject: imageDiagnostics), as: UTF8.self)
        try assert(!serializedImageDiagnostics.contains(pickedImage) && !serializedImageDiagnostics.contains(pastedImage), "Diagnostics hold no image payloads.")
        try attach("Chat sends picker text-and-image and pasted image-only messages")
    }

    // case-contract: test_claude_agent_image_published_during_active_turn | While a Claude Code turn is active in the app process, the agent's CLI/XPC image publication joins that active Claude transcript turn; after the provider finishes, history places the image before the later assistant answer, and reopening the conversation renders the exact published image. Codex records the same active-turn attribution in the shared store, covered by test_codex_agent_image_published_during_active_turn.
    func test_claude_agent_image_published_during_active_turn() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-active-image")
        try? FileManager.default.removeItem(atPath: executable.path + ".history")
        let ready = executable.path + ".image-turn-ready"
        let release = URL(fileURLWithPath: executable.path + ".image-turn-release")
        try? FileManager.default.removeItem(atPath: ready)
        try? FileManager.default.removeItem(at: release)
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Claude active image", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        try openTask(named: "Claude active image")
        try click(waitFor("message-composer", timeout: .seconds(10)) { $0.enabled })
        try type("Please publish-image-during-active-turn.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "The Claude fixture should hold the app-owned turn before answering.") { self.fileExists(ready) }

        let image = dataDirectory.appendingPathComponent("active-agent-image.png")
        try Self.onePixelPNG.write(to: image)
        let published = try cli(["conversation", "present-image", taskID, "--image", image.path, "--caption", "During Claude turn"])
        let imageID = try unwrap(published["id"] as? String, "image ID")
        try Data("Release Claude's turn.\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(20), "Claude's answer shows after the image.") { self.transcriptContains("Claude answer after the image.") }

        let messages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]], "messages")
        let imageIndex = try unwrap(messages.firstIndex { $0["id"] as? String == imageID }, "image index")
        let answerIndex = try unwrap(messages.firstIndex { $0["text"] as? String == "Claude answer after the image." }, "answer index")
        try assert(imageIndex < answerIndex, "The active-turn image should precede Claude's answer in the durable transcript.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Claude active image")
        _ = try waitFor("chat-image-\(imageID)-0", timeout: .seconds(10))
    }

    // case-contract: test_claude_large_image_message_reaches_idle_agent | A Claude Code agent that has answered initialize and gone idle receives a user message carrying a screenshot larger than its input FIFO's buffer: the send completes with Claude's answer, the agent receives the whole image, the user message keeps that image when history is read over a fresh CLI/XPC connection and when the conversation is reopened, and a later text turn in the same conversation still completes. Claude Code's runtime, like the kqueue-reading fixture, is never woken by one oversized blocking write, so such a message must reach it without freezing the daemon. Codex agents talk over a socket and are not affected.
    func test_claude_large_image_message_reaches_idle_agent() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-large-image")
        try? FileManager.default.removeItem(atPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Claude screenshot", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        try openTask(named: "Claude screenshot")

        // Random pixels barely compress, so the pasted screenshot is far larger than a FIFO's buffer.
        let screenshot = dataDirectory.appendingPathComponent("large-screenshot.png")
        try writeImage(screenshot, width: 160, height: 160, random: true)
        let composer = try waitFor("message-composer", timeout: .seconds(10)) { $0.enabled }
        try setClipboardPNG(try Data(contentsOf: screenshot))
        try click(composer)
        try keys("ctrl+v")
        _ = try waitFor("pending-chat-images", timeout: .seconds(5))
        try type("Describe this screenshot.")
        try attach("Large screenshot ready to send to an idle Claude agent")
        try click(waitFor("send-message-button"))
        // The send starts a fresh agent that answers initialize and goes idle before the message
        // arrives; a single blocking write of the message would leave every conversation frozen.
        try waitUntil(timeout: .seconds(20), "Claude's answer to the screenshot message should appear.") { try self.transcriptMessage("OK.") != nil }

        let messages = try unwrap(try cli(["conversation", "history", taskID])["messages"] as? [[String: Any]], "messages")
        let userMessage = try unwrap(messages.first { $0["role"] as? String == "user" && $0["text"] as? String == "Describe this screenshot." }, "user message")
        let messageID = try unwrap(userMessage["id"] as? String)
        let imageURLs = try unwrap(userMessage["imageDataURLs"] as? [String], "image URLs")
        try assert(imageURLs.count == 1, "A fresh CLI/XPC read keeps the screenshot on the user message.")
        let encoded = try unwrap(imageURLs.first?.split(separator: ",", maxSplits: 1).last, "encoded image")
        try assert(encoded.count > 64 * 1024, "The screenshot must not fit in a FIFO's buffer (\(encoded.count)).")
        let turns = fixtureHistoryTurns(executable)
        let imageTurn = try unwrap(turns.last { ($0["userText"] as? String)?.hasSuffix("Describe this screenshot.") == true }, "image turn")
        let received = try unwrap(imageTurn["images"] as? [[String: Any]], "received images")
        try assert(received.count == 1, "Claude Code receives one image.")
        try assert(received.first?["base64Length"] as? Int == encoded.count, "Claude Code should receive the whole image.")
        _ = try waitFor("chat-image-\(messageID)-0", timeout: .seconds(10))
        try attach("Claude answered the large screenshot message")

        // Reopen while the screenshot turn is still the latest: a reopened conversation renders
        // from its newest user turn, and older turns page in on scroll.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Claude screenshot")
        _ = try waitFor("chat-image-\(messageID)-0", timeout: .seconds(10))
        try attach("Reopened conversation keeps the screenshot")

        try click(waitFor("message-composer", timeout: .seconds(10)) { $0.enabled })
        try type("Thanks, that is all.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "A later text turn in the same conversation should still complete.") {
            try self.transcriptBubbles(containing: "OK.").filter { ($0.id ?? "").hasPrefix("assistant-message-") }.count >= 2
        }
        try attach("A later text turn completes after the screenshot")
    }
}

extension LinuxUIFixture {
    static let cases16: [String: LinuxUICase] = [
        "test_conversation_steers_and_queues_active_turn": { try $0.test_conversation_steers_and_queues_active_turn() },
        "test_queued_follow_up_edits_and_enters_conversation_at_dispatch": { try $0.test_queued_follow_up_edits_and_enters_conversation_at_dispatch() },
        "test_conversation_sends_image_attachments": { try $0.test_conversation_sends_image_attachments() },
        "test_claude_agent_image_published_during_active_turn": { try $0.test_claude_agent_image_published_during_active_turn() },
        "test_claude_large_image_message_reaches_idle_agent": { try $0.test_claude_large_image_message_reaches_idle_agent() },
    ]
}

extension LinuxUIFixture {
    // case-contract: test_queued_follow_up_edits_and_enters_conversation_at_dispatch | A queued follow-up's row shows its Steer, Edit, Copy and Remove actions directly, with no more-actions menu, and Copy puts its text on the clipboard. Edit opens the row's text in place: Escape keeps the original, Return on blank text without an image keeps the editor open with Save disabled and saves nothing, and Return saves the change. CLI/XPC queue-edit replaces the trimmed text across fresh reads while keeping the follow-up's ID, place in the queue, state and attached image; blank text without an image, a missing --message, an unknown ID and a follow-up already being delivered are rejected and leave the queue unchanged. When the turn it waited for ends, the edited follow-up is delivered as its own turn: the provider receives the edited text and never the original or a removed follow-up, and its message enters the conversation as soon as it is recorded, while the provider still holds its turn and before any reply to it: the send's stream announces it with a queued_message_started event carrying its ID, edited text and image, after the earlier turn's answer, and the window shows its bubble in place of its row.
    func test_queued_follow_up_edits_and_enters_conversation_at_dispatch() throws {
        let sharedFixture = fixture.root.appendingPathComponent("codex-fixture-steer-queue-serial-success-wait")
        try assert(FileManager.default.isExecutableFile(atPath: sharedFixture.path), "The UI runner should prepare the held-turn Codex fixture.")
        let marker = { (suffix: String) in sharedFixture.path + ".\(suffix)" }
        func writeMarker(_ suffix: String) throws { try "\(suffix)\n".write(toFile: marker(suffix), atomically: true, encoding: .utf8) }
        for suffix in ["resolve-ready", "resolve-continue", "serial-first-turn", "serial-second-turn-started", "history", "reject-next-steer",
                       "hold-next-queued-turn", "queued-turn-ready", "queued-turn-release", "fail-next-turn-start", "steers-received"] {
            try? FileManager.default.removeItem(atPath: marker(suffix))
        }
        codexFixtureExecutable = sharedFixture.path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Queued follow-up edits", roots: [fixture.primary.path])
        try openTask(named: "Queued follow-up edits")
        let taskID = try taskID(named: "Queued follow-up edits")
        let originalText = "Check the queue before editing."
        let editedText = "Check the edited queue instead."
        let laterText = "Remove this later follow-up."
        func queue() -> [[String: Any]] { ((try? runCLI(["conversation", "queue-list", taskID]))?["result"] as? [[String: Any]]) ?? [] }
        func rowText(_ id: String) -> String? {
            ((try? query("queued-message-text-\(id)")) ?? nil).map { $0.value ?? accessibleLabelOrValue(of: $0) }
        }

        try waitUntil(timeout: .seconds(15), "Conversation history should finish loading before the composer is used.") { try self.modelPrompt() != nil }
        try click(waitFor("message-composer", timeout: .seconds(15)) { $0.enabled })
        try type("Hold this turn while the queue is edited.")
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(15), "The fixture should hold the first turn.") { self.fileExists(marker("resolve-ready")) }
        try click(waitFor("message-composer"))
        try type(originalText)
        try click(waitFor("composer-queue-message-button"))
        try waitUntil(timeout: .seconds(10), "Queue should save the follow-up.") { queue().contains { $0["text"] as? String == originalText } }
        let queuedID = try unwrap(queue().first { $0["text"] as? String == originalText }?["id"] as? String)
        let laterID = try unwrap(try cli(["conversation", "queue", taskID, "--message", laterText])["id"] as? String)

        // The row shows its actions directly.
        _ = try waitFor("queued-message-text-\(laterID)", timeout: .seconds(10))
        for action in ["steer", "edit", "copy", "remove"] {
            try assert(try query("\(action)-queued-message-\(queuedID)") != nil, "The row should show its \(action) action directly.")
        }
        try assert(try query("queued-message-more-\(queuedID)") == nil, "Row actions replace the more-actions menu.")
        try attach("Queued follow-up row actions", elementID: "queued-follow-ups")

        try setClipboard("")
        try click(waitFor("copy-queued-message-\(queuedID)"))
        try waitUntil(timeout: .seconds(5), "Copy should put the follow-up's text on the clipboard.") { try self.clipboard == originalText }

        // Escape leaves the row's text as it was.
        try click(waitFor("edit-queued-message-\(laterID)"))
        try click(waitFor("queued-message-edit-field-\(laterID)", timeout: .seconds(5)))
        try keys("End")
        try type(" discarded")
        try keys("Escape")
        try waitForAbsence("queued-message-edit-field-\(laterID)", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "Escape should keep the original text.") { rowText(laterID) == laterText }

        // Return saves the edit in place.
        try click(waitFor("edit-queued-message-\(queuedID)"))
        let field = try waitFor("queued-message-edit-field-\(queuedID)", timeout: .seconds(5))
        try assert((field.text ?? field.value) == originalText, "The editor should start from the follow-up's text: \(field)")
        try assert(try query("save-queued-message-edit-\(queuedID)") != nil && query("cancel-queued-message-edit-\(queuedID)") != nil,
                   "The editor offers Save and Cancel.")
        try click(field)
        try keys("ctrl+a", "BackSpace", "Return")
        try waitUntil(timeout: .seconds(5), "Save should be disabled for blank text without an image.") {
            try self.query("save-queued-message-edit-\(queuedID)")?.enabled == false
        }
        try assert(try query("queued-message-edit-field-\(queuedID)") != nil, "Return on blank text should keep the editor open.")
        try assert(queue().first { $0["id"] as? String == queuedID }?["text"] as? String == originalText, "A blank edit saves nothing.")
        try type(editedText)
        try attach("Queued follow-up being edited", elementID: "queued-follow-ups")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Return should save the edited text in the row.") { rowText(queuedID) == editedText }
        try assert(queue().map { [$0["id"] as? String, $0["text"] as? String] } == [[queuedID, editedText], [laterID, laterText]],
                   "The edit persists in the follow-up's place in the queue.")

        try click(waitFor("remove-queued-message-\(laterID)"))
        try waitForAbsence("queued-message-text-\(laterID)", timeout: .seconds(5))

        // The edited follow-up enters the conversation while the provider still holds its turn.
        try writeMarker("hold-next-queued-turn")
        try writeMarker("resolve-continue")
        try waitUntil(timeout: .seconds(20), "The edited follow-up should start its own turn.") { self.fileExists(marker("queued-turn-ready")) }
        try waitUntil(timeout: .seconds(5), "The delivered follow-up should enter the conversation before its turn replies.") {
            try self.userBubbles(labeled: editedText).count == 1
        }
        try assert(try query("queued-message-text-\(queuedID)") == nil, "Its bubble takes the place of its row.")
        try attach("Delivered follow-up in the conversation while its turn is held")
        try writeMarker("queued-turn-release")
        try waitUntil(timeout: .seconds(20), "The delivered follow-up should leave the queue.") { queue().isEmpty }
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        // The finished turn's history replaces the streamed bubble with the stored one; AT-SPI can
        // show both rows, or neither, while GTK swaps them, so the count is read once that settles.
        var delivered: [AccessibleElement] = []
        let settled = (try? waitUntil(timeout: .seconds(10)) {
            delivered = try self.userBubbles(labeled: editedText)
            return delivered.count == 1
        }) != nil
        try assert(settled, "The delivered follow-up appears once: \(delivered)")
        try assert(try userBubbles(labeled: originalText).isEmpty, "The original text never enters the conversation.")
        try assert(try userBubbles(labeled: laterText).isEmpty, "A removed follow-up never enters the conversation.")
    }
}
