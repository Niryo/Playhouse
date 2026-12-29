import AppKit
import Darwin
import QuartzCore
import SwiftUI
import PlayhouseCore
import PlayhouseViews
import PlayhouseAtoms
import PlayhouseUI

#if PLAYHOUSE_TRANSCRIPT_BENCHMARK
/// A development benchmark of the transcript's reply rendering, run by
/// `scripts/benchmark-transcript.sh`; it is not a product feature. It is compiled only when that
/// script builds the app with the PLAYHOUSE_TRANSCRIPT_BENCHMARK condition, never into a shipped
/// build, and runs only when the `PLAYHOUSE_TRANSCRIPT_BENCHMARK` variable names a JSON file to
/// write. It renders a deterministic long
/// conversation (`fixture`) through the transcript's reply body (`replyBody`) in its own window,
/// then measures opening it, laying all of it out, scrolling it from top to bottom, and streaming
/// a long reply into it at several transcript lengths, and exits. Frames are driven by a 60 Hz
/// timer that forces layout and drawing, so a frame's work is timed directly; a hitch is a frame
/// whose work exceeds the 16.7 ms budget. Main-thread time is the time the main run loop spends awake.
@MainActor
enum TranscriptBenchmark {
    /// The app's store and models, which the real conversation view reads (`realTranscript`).
    static var appEnvironment: (container: PlayhouseModelContainer, runtime: ConversationRuntimeModel, plugins: PluginRegistry)?

    static func runIfRequested() {
        guard let output = ProcessInfo.processInfo.environment["PLAYHOUSE_TRANSCRIPT_BENCHMARK"], !output.isEmpty else { return }
        let runner = Runner(outputPath: output)
        Runner.current = runner
        // After the launch's own windows have settled, so their first layout isn't measured.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { runner.start() }
    }

    struct Message: Identifiable {
        let id: String
        let isUser: Bool
        var text: String
    }

    @Observable
    final class Model {
        var messages: [Message]
        init(messages: [Message]) { self.messages = messages }
    }

    /// The transcript's reply body, as `TaskConversationView.assistantMarkdown` builds it, with
    /// no comments or side chats on it.
    static func replyBody(_ text: String, id: String) -> some View {
        AtomMarkdown(
            props: MarkdownProps(text: text, size: Double(TaskConversationView.transcriptTextSize), selectable: true),
            host: MarkdownTextHost(slot: id, identifierPrefix: "assistant-markdown", opensAnyLink: true, blocksAreGroups: true)
        )
    }

    struct TranscriptView: View {
        let model: Model
        let lazy: Bool

        var body: some View {
            ScrollView {
                Group {
                    if lazy {
                        LazyVStack(alignment: .leading, spacing: 18) { rows }.padding(20)
                    } else {
                        VStack(alignment: .leading, spacing: 18) { rows }.padding(20)
                    }
                }
                // As the transcript's own scroll view does.
                .hoverRevealScrollers()
            }
            .background(WorkspaceTheme.windowBackground)
        }

        private var rows: some View {
            ForEach(model.messages) { message in
                if message.isUser {
                    HStack(spacing: 0) {
                        Spacer(minLength: 70)
                        SelectableAnnotationText(text: message.text, highlightedRanges: [], onSelection: { _, _, _ in })
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .background(WorkspaceTheme.inputBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(maxWidth: 620, alignment: .trailing)
                    }
                } else {
                    HStack(spacing: 0) {
                        TranscriptBenchmark.replyBody(message.text, id: message.id)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(WorkspaceTheme.conversationText)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 11)
                            .background(WorkspaceTheme.panelBackground, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("assistant-message-\(message.id)")
                            .frame(maxWidth: 620, alignment: .leading)
                        Spacer(minLength: 70)
                    }
                }
            }
        }
    }

    // MARK: Fixture

    /// `turns` user prompts, each answered by a reply that mixes prose, lists, headings, quotes,
    /// tables and large code blocks; every 50th reply, from the 26th, runs past 20,000 characters.
    static func fixture(turns: Int, idPrefix: String = "m") -> [Message] {
        var messages: [Message] = []
        for turn in 0..<turns {
            messages.append(Message(id: "\(idPrefix)-u\(turn)", isUser: true,
                                    text: "Turn \(turn): please \(verbs[turn % verbs.count]) the \(nouns[turn % nouns.count]) and explain what changed."))
            messages.append(Message(id: "\(idPrefix)-a\(turn)", isUser: false, text: reply(turn)))
        }
        return messages
    }

    private static let verbs = ["review", "refactor", "profile", "document", "test", "simplify", "trace"]
    private static let nouns = ["transcript layout", "scroll controller", "history loader", "plugin registry", "token stats", "composer"]

    static func paragraph(_ seed: Int) -> String {
        let noun = nouns[seed % nouns.count]
        return "The **\(noun)** keeps its state in `\(noun.replacingOccurrences(of: " ", with: "_"))Model`, and each update re-renders "
            + "only the rows whose inputs changed. See [the design notes](https://example.com/notes/\(seed)) for why the cache is keyed "
            + "by message ID, and *why* a streaming reply replaces its own entry instead of adding one for every partial text it passes through."
    }

    static func codeBlock(_ seed: Int, lines: Int) -> String {
        var code = ["```swift", "struct Example\(seed) {"]
        for line in 0..<lines {
            code.append("    let value\(line) = compute(\(line), seed: \(seed)) // keeps line \(line) of the sample long enough to wrap")
        }
        code.append("}")
        code.append("```")
        return code.joined(separator: "\n")
    }

    static func reply(_ turn: Int) -> String {
        if turn % 50 == 25 { return longReply(turn) }
        switch turn % 5 {
        case 0:
            return [paragraph(turn), paragraph(turn + 1), paragraph(turn + 2)].joined(separator: "\n\n")
        case 1:
            let bullets = (0..<8).map { "- Item \($0) of turn \(turn): `step\($0)` updates the \(nouns[($0 + turn) % nouns.count])." }
            let numbered = (1...5).map { "\($0). Then verify **case \($0)** with the focused test." }
            return (["## Plan for turn \(turn)", paragraph(turn)] + [bullets.joined(separator: "\n"), numbered.joined(separator: "\n")])
                .joined(separator: "\n\n")
        case 2:
            return [paragraph(turn), codeBlock(turn, lines: 40), paragraph(turn + 3)].joined(separator: "\n\n")
        case 3:
            let rows = (0..<6).map { "| Case \($0) | \(nouns[$0 % nouns.count]) | \($0 % 2 == 0 ? "Passed" : "Pending") |" }
            return (["> Note: turn \(turn) quotes the earlier answer, which still holds for the \(nouns[turn % nouns.count]).",
                     "| Case | Area | Status |\n| --- | --- | --- |\n" + rows.joined(separator: "\n"),
                     "---", paragraph(turn)]).joined(separator: "\n\n")
        default:
            return ["### Details", paragraph(turn), codeBlock(turn, lines: 80),
                    (0..<4).map { "- Follow-up \($0)" }.joined(separator: "\n")].joined(separator: "\n\n")
        }
    }

    static func longReply(_ turn: Int) -> String {
        var sections: [String] = []
        var section = 0
        while sections.joined(separator: "\n\n").count < 24_000 {
            sections.append("## Section \(section) of turn \(turn)")
            sections.append(paragraph(turn + section))
            sections.append(paragraph(turn + section + 1))
            sections.append((0..<6).map { "- Point \($0) in section \(section): `value\($0)` holds." }.joined(separator: "\n"))
            if section % 3 == 2 { sections.append(codeBlock(turn + section, lines: 20)) }
            section += 1
        }
        return sections.joined(separator: "\n\n")
    }

    /// The reply streamed token by token: prose, a list and a code block, as a long answer runs.
    static let streamedReply: String = {
        var parts: [String] = []
        for index in 0..<6 {
            parts.append("### Step \(index)")
            parts.append(paragraph(index))
            parts.append((0..<4).map { "- Check \($0) of step \(index) passes." }.joined(separator: "\n"))
            if index % 2 == 1 { parts.append(codeBlock(index, lines: 8)) }
        }
        return parts.joined(separator: "\n\n")
    }()

    // MARK: Measuring

    /// The main run loop's awake time, accumulated between `reset` calls.
    @MainActor
    final class BusyMeter {
        private(set) var busy: Double = 0
        private var wokeAt: Double?
        private var observer: CFRunLoopObserver?

        init() {
            observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0
            ) { [weak self] _, activity in
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    self.wokeAt = now
                } else if let wokeAt = self.wokeAt {
                    self.busy += now - wokeAt
                    self.wokeAt = nil
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        /// The time awake since the last reset, counting the current wake up to now.
        func take() -> Double {
            let now = CACurrentMediaTime()
            var total = busy
            if let wokeAt { total += now - wokeAt; self.wokeAt = now }
            busy = 0
            return total
        }

        deinit { if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) } }
    }

    static func footprintMB() -> (current: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }

    /// The calling thread's CPU time, user and system, in milliseconds: unlike wall time, it
    /// doesn't grow when other processes compete for the machine.
    static func threadCPUms() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        func ms(_ time: time_value_t) -> Double { Double(time.seconds) * 1000 + Double(time.microseconds) / 1000 }
        return ms(info.user_time) + ms(info.system_time)
    }

    static func summary(_ values: [Double]) -> [String: Double] {
        guard !values.isEmpty else { return [:] }
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))] }
        return ["count": Double(values.count), "mean": values.reduce(0, +) / Double(values.count),
                "median": percentile(0.5), "p95": percentile(0.95), "p99": percentile(0.99), "max": sorted.last ?? 0]
    }

    @MainActor
    final class Runner: NSObject {
        static var current: Runner?
        let outputPath: String
        var results: [String: Any] = [:]
        // A non-frontmost benchmark process otherwise enters App Nap after
        // about 30 seconds, coalescing timers and throttling the UI thread.
        private let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Measure interactive transcript latency")
        let meter = BusyMeter()
        var window: NSWindow?
        var frameTimer: Timer?
        var lastOpenCPUStart: Double = 0
        var lastOpenCPUms: Double = 0
        var onFrame: (() -> Void)?

        init(outputPath: String) { self.outputPath = outputPath }

        /// Notes progress beside the results, so a run that stalls shows where.
        func log(_ line: String) {
            let path = outputPath + ".log"
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            guard let handle = FileHandle(forWritingAtPath: path) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(String(format: "%.1f %@\n", CACurrentMediaTime(), line).utf8))
            try? handle.close()
        }

        func makeWindow(_ model: Model, lazy: Bool) -> (NSWindow, NSHostingView<TranscriptView>) {
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 760, height: 900),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "Transcript benchmark"
            let host = NSHostingView(rootView: TranscriptView(model: model, lazy: lazy))
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            return (window, host)
        }

        /// Shows the transcript and lays out and draws its first frame, in milliseconds.
        func open(_ model: Model, lazy: Bool) -> (NSWindow, NSHostingView<TranscriptView>, Double) {
            let start = CACurrentMediaTime()
            lastOpenCPUStart = TranscriptBenchmark.threadCPUms()
            let (window, host) = makeWindow(model, lazy: lazy)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            lastOpenCPUms = TranscriptBenchmark.threadCPUms() - lastOpenCPUStart
            return (window, host, (CACurrentMediaTime() - start) * 1000)
        }

        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for subview in view.subviews { if let found = scrollView(in: subview) { return found } }
            return nil
        }

        /// Calls `handler` at 60 frames a second. A timer rather than a display link, so the
        /// benchmark also runs with the screen asleep or locked, when no display frames arrive.
        func frames(_ handler: @escaping () -> Void) {
            onFrame = handler
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.onFrame?() }
            }
            RunLoop.main.add(timer, forMode: .common)
            frameTimer = timer
        }

        func stopFrames() {
            frameTimer?.invalidate()
            frameTimer = nil
            onFrame = nil
        }

        /// Lays out and draws whatever changed now, in milliseconds, as the next frame would.
        func renderNow(_ host: NSView) -> Double {
            let start = CACurrentMediaTime()
            host.layoutSubtreeIfNeeded()
            host.window?.displayIfNeeded()
            CATransaction.flush()
            return (CACurrentMediaTime() - start) * 1000
        }

        func start() {
            log("start")
            // PLAYHOUSE_TRANSCRIPT_BENCHMARK_ONLY=real-streaming runs only the real transcript's
            // streaming, longer, for profiling it.
            if ProcessInfo.processInfo.environment["PLAYHOUSE_TRANSCRIPT_BENCHMARK_ONLY"] == "real-streaming" {
                Task { await realTranscript(streamingOnly: true) }
                return
            }
            if ["task", "chat"].contains(ProcessInfo.processInfo.environment["PLAYHOUSE_TRANSCRIPT_BENCHMARK_ONLY"] ?? "") {
                Task { await realTranscript() }
                return
            }
            let baseline = footprintMB()
            results["baselineFootprintMB"] = baseline.current
            let model = Model(messages: fixture(turns: 200))
            results["fixture"] = [
                "messages": model.messages.count,
                "characters": model.messages.reduce(0) { $0 + $1.text.count },
                "longestMessage": model.messages.map(\.text.count).max() ?? 0,
            ]
            // Opening: the first screen of a lazily realized transcript, as the reader sees it.
            let (window, host, openMs) = open(model, lazy: true)
            results["openFirstScreenMs"] = openMs
            results["openFirstScreenCPUms"] = lastOpenCPUms
            results["afterOpenFootprintMB"] = footprintMB().current
            self.window = window
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.scroll(host: host, model: model) }
        }

        /// Scrolls the whole transcript from top to bottom at a steady pace, one step per frame.
        func scroll(host: NSHostingView<TranscriptView>, model: Model) {
            guard let scroll = scrollView(in: host) else {
                results["error"] = "no scroll view"
                finish()
                return
            }
            let step: CGFloat = 60
            var frameWork: [Double] = []
            _ = meter.take()
            let started = CACurrentMediaTime()
            let startedCPU = TranscriptBenchmark.threadCPUms()
            frames { [weak self] in
                guard let self else { return }
                let clip = scroll.contentView
                let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
                // The document may grow as rows are realized; stop only at its settled end.
                if clip.bounds.origin.y >= maxY - 0.5, frameWork.count > 10 {
                    self.stopFrames()
                    let busy = self.meter.take()
                    let duration = CACurrentMediaTime() - started
                    let budget = 1000.0 / 60
                    let hitches = frameWork.filter { $0 > budget }
                    self.results["scroll"] = [
                        "frames": frameWork.count,
                        "durationS": duration,
                        "documentHeight": scroll.documentView?.frame.height ?? 0,
                        "frameWork": TranscriptBenchmark.summary(frameWork),
                        "hitchCount": hitches.count,
                        "severeHitchCount": frameWork.filter { $0 > budget * 2 }.count,
                        "hitchTimeMs": hitches.reduce(0) { $0 + ($1 - budget) },
                        "longestFrameMs": frameWork.max() ?? 0,
                        "frameWorkTotalMs": frameWork.reduce(0, +),
                        "mainThreadBusyMs": busy * 1000,
                        "mainThreadCPUms": TranscriptBenchmark.threadCPUms() - startedCPU,
                    ]
                    self.results["afterScrollFootprintMB"] = TranscriptBenchmark.footprintMB().current
                    self.window?.close()
                    self.window = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.fullLayout() }
                    return
                }
                let start = CACurrentMediaTime()
                clip.scroll(to: NSPoint(x: 0, y: min(maxY, clip.bounds.origin.y + step)))
                scroll.reflectScrolledClipView(clip)
                _ = self.renderNow(host)
                frameWork.append((CACurrentMediaTime() - start) * 1000)
            }
        }

        /// Lays out every message at once, as a transcript that realized all its rows would.
        func fullLayout() {
            log("full layout")
            let model = Model(messages: fixture(turns: 200, idPrefix: "full"))
            let (window, _, ms) = open(model, lazy: false)
            results["fullLayoutMs"] = ms
            results["fullLayoutCPUms"] = lastOpenCPUms
            results["afterFullLayoutFootprintMB"] = footprintMB().current
            window.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.stream(lengths: [10, 100, 200], results: [:]) }
        }

        /// Streams `streamedReply` into a new last reply, a few characters per frame, at each
        /// transcript length, recording each update's main-thread time.
        func stream(lengths: [Int], results streaming: [String: Any]) {
            guard let turns = lengths.first else {
                results["streaming"] = streaming
                Task { await realTranscript() }
                return
            }
            log("streaming at \(turns) turns")
            var messages = fixture(turns: turns, idPrefix: "s\(turns)")
            messages.append(Message(id: "s\(turns)-u-stream", isUser: true, text: "Stream a long answer."))
            messages.append(Message(id: "s\(turns)-a-stream", isUser: false, text: ""))
            let model = Model(messages: messages)
            let (window, host, _) = open(model, lazy: true)
            if let scroll = scrollView(in: host) {
                // Follow the bottom, where the streaming reply grows.
                scroll.documentView?.scroll(NSPoint(x: 0, y: scroll.documentView?.frame.height ?? 0))
            }
            let full = Array(TranscriptBenchmark.streamedReply)
            let updates = 400
            let chunk = 5
            var sent = 0
            var busyCosts: [Double] = []
            var syncCosts: [Double] = []
            var startedCPU: Double = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                _ = self.meter.take()
                startedCPU = TranscriptBenchmark.threadCPUms()
                self.frames { [weak self] in
                    guard let self else { return }
                    // The previous update's whole main-thread cost, including work SwiftUI deferred.
                    let busy = self.meter.take() * 1000
                    if sent > 0 { busyCosts.append(busy) }
                    guard sent < updates else {
                        self.stopFrames()
                        var streaming = streaming
                        streaming["\(turns)"] = TranscriptBenchmark.summary(busyCosts)
                        streaming["\(turns)-sync"] = TranscriptBenchmark.summary(syncCosts)
                        streaming["\(turns)-cpuPerUpdateMs"] = (TranscriptBenchmark.threadCPUms() - startedCPU) / Double(updates)
                        window.close()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            self.stream(lengths: Array(lengths.dropFirst()), results: streaming)
                        }
                        return
                    }
                    let start = CACurrentMediaTime()
                    let end = min(full.count, (sent + 1) * chunk)
                    model.messages[model.messages.count - 1].text = String(full[0..<end])
                    _ = self.renderNow(host)
                    if let scroll = self.scrollView(in: host) {
                        scroll.documentView?.scroll(NSPoint(x: 0, y: scroll.documentView?.frame.height ?? 0))
                        _ = self.renderNow(host)
                    }
                    syncCosts.append((CACurrentMediaTime() - start) * 1000)
                    sent += 1
                }
            }
        }

        // MARK: The real transcript

        /// A Claude Code session file holding `fixture(turns:)`, as the debug importer reads it.
        func writeSession(turns: Int) throws -> URL {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("playhouse-transcript-benchmark-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let sessionID = "benchmark-\(UUID().uuidString.lowercased())"
            var lines: [String] = []
            for message in fixture(turns: turns, idPrefix: "real") {
                let line: [String: Any] = message.isUser
                    ? ["type": "user", "sessionId": sessionID, "cwd": directory.path,
                       "message": ["role": "user", "content": message.text]]
                    : ["type": "assistant", "sessionId": sessionID, "cwd": directory.path,
                       "message": ["id": "msg-\(message.id)", "role": "assistant", "model": "claude-benchmark",
                                   "content": [["type": "text", "text": message.text]]]]
                lines.append(String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self))
            }
            let url = directory.appendingPathComponent("\(sessionID).jsonl")
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        /// The composer on screen: the board's hidden conversation panel keeps one too, not editable.
        private func composer(in view: NSView) -> ChatEditorTextView? {
            if let editor = view as? ChatEditorTextView, editor.isEditable { return editor }
            for child in view.subviews {
                if let editor = composer(in: child) { return editor }
            }
            return nil
        }

        func realTranscript(streamingOnly: Bool = false) async {
            guard let environment = TranscriptBenchmark.appEnvironment else {
                results["real"] = ["error": "no app environment"]
                finish()
                return
            }
            log("real: importing")
            var real: [String: Any] = [:]
            let mode = ProcessInfo.processInfo.environment["PLAYHOUSE_TRANSCRIPT_BENCHMARK_ONLY"]
            var target: BoardTask?
            let turns = ProcessInfo.processInfo.environment["PLAYHOUSE_BENCHMARK_TURNS"] == "20" ? 20 : 200
            do {
                let context = environment.container.mainContext
                if mode == "chat" {
                    guard let key = ProcessInfo.processInfo.environment["PLAYHOUSE_BENCHMARK_PROFILE_KEY"],
                          PlayhouseAppIdentity.worktreeKey == key else {
                        throw DebugConversationImporter.ImportError("Use the dedicated benchmark build.")
                    }
                    let chat = StandaloneChat(provider: .claude)
                    context.insert(chat)
                    let board = BoardTaskManager(modelContext: context)
                    try await board.saveTaskContext(taskID: chat.id)
                    let pages = try board.standaloneChatManager(for: chat.id)
                    let page = try pages.createPage(title: "Benchmark", provider: "claude")
                    let session = UUID().uuidString
                    try pages.setProviderSession(pageID: page.id, sessionID: session)
                    _ = try await board.persistConversationID(chat.id, provider: .claude, id: session)
                    let manager = ConversationManager(tasks: board, clients: ConversationClients(
                        codex: CodexAppServerClient(), claude: ClaudeCodeClient(), opencode: OpenCodeClient()))
                    guard let segment = try await manager.debugImportPrepareSegmentID(taskID: chat.id) else {
                        throw DebugConversationImporter.ImportError("Missing chat segment")
                    }
                    let store = try board.conversationTranscriptStore()
                    let messages = fixture(turns: turns)
                    for index in stride(from: 0, to: messages.count, by: 2) {
                        let id = UUID().uuidString
                        let pair = messages[index...index + 1]
                        for message in pair {
                            try pages.appendMessage(pageID: page.id, turnID: id,
                                role: message.isUser ? "user" : "assistant", text: message.text)
                        }
                        let records = pair.map { message in
                            ConversationMessage(id: message.id, role: message.isUser ? .user : .assistant,
                                text: message.text, turnID: id, provider: .claude)
                        }
                        try store.mutate(chat.id, turns: .none) { transcript in
                            transcript.turns.append(.init(id: id, segmentID: segment, messages: records))
                        }
                    }
                    TranscriptBenchmarkHooks.board?.chatTask = chat
                } else {
                    let url = try writeSession(turns: turns)
                    _ = try await DebugConversationImporter.importConversation(at: url, container: environment.container)
                    let tasks = try context.fetch(ModelFetch<BoardTask>(), refreshing: true)
                    guard let task = tasks.first(where: { $0.title.contains(url.deletingPathExtension().lastPathComponent) }) else {
                        throw DebugConversationImporter.ImportError("The imported task is missing.")
                    }
                    target = task
                }
            } catch {
                results["real"] = ["error": "\(error)"]
                finish()
                return
            }
            guard let board = TranscriptBenchmarkHooks.board,
                  let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
                  let host = window.contentView else {
                results["real"] = ["error": "Missing board"]
                finish()
                return
            }
            window.makeKeyAndOrderFront(nil)
            window.setContentSize(NSSize(width: 1300, height: 900))
            try? await Task.sleep(for: .milliseconds(500))
            var historyCount: Int?
            TranscriptBenchmarkHooks.historyApplied = { historyCount = $0 }
            func openTarget() {
                if let target { board.selectedTask = target }
                else { board.openChatSidebar() }
            }
            let started = CACurrentMediaTime()
            let startedCPU = TranscriptBenchmark.threadCPUms()
            openTarget()
            _ = renderNow(host)
            // Until the history is shown and drawn.
            while historyCount == nil, CACurrentMediaTime() - started < 60 {
                try? await Task.sleep(nanoseconds: 2_000_000)
                _ = renderNow(host)
            }
            _ = renderNow(host)
            log("real: history shown (\(historyCount ?? -1) messages)")
            real["openToHistoryMs"] = (CACurrentMediaTime() - started) * 1000
            real["openToHistoryCPUms"] = TranscriptBenchmark.threadCPUms() - startedCPU
            real["storedMessages"] = historyCount ?? 0
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let scroll = transcriptScrollView(in: host) else {
                results["real"] = real.merging(["error": "no transcript scroll view"]) { $1 }
                finish()
                return
            }
            if mode == "task" || mode == "chat" {
                real["surface"] = mode
                var entries = [Double]()
                var exits = [Double]()
                for cycle in 0..<20 {
                    log("board return \(cycle + 1)/20")
                    guard let before = composer(in: host), before.isEditable, window.makeFirstResponder(before) else {
                        real["error"] = "Composer not interactive before exit"
                        break
                    }
                    // Let the focus transaction finish before timing the next action.
                    try? await Task.sleep(for: .milliseconds(100))
                    _ = renderNow(host)
                    let exitStart = CACurrentMediaTime()
                    if target == nil { board.setChatSidebarVisible(false) }
                    else { TranscriptBenchmarkHooks.back?() }
                    TranscriptBenchmarkHooks.back = nil
                    TranscriptBenchmarkHooks.streamText = nil
                    repeat {
                        try? await Task.sleep(for: .milliseconds(1))
                        _ = renderNow(host)
                    } while (board.selectedTask != nil || board.isShowingChatSidebar || window.firstResponder === before) && CACurrentMediaTime() - exitStart < 5
                    guard board.selectedTask == nil, !board.isShowingChatSidebar,
                          window.firstResponder !== before, host.hitTest(NSPoint(x: 100, y: 200)) != nil else {
                        real["error"] = "Board did not regain input"
                        break
                    }
                    exits.append((CACurrentMediaTime() - exitStart) * 1000)
                    try? await Task.sleep(for: .milliseconds(400))
                    historyCount = nil
                    let enter = CACurrentMediaTime()
                    openTarget()
                    repeat {
                        try? await Task.sleep(for: .milliseconds(2))
                        _ = renderNow(host)
                    } while historyCount == nil && CACurrentMediaTime() - enter < 5
                    guard historyCount == turns * 2, composer(in: host)?.isEditable == true else {
                        real["error"] = "Reopen failed"
                        break
                    }
                    entries.append((CACurrentMediaTime() - enter) * 1000)
                    try? await Task.sleep(for: .milliseconds(400))
                }
                real["warmOpen"] = TranscriptBenchmark.summary(entries)
                real["warmSamples"] = entries
                real["exit"] = TranscriptBenchmark.summary(exits)
                real["exitSamples"] = exits
                guard historyCount == turns * 2, let scroll = transcriptScrollView(in: host), let editor = composer(in: host),
                      window.makeFirstResponder(editor), let stream = TranscriptBenchmarkHooks.streamText else {
                    real["error"] = "Missing history, composer or stream"
                    results["real"] = real
                    finish()
                    return
                }
                if ProcessInfo.processInfo.environment["PLAYHOUSE_BENCHMARK_SCROLL"] == "1" {
                    log("real: scrolling up")
                    real["scrollUp"] = await scrollReal(host: host, scroll: scroll, up: true)
                    log("real: scrolling down")
                    real["scrollDown"] = await scrollReal(host: host, scroll: scroll, up: false)
                }
                window.makeFirstResponder(editor)
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
                for streaming in [false, true] {
                    let height = scroll.documentView?.frame.height
                    let messageID = UUID().uuidString
                    var samples = [Double]()
                    let start = CACurrentMediaTime()
                    for index in 0..<200 {
                        let due = start + Double(index) * 0.05
                        try? await Task.sleep(for: .seconds(max(0, due - CACurrentMediaTime())))
                        if streaming { stream(" **word** line \(index)\n\n", messageID) }
                        let before = editor.string.utf16.count
                        guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7)
                        else { break }
                        window.sendEvent(key)
                        _ = renderNow(host)
                        guard editor.string.utf16.count == before + 1 else { break }
                        samples.append((CACurrentMediaTime() - due) * 1000)
                    }
                    let phase = streaming ? "streamTyping" : "typing"
                    real[phase] = TranscriptBenchmark.summary(samples)
                    real[phase + "Samples"] = samples
                    if streaming { real["streamChanged"] = scroll.documentView?.frame.height != height }
                }
                results["real"] = real
                finish()
                return
            }
            if streamingOnly {
                log("real: streaming")
                real["streaming"] = await streamReal(host: host, scroll: scroll, updates: 3000)
                results["real"] = real
                finish()
                return
            }
            log("real: scrolling up")
            real["scrollUp"] = await scrollReal(host: host, scroll: scroll, up: true)
            try? await Task.sleep(nanoseconds: 500_000_000)
            log("real: scrolling down")
            real["scrollDown"] = await scrollReal(host: host, scroll: scroll, up: false)
            real["afterScrollFootprintMB"] = TranscriptBenchmark.footprintMB().current
            try? await Task.sleep(nanoseconds: 500_000_000)
            log("real: streaming")
            real["streaming"] = await streamReal(host: host, scroll: scroll)
            log("real: done")
            results["real"] = real
            finish()
        }

        static let realScrollLimit: Double = 150

        /// Match the view the transcript controller actually drives, even with a tall board.
        func transcriptScrollView(in view: NSView) -> NSScrollView? {
            var found: [NSScrollView] = []
            func collect(_ view: NSView) {
                if let scroll = view as? NSScrollView { found.append(scroll) }
                view.subviews.forEach(collect)
            }
            collect(view)
            return found.first { TranscriptBenchmarkHooks.scroll?.surface?.isSurface(of: $0) == true }
        }

        /// Scrolls 90 points a frame to the top (revealing and loading older messages as a reader
        /// does) or to the bottom, until the transcript settles there for a second, or for at
        /// most `realScrollLimit` seconds; `reachedEnd` says whether it got there.
        func scrollReal(host: NSView, scroll: NSScrollView, up: Bool) async -> [String: Any] {
            let step: CGFloat = 90
            var distance: CGFloat = 0
            var frameWork: [Double] = []
            var settledFrames = 0
            var lastHeight: CGFloat = -1
            _ = meter.take()
            let started = CACurrentMediaTime()
            let startedCPU = TranscriptBenchmark.threadCPUms()
            let clip = scroll.contentView
            while CACurrentMediaTime() - started < Self.realScrollLimit {
                let frameStart = CACurrentMediaTime()
                let height = scroll.documentView?.frame.height ?? 0
                let maxY = max(0, height - clip.bounds.height)
                // A flipped document starts at the top; AppKit's default starts at the bottom.
                let flipped = scroll.documentView?.isFlipped ?? true
                let towardTop: CGFloat = flipped ? -step : step
                let current = clip.bounds.origin.y
                let target = up ? current + towardTop : current - towardTop
                let atEnd = up ? (flipped ? current <= 0.5 : current >= maxY - 0.5) : (flipped ? current >= maxY - 0.5 : current <= 0.5)
                if atEnd, abs(height - lastHeight) < 0.5 { settledFrames += 1 } else { settledFrames = 0 }
                if settledFrames >= 60 { break }
                lastHeight = height
                let next = min(maxY, max(0, target))
                clip.scroll(to: NSPoint(x: 0, y: next))
                scroll.reflectScrolledClipView(clip)
                _ = renderNow(host)
                let actual = clip.bounds.origin.y - current
                if actual * (up ? towardTop : -towardTop) > 0 { distance += abs(actual) }
                frameWork.append((CACurrentMediaTime() - frameStart) * 1000)
                // The next frame, a 60 Hz beat after this one started.
                let wait = max(0, 1.0 / 60 - (CACurrentMediaTime() - frameStart))
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
            let budget = 1000.0 / 60
            let measured = Array(frameWork.dropLast(min(settledFrames, frameWork.count)))
            let hitches = measured.filter { $0 > budget }
            return [
                "reachedEnd": settledFrames >= 60 ? 1 : 0,
                "distance": distance,
                "frames": measured.count,
                "durationS": CACurrentMediaTime() - started - Double(settledFrames) / 60,
                "documentHeight": scroll.documentView?.frame.height ?? 0,
                "frameWork": TranscriptBenchmark.summary(measured),
                "hitchCount": hitches.count,
                "severeHitchCount": measured.filter { $0 > budget * 2 }.count,
                "hitchTimeMs": hitches.reduce(0) { $0 + ($1 - budget) },
                "longestFrameMs": measured.max() ?? 0,
                "mainThreadBusyMs": meter.take() * 1000,
                "mainThreadCPUms": TranscriptBenchmark.threadCPUms() - startedCPU,
            ]
        }

        /// Streams `streamedReply` into a new reply at the end of the real transcript, five
        /// characters a frame, through the path a provider's text deltas take.
        func streamReal(host: NSView, scroll: NSScrollView, updates: Int = 400) async -> [String: Any] {
            guard let stream = TranscriptBenchmarkHooks.streamText else { return ["error": "no stream hook"] }
            let full = Array(String(repeating: TranscriptBenchmark.streamedReply + "\n\n", count: updates / 400 + 1))
            let chunk = 5
            let messageID = "real-stream-\(UUID().uuidString)"
            var frameCosts: [Double] = []
            var visibleChanges = 0
            var lastHeight = scroll.documentView?.frame.height ?? 0
            _ = meter.take()
            let startedCPU = TranscriptBenchmark.threadCPUms()
            for update in 0..<updates {
                let frameStart = CACurrentMediaTime()
                let start = update * chunk
                if start < full.count {
                    stream(String(full[start..<min(full.count, start + chunk)]), messageID)
                }
                _ = renderNow(host)
                let height = scroll.documentView?.frame.height ?? 0
                if abs(height - lastHeight) > 0.5 { visibleChanges += 1 }
                lastHeight = height
                let wait = max(0, 1.0 / 60 - (CACurrentMediaTime() - frameStart))
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                // The frame's whole main-thread cost, including work deferred past it.
                frameCosts.append(meter.take() * 1000)
            }
            let budget = 1000.0 / 60
            return [
                "frame": TranscriptBenchmark.summary(frameCosts),
                "hitchCount": frameCosts.filter { $0 > budget }.count,
                "cpuPerUpdateMs": (TranscriptBenchmark.threadCPUms() - startedCPU) / Double(updates),
                "heightChanges": visibleChanges,
            ]
        }

        func finish() {
            results["peakFootprintMB"] = footprintMB().peak
            if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
                FileManager.default.createFile(atPath: outputPath, contents: data)
            }
            ProcessInfo.processInfo.endActivity(activity)
            exit(0)
        }
    }
}
#endif
