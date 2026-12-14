import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Linux versions of the macOS helpers the Cases11 and Cases12 ports use.
extension LinuxUIFixture {
    /// A one-pixel PNG, as the macOS cases' `NSBitmapImageRep` of one pixel.
    static let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    /// Puts a PNG on the clipboard, as the macOS cases' `NSPasteboard.general.setData(_:forType: .png)`.
    /// xclip keeps running to serve the selection, as in `setClipboard`.
    func setClipboardPNG(_ png: Data) throws {
        let file = artifacts.appendingPathComponent("clipboard-\(UUID().uuidString.prefix(8)).png")
        try png.write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xclip")
        process.arguments = ["-selection", "clipboard", "-t", "image/png", "-i", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        Thread.sleep(forTimeInterval: 0.3)
    }

    /// Pastes `text` into the focused composer, as the macOS `pasteText(_:into:)`.
    /// GTK reads the clipboard asynchronously, so this waits for the text to arrive before a
    /// following key can overtake it.
    func pasteText(_ text: String, into element: AccessibleElement) throws {
        try setClipboard(text)
        try click(element)
        try keys("ctrl+v")
        try waitUntil(timeout: .seconds(10), "The pasted text arrives.") {
            (try self.query(element.id ?? "message-composer")?.text ?? "").contains(text)
        }
    }

    /// Types `text` and sends it, as the macOS `sendFromComposer`: a stopped response keeps
    /// Continue as the composer's button even with a draft, and Continue sends its own message,
    /// so Return sends what was typed. (The Linux `sendFromComposer` presses Continue instead.)
    func sendTypedFromComposer(_ text: String) throws {
        let composer = try waitFor("message-composer", timeout: .seconds(15))
        try waitForConversationLoad()
        try click(composer)
        try type(text)
        if let send = try? waitFor("send-message-button", timeout: .seconds(3)) {
            try click(send)
        } else {
            try keys("Return")
        }
    }

    /// The screen rectangle of the character `offset` from the start of text control `id` (from
    /// its end when negative). A GtkTextView scrolls its text inside its own allocation, so where
    /// its document lies (macOS reads the moving document view's frame) shows through its text.
    func characterBounds(_ id: String, offset: Int) throws -> [Int] {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id, "--character-extents", String(offset),
        ])
        let rect = ((try? JSONSerialization.jsonObject(with: data)) as? [NSNumber])?.map(\.intValue) ?? []
        guard rect.count == 4 else { throw LinuxUITestFailure(message: "No character extents for \(id) at \(offset): \(String(decoding: data, as: UTF8.self))") }
        return rect
    }

    /// The model prompt above an empty conversation, as the macOS `modelPrompt()`.
    func modelPrompt() throws -> AccessibleElement? {
        try query("model-prompt")
    }

    func draftStateSummary(_ id: String) -> String {
        let record = (try? taskRecord(id: id)) ?? nil
        return "status=\(String(describing: record?["status"])) hasUnsentDraft=\(String(describing: record?["hasUnsentDraft"])) savedPrompt=\(String(describing: record?["savedPrompt"])) pending=\(String(describing: record?["pendingSubmittedPrompt"]))"
    }

    /// Every daemon process that logged to `service`'s socket log, as the macOS `daemonLogProcessIDs`.
    func daemonLogProcessIDs(service: String) throws -> Set<Int> {
        let digest = String(decoding: try command("/usr/bin/python3", [
            "-c", "import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:32])", service,
        ]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var logs = ["/tmp/playhouse-bridge/\(getuid())/\(digest).sock.log"]
        if let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"], runtime.hasPrefix("/") {
            logs.insert("\(runtime)/playhouse/\(digest).sock.log", at: 0)
        }
        let text = logs.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.joined(separator: "\n")
        let pattern = try NSRegularExpression(pattern: #"playhouse-daemon\[(\d+)\]"#)
        return Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).flatMap { Int(text[$0]) }
        })
    }

    /// Picks `provider` from the composer's provider menu after a Stop and waits for it to save,
    /// as the macOS `switchProviderAfterStop`.
    func switchProviderAfterStop(taskID: String, provider: String, afterSelection: () throws -> Void = {}) throws {
        let menu = try waitFor("conversation-provider-menu", timeout: .seconds(5)) { $0.enabled }
        try click(menu)
        let choice = try waitFor("conversation-provider-\(provider)", timeout: .seconds(5))
        try assertMenuRowsUnique(around: "conversation-provider-\(provider)")
        try click(choice)
        try moveMouseAway()
        try afterSelection()
        try waitUntil(timeout: .seconds(15), "Selecting a different provider should save after Stop even without a terminal event.") {
            (try? self.taskRecord(id: taskID)?["conversationProvider"] as? String) == provider
        }
        try attach("Switched to \(provider) after Stop")
        try attach("Provider after Stop", elementID: "conversation-provider-menu")
    }

    /// Stops a thinking turn and checks the window, the store and the daemon's runtime, as the
    /// macOS `exerciseStopDuringThinking`.
    func exerciseStopDuringThinking(provider: String, title: String) throws {
        let task = try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
        ])
        let taskID = try unwrap(task["id"] as? String)
        let fixtureName = provider == "codex" ? "codex-fixture-hold-interrupt" : "claude-fixture-ui"
        let executable = fixture.root.appendingPathComponent(fixtureName).path
        let ready = executable + ".interrupt-ready"
        let received = executable + ".interrupt-received"
        let release = URL(fileURLWithPath: executable + ".interrupt-release")
        let ackOnly = executable + ".stop-ack-only"
        // A launch case that failed midway on the same fixture can leave a hold marker behind.
        clearLaunchMarkers(executable)
        touch(ackOnly)
        defer { try? FileManager.default.removeItem(atPath: ackOnly) }
        // Earlier cases share this fixture; its saved turns would renumber this turn's items.
        if provider == "codex" { try? FileManager.default.removeItem(atPath: executable + ".history") }
        codexFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-hold-interrupt").path
        claudeFixtureExecutable = fixture.root.appendingPathComponent("claude-fixture-ui").path

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        let composer = try waitFor("message-composer", timeout: .seconds(10))
        try click(composer)
        try type("Hold until stopped.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "\(provider) should be actively thinking before Stop is clicked.") { self.fileExists(ready) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The thinking turn keeps the task In Progress")
        let threadKey = provider == "codex" ? "codexThreadID" : "claudeSessionID"
        let threadID = try unwrap(try taskRecord(id: taskID)?[threadKey] as? String, "The thinking \(provider) turn should have a native conversation ID.")
        let thinking = try cli(["conversation", "runtime"])
        try assert((thinking["activeThreadIDs"] as? [String] ?? []).contains(threadID), "The daemon should report the window's thinking turn as active.")
        try assert((thinking["interruptibleThreadIDs"] as? [String] ?? []).contains(threadID), "The daemon should report the window's thinking turn as interruptible.")

        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10))
        let stopActivity = "codex-activity-disclosure"
        _ = try waitFor(stopActivity, timeout: .seconds(10)) { $0.value == "Expanded, down chevron" }
        _ = try waitFor("codex-activity-thinking", timeout: .seconds(10))
        let stop = try waitFor("pause-response-button", timeout: .seconds(10)) { $0.enabled }
        try click(stop)
        // The window shows the stop at once, while the provider still holds its acknowledgment.
        _ = try waitFor("continue-response-button", timeout: .seconds(2))
        try assert(try query("pause-response-button") == nil, "Stop should be gone as soon as it is clicked.")
        try attach("Stop shows at once before \(provider) acknowledges")
        try attach("The Continue button before \(provider) acknowledges", elementID: "continue-response-button")
        try waitUntil(timeout: .seconds(5), "The task should move to Waiting Response immediately after Stop.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response"
        }
        try waitUntil(timeout: .seconds(10), "\(provider) should receive its native interrupt.") { self.fileExists(received) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The task should move before the provider acknowledges the interrupt.")
        let nextProvider = provider == "codex" ? "claude" : "codex"
        try switchProviderAfterStop(taskID: taskID, provider: nextProvider) {
            try waitUntil(timeout: .seconds(4), "The switch request should reach the daemon before interrupt acknowledgment.") {
                ((try? self.diagnosticEvents()) ?? []).contains {
                    $0["event"] as? String == "bridge.request.started" && $0["command"] as? String == "conversation.provider.set"
                }
            }
            try Data("acknowledge interrupt\n".utf8).write(to: release)
        }
        try waitUntil(timeout: .seconds(10), "Send and Stop clicks correlate with daemon outcomes.") {
            let events = (try? self.diagnosticEvents()) ?? []
            let actions = [("send", "send-message-button"), ("stop", "pause-response-button")].compactMap { kind, control -> String? in
                guard let input = events.first(where: {
                    $0["event"] as? String == "ui.interaction.started" &&
                    ($0["control"] as? String)?.hasSuffix(control) == true &&
                    $0["kind"] as? String == kind && $0["taskID"] as? String == taskID &&
                    $0["disabled"] as? String == "false" && $0["inputSource"] is String && $0["view"] is String
                }), let actionID = input["actionID"] as? String,
                    let bridgeStart = events.first(where: {
                        $0["event"] as? String == "bridge.request.started" &&
                        $0["command"] as? String == "conversation.\(kind)" &&
                        $0["actionID"] as? String == actionID && $0["argument.taskID"] as? String == taskID
                    }), let requestID = bridgeStart["requestID"] as? String else { return nil }
                return events.contains {
                    $0["requestID"] as? String == requestID && $0["actionID"] as? String == actionID &&
                    ["bridge.request.succeeded", "bridge.request.failed"].contains($0["event"] as? String ?? "") &&
                    $0["durationMilliseconds"] is String
                } ? actionID : nil
            }
            return Set(actions).count == 2
        }
        let recorded = try String(contentsOf: dataDirectory.appendingPathComponent("Diagnostics.jsonl"), encoding: .utf8)
        try assert(!recorded.contains("Hold until stopped."), "Diagnostics omit the submitted text")
        try click(waitFor("back-to-board-button"))
        try assertTaskVisible(title, inColumn: "Waiting Response")
        try openTask(named: title)
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The stopped task stays Waiting Response")
        try assert(try taskRecord(id: taskID)?["statusMessage"] as? String == nil, "A user-requested stop should not leave a failure reason.")
        // A user-initiated Stop settles with no final answer and no Blocked reason; the
        // fixture's reported activity keeps the section mounted, just folded.
        _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10)) { $0.value == "Collapsed, right chevron" }
        let settled = try cli(["conversation", "runtime"])
        try assert(!(settled["activeThreadIDs"] as? [String] ?? []).contains(threadID), "A stopped turn is no longer active in the daemon.")
        try assert((settled["interruptedThreadIDs"] as? [String] ?? []).contains(threadID), "The daemon should remember that the window paused the turn.")
        if provider == "codex" {
            try relaunchApp()
            try openTask(named: title)
            let storedHistory = try cli(["conversation", "history", taskID])
            let promptID = try unwrap((storedHistory["messages"] as? [[String: Any]] ?? [])
                .first { $0["role"] as? String == "user" }?["id"] as? String, "stored prompt")
            _ = try waitFor("message-time-\(promptID)", timeout: .seconds(10))
            try attach("Interrupted Codex message timestamp")
            try attach("Interrupted Codex timestamp detail", elementID: "message-time-\(promptID)")
        }
    }
}
