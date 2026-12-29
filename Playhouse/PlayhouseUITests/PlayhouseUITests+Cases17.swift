import AppKit
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Network
import XCTest
import SQLite3
import Vision

extension PlayhouseUITests {
    // case-contract: test_conversation_artifact_previews | Agent declarations create ordered tabs scoped to one conversation. A declared deliverable shows Generating during its turn. Published PDF, self-contained HTML, and MP4 previews preserve their tabs, and a replacement refreshes the existing tab. Missing, invalid, linked, or cross-conversation publications fail without replacing a valid preview. The pane opens below a full-width conversation header, with tabs and a close button in its first row. Closing a tab keeps its artifact, and showing the sidebar again brings closed tabs back. Opening or resizing it preserves the header width. The sidebar controls name their actions, and the pane closes and reopens at the right edge, sliding in both directions on macOS. Published artifacts remain available after reopening or restarting.
    func test_conversation_artifact_previews() throws {
        let source = WorkspaceFixture.root.appendingPathComponent("codex-fixture-ui")
        let executable = dataDirectory.appendingPathComponent("codex-fixture-artifacts-serial-success-wait")
        try copyFixtureFile(at: source, to: executable)
        codexFixtureExecutable = executable.path
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let release = URL(fileURLWithPath: executable.path + ".resolve-continue")
        defer { try? Data().write(to: release) }

        launchApp(defaultParent: fixture.parent.path)
        let title = "Artifact previews"
        try createTaskFixture(title: title, roots: [fixture.primary.path])
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        composer.click()
        composer.typeText("Create my artifact previews.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({
            FileManager.default.fileExists(atPath: executable.path + ".resolve-ready")
        }, timeout: 20))

        let task = try taskID(named: title)
        let remote = "https://example.org/report.pdf?version=2"
        func declare(_ format: String, _ name: String, url: String? = nil) throws -> (id: String, path: URL) {
            let result = try XCTUnwrap(try runCLI([
                "conversation", "artifact", "begin", task, "--title", name, "--format", format,
            ] + (url.map { ["--url", $0] } ?? []))["result"] as? [String: Any])
            return (try XCTUnwrap(result["id"] as? String), URL(fileURLWithPath: try XCTUnwrap(result["stagingPath"] as? String)))
        }
        func publish(_ id: String) throws {
            _ = try runCLI(["conversation", "artifact", "publish", task, id])
        }
        let header = element("conversation-header")
        XCTAssertTrue(header.waitToExist(timeout: 5))
        let headerWidth = header.frame.width
        let html = try declare("html", "Overview")
        let pane = element("artifact-pane")
        XCTAssertTrue(waitUntil({
            pane.exists && abs(pane.frame.maxX - header.frame.maxX) <= 2
        }, timeout: 10))
        XCTAssertGreaterThanOrEqual(pane.frame.minX + 2, composer.frame.maxX)
        XCTAssertGreaterThanOrEqual(pane.frame.minY + 2, header.frame.maxY)
        XCTAssertEqual(pane.frame.maxX, header.frame.maxX, accuracy: 2)
        XCTAssertEqual(header.frame.width, headerWidth, accuracy: 2)
        func waitForArtifactStatus(_ text: String, timeout: TimeInterval = 10) -> Bool {
            let status = element("artifact-status-message")
            return waitUntil({
                status.exists && (status.label == text || status.value as? String == text)
            }, timeout: timeout)
        }
        XCTAssertTrue(waitForArtifactStatus("Generating…"))
        XCTAssertFalse(element("copy-artifact").exists)
        element("close-artifact").click()
        XCTAssertTrue(element("show-artifacts").waitToExist(timeout: 5))
        element("show-artifacts").click()
        XCTAssertTrue(pane.waitToExist(timeout: 5))
        let tabStrip = element("artifact-tab-strip")
        XCTAssertTrue(tabStrip.waitToExist(timeout: 5))
        XCTAssertLessThanOrEqual(tabStrip.frame.height, 36)
        XCTAssertEqual(tabStrip.frame.minY, pane.frame.minY, accuracy: 4)
        attachAppWindowScreenshot(named: "Artifact generating")
        try Data("<body style=\"background:#9b350e;color:white\"><h1>Artifact overview</h1>".utf8).write(to: html.path)
        try publish(html.id)
        XCTAssertTrue(app.webViews.staticTexts["Artifact overview"].waitToExist(timeout: 10))
        let pdf = try declare("pdf", "Report", url: remote)
        let video = try declare("mp4", "Demo")
        for (artifact, format) in [(pdf, "pdf"), (video, "mp4")] {
            let fixture = WorkspaceFixture.root.appendingPathComponent("artifact-preview.\(format)")
            try Data(contentsOf: fixture).write(to: artifact.path)
            try publish(artifact.id)
        }
        let tabs = [html.id, pdf.id, video.id].map { element("artifact-tab-\($0.uppercased())") }
        for tab in tabs { XCTAssertTrue(tab.waitToExist(timeout: 10)) }
        XCTAssertLessThan(tabs[0].frame.minX, tabs[1].frame.minX)
        XCTAssertLessThan(tabs[1].frame.minX, tabs[2].frame.minX)
        XCTAssertTrue(app.webViews.staticTexts["Artifact overview"].exists, "New tabs preserve the current selection.")
        try Data("<body style=\"background:#701c86;color:white\"><h1>Updated artifact overview</h1>".utf8).write(to: html.path, options: .atomic)
        try publish(html.id)
        XCTAssertTrue(app.webViews.staticTexts["Updated artifact overview"].waitToExist(timeout: 10))
        try Data("invalid preview".utf8).write(to: html.path, options: .atomic)
        let rejected = try runCLI(["conversation", "artifact", "publish", task, html.id], expectedStatus: nil)
        XCTAssertEqual(rejected["ok"] as? Bool, false)
        XCTAssertTrue(app.webViews.staticTexts["Updated artifact overview"].exists)
        attachAppWindowScreenshot(named: "Artifact HTML preview and tabs")
        let overviewTabWidth = tabs[0].frame.width
        let overviewTabY = tabs[0].frame.minY

        let items = try XCTUnwrap(try runCLI(["conversation", "artifact", "list", task])["result"] as? [[String: Any]])
        let path = try XCTUnwrap(items.first?["previewPath"] as? String)
        let copy = element("copy-artifact")
        XCTAssertEqual(copy.label, "Copy path")
        copy.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), path)
        attachElementScreenshot(pane, named: "Artifact controls")
        tabs[2].click()
        element("close-artifact").click()
        XCTAssertTrue(tabs[2].waitForNonExistence(timeout: 5))
        XCTAssertEqual(copy.label, "Copy URL", "Closing the last tab selects the one before it, not the first.")
        tabs[0].click()
        element("close-artifact").click()
        XCTAssertTrue(tabs[0].waitForNonExistence(timeout: 5))
        XCTAssertEqual(copy.label, "Copy URL", "Closing the first tab selects the next one.")
        copy.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), remote)
        attachAppWindowScreenshot(named: "Remote report after close")
        XCTAssertFalse(element("reopen-artifact").exists, "Closing a tab adds no reopen button.")
        element("close-artifact").click()
        XCTAssertTrue(element("show-artifacts").waitToExist(timeout: 5), "Closing the only open tab hides the sidebar.")
        element("show-artifacts").click()
        for tab in tabs { XCTAssertTrue(tab.waitToExist(timeout: 5), "Showing the sidebar brings back closed tabs.") }
        XCTAssertTrue(waitUntil({ abs(pane.frame.maxX - header.frame.maxX) <= 2 }, timeout: 5))
        attachAppWindowScreenshot(named: "Closed tabs back after showing the sidebar")
        tabs[0].click()
        XCTAssertTrue(app.webViews.staticTexts["Updated artifact overview"].waitToExist(timeout: 10))
        let handle = element("artifact-resize")
        let width = pane.frame.width
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 70, dy: 0)))
        XCTAssertTrue(waitUntil({ pane.frame.width < width - 20 }, timeout: 5))
        XCTAssertEqual(header.frame.width, headerWidth, accuracy: 2)
        func assertPreviewColor(_ rgb: (CGFloat, CGFloat, CGFloat)) {
            XCTAssertTrue(waitUntil({
                // AVKit composites video separately from the accessibility element capture.
                guard let visiblePane = regionImage(of: XCUIScreen.main.screenshot(), frames: [pane.frame], padding: 0) else {
                    return false
                }
                return pixelCount(in: visiblePane, step: 4) { color in
                    abs(color.redComponent - rgb.0) < 0.08 && abs(color.greenComponent - rgb.1) < 0.08
                        && abs(color.blueComponent - rgb.2) < 0.08
                } > 120
            }, timeout: 12), "The pane should draw the fixture’s content.")
        }
        tabs[1].click()
        assertPreviewColor((0.19, 0.35, 0.46))
        attachAppWindowScreenshot(named: "Artifact PDF preview")
        element("artifact-tab-\(video.id.uppercased())").click()
        assertPreviewColor((0.65, 0.88, 0.82))
        attachScreenshot(named: "Artifact video preview", within: app.windows.firstMatch)

        pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        attachAppWindowScreenshot(named: "Artifact video hover")
        let play = pane.checkBoxes["play/pause"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.click()
        XCTAssertTrue(waitUntil({ String(describing: play.value ?? "") == "1" }, timeout: 2))
        attachAppWindowScreenshot(named: "Artifact video playback")
        tabs[0].click()
        let overview = app.webViews.staticTexts["Updated artifact overview"]
        XCTAssertTrue(overview.waitToExist(timeout: 10))
        // Track the native tab title so the result does not depend on when the web view paints.
        let tabRow = pane.frame.intersection(CGRect(
            x: pane.frame.minX, y: tabStrip.frame.minY, width: pane.frame.width, height: tabStrip.frame.height
        ))
        func overviewTabPosition(in shot: XCUIScreenshot) -> CGFloat? {
            guard let region = regionImage(of: shot, frames: [tabRow], padding: 0),
                  let image = region.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            for observation in request.results ?? [] {
                guard let text = observation.topCandidates(1).first,
                      let range = text.string.range(of: "Overview"),
                      let word = try? text.boundingBox(for: range) else { continue }
                return word.boundingBox.minX * tabRow.width
            }
            return nil
        }
        let settledTabPosition = try XCTUnwrap(overviewTabPosition(in: XCUIScreen.main.screenshot()))
        func clickAndCheckSidebarSlide(_ button: XCUIElement, named name: String) throws {
            let windowFrame = app.windows.firstMatch.frame
            var frames: [XCUIScreenshot] = []
            // XCTest spins the main run loop during the click. Capture there to sample
            // rendered frames before the click returns with the layout settled. The click
            // can also return before the slide starts, so sampling continues briefly after it.
            let sampler = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                frames.append(XCUIScreen.main.screenshot())
                if frames.count > 48 { frames.removeFirst() }
            }
            RunLoop.main.add(sampler, forMode: .common)
            button.click()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            sampler.invalidate()
            let sampledTabs = frames.compactMap { shot in
                overviewTabPosition(in: shot).map { (shot: shot, position: $0) }
            }
            let capturedSlide = sampledTabs.first { sample in
                let position = sample.position
                return position > settledTabPosition + 14
            }?.shot
            let frame = try XCTUnwrap(
                capturedSlide,
                "\(name) should show an intermediate frame at the right edge. Resting x: \(settledTabPosition). "
                    + "Tab positions from \(frames.count) frames: \(sampledTabs.map(\.position))."
            )
            let image = try XCTUnwrap(regionImage(of: frame, frames: [windowFrame], padding: 0))
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let hideSidebar = element("hide-artifacts")
        XCTAssertEqual(hideSidebar.label, "Hide artifacts sidebar")
        attachElementScreenshot(hideSidebar, named: "Hide artifacts chevron")
        try clickAndCheckSidebarSlide(hideSidebar, named: "Artifacts sidebar sliding closed")
        let showSidebar = element("show-artifacts")
        XCTAssertTrue(waitUntil({
            showSidebar.exists && !pane.exists
        }, timeout: 5))
        XCTAssertEqual(showSidebar.label, "Show artifacts sidebar")
        XCTAssertEqual(header.frame.width, headerWidth, accuracy: 2)
        attachAppWindowScreenshot(named: "Artifacts sidebar closed")
        attachElementScreenshot(showSidebar, named: "Show artifacts handle")
        let unfinished = try declare("pdf", "Unfinished quarterly appendix")
        XCTAssertFalse(waitUntil({ pane.exists }, timeout: 0.8))
        try clickAndCheckSidebarSlide(showSidebar, named: "Artifacts sidebar sliding open")
        XCTAssertTrue(waitUntil({
            pane.exists && !showSidebar.exists && abs(pane.frame.maxX - header.frame.maxX) <= 2
        }, timeout: 5))
        XCTAssertEqual(header.frame.width, headerWidth, accuracy: 2)
        XCTAssertTrue(overview.waitToExist(timeout: 10))
        attachAppWindowScreenshot(named: "Artifacts sidebar reopened")
        let unfinishedTab = element("artifact-tab-\(unfinished.id.uppercased())")
        XCTAssertTrue(unfinishedTab.waitToExist(timeout: 5))
        XCTAssertEqual(tabs[0].frame.width, overviewTabWidth, accuracy: 1, "Tabs that do not fit keep their width.")
        XCTAssertGreaterThan(unfinishedTab.frame.maxX, tabStrip.frame.maxX, "Four tabs overflow the narrowed strip.")
        XCTAssertEqual(tabs[0].frame.minY, overviewTabY, accuracy: 1, "The scroller floats over the tabs without moving them.")
        let overviewTabX = tabs[0].frame.minX
        tabStrip.scroll(byDeltaX: -400, deltaY: 0)
        XCTAssertTrue(waitUntil({
            tabs[0].frame.minX < overviewTabX - 10 && unfinishedTab.frame.maxX <= tabStrip.frame.maxX + 1
        }, timeout: 5), "The strip scrolls to the tabs that do not fit.")
        XCTAssertEqual(tabs[0].frame.minY, overviewTabY, accuracy: 1, "Scrolling keeps the tabs in their row.")
        attachAppWindowScreenshot(named: "Artifact tabs scrolled")
        unfinishedTab.click()
        XCTAssertTrue(waitForArtifactStatus("Generating…", timeout: 5))

        try Data().write(to: release)
        XCTAssertTrue(waitForArtifactStatus("Preview unavailable"))
        element("back-to-board-button").click()
        openTask(named: title)
        XCTAssertTrue(element("artifact-pane").waitToExist(timeout: 10))
        // The kept-alive chat can keep the strip scrolled, with Overview out of reach of a click.
        tabStrip.scroll(byDeltaX: 400, deltaY: 0)
        XCTAssertTrue(waitUntil({ tabs[0].frame.minX >= tabStrip.frame.minX }, timeout: 5))
        element("artifact-tab-\(html.id.uppercased())").click()
        XCTAssertTrue(app.webViews.staticTexts["Updated artifact overview"].waitToExist(timeout: 10))
    }

    // case-contract: test_codex_agent_image_published_during_active_turn | While a Codex turn is active, CLI/XPC image publication avoids requesting provider history; the assistant image is tied to that turn, is recorded in Playhouse's store when published, so it follows the turn's prompt and precedes the answer that arrives later and the next turn in ordered history, as for Claude, and remains visible after reopening the conversation.
    func test_codex_agent_image_published_during_active_turn() throws {
        let source = WorkspaceFixture.root.appendingPathComponent("codex-fixture-ui")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: source.path))
        let executable = dataDirectory.appendingPathComponent("codex-fixture-image-serial-success-wait")
        try copyFixtureFile(at: source, to: executable)
        codexFixtureExecutable = executable.path
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let ready = URL(fileURLWithPath: executable.path + ".resolve-ready")
        let release = URL(fileURLWithPath: executable.path + ".resolve-continue")
        let observeHistory = URL(fileURLWithPath: executable.path + ".observe-history-while-active")
        let historyRead = URL(fileURLWithPath: executable.path + ".history-read-while-active")
        try? FileManager.default.removeItem(at: ready)
        try? FileManager.default.removeItem(at: release)
        try? FileManager.default.removeItem(at: observeHistory)
        try? FileManager.default.removeItem(at: historyRead)
        launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex active image", roots: [fixture.primary.path])
        openTask(named: "Codex active image")
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Please publish-image-during-active-turn.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready.path) }, timeout: 15), "Codex should hold the active turn before its native response.")

        let image = dataDirectory.appendingPathComponent("active-codex-agent-image.png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: image)
        try Data().write(to: observeHistory)
        let published = try runCLI([
            "conversation", "present-image", try taskID(named: "Codex active image"), "--image", image.path, "--caption", "Generated while Codex was responding",
        ])["result"] as? [String: Any]
        let imageID = try XCTUnwrap(published?["id"] as? String)
        let publishedTurnID = try XCTUnwrap(published?["turnID"] as? String)
        XCTAssertFalse(publishedTurnID.isEmpty, "The published image should carry the active Codex turn ID.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyRead.path), "Publishing during a Codex turn must not request its busy provider history.")
        try FileManager.default.removeItem(at: observeHistory)
        try Data("Release Codex's turn.\n".utf8).write(to: release)
        XCTAssertTrue(element("chat-image-\(imageID)-0").waitToExist(timeout: 20), "The image returned during the active turn should render in the transcript.")

        let followupText = "Start a later turn after the generated image."
        composer.click()
        composer.typeText(followupText)
        element("send-message-button").click()
        let visibleImage = element("chat-image-\(imageID)-0")
        let visibleFollowup = transcriptMessage(followupText)
        XCTAssertTrue(visibleFollowup.waitToExist(timeout: 10), "The later user turn should be visible in the transcript.")
        XCTAssertLessThan(visibleImage.frame.minY, visibleFollowup.frame.minY, "The rendered generated image should appear before the later user turn.")

        let history = try runCLI(["conversation", "history", try taskID(named: "Codex active image")])["result"] as? [String: Any]
        let messages = try XCTUnwrap(history?["messages"] as? [[String: Any]])
        let imageIndex = try XCTUnwrap(messages.firstIndex { $0["id"] as? String == imageID })
        let answerIndex = try XCTUnwrap(messages.firstIndex { $0["text"] as? String == "Answers received: Blue / fixture-secret." })
        let followupIndex = try XCTUnwrap(messages.firstIndex { $0["role"] as? String == "user" && $0["text"] as? String == followupText })
        let promptIndex = try XCTUnwrap(messages.firstIndex { $0["role"] as? String == "user" && $0["text"] as? String == "Please publish-image-during-active-turn." })
        XCTAssertGreaterThan(imageIndex, promptIndex, "The image should follow the prompt of the turn it was published in.")
        XCTAssertLessThan(imageIndex, answerIndex, "Playhouse records the image when it is published, before the answer that arrives later.")
        XCTAssertEqual(publishedTurnID, messages[answerIndex]["turnID"] as? String, "The published image should share the active Codex response's turn ID.")
        XCTAssertEqual(messages[imageIndex]["turnID"] as? String, publishedTurnID, "History should preserve the published image's turn ID.")
        XCTAssertLessThan(imageIndex, followupIndex, "The image should remain before the next Codex turn.")
        element("back-to-board-button").click()
        openTask(named: "Codex active image")
        XCTAssertTrue(revealWholeTranscript(), "The reopened conversation should load its earlier turns as the reader scrolls up.")
        XCTAssertTrue(element("chat-image-\(imageID)-0").waitToExist(timeout: 10), "Reopening the Codex conversation should render the exact published image.")
    }
    // case-contract: test_claude_turn_progress_reaches_other_windows_mid_turn | While a Claude Code fixture turn started by another caller is still running, its commentary and tool activity raise the task's conversation revision in the daemon's runtime snapshot, a held turn with no visible output yet leaves that revision unchanged, and mid-turn history, read from Playhouse's own Claude transcript, already returns the prompt, the commentary, and the in-progress tool activity before any final answer. A conversation reopened after its send, and so no longer reading that turn's stream, shows the commentary and the running tool row while the turn is still held, then the final answer once it settles; the revision rises again when the turn ends. Reopening it while the turn holds reads the newest page once: that read, with the task, already holds the running turn's prompt, so following the turn reads no second page.
    func test_claude_turn_progress_reaches_other_windows_mid_turn() throws {
        try assertTurnProgressReachesReopenedConversation(
            provider: "claude", fixtureSource: "claude-fixture-ui",
            executableName: "claude-fixture-follow-active-turn", activityID: "toolu_follow_active_step"
        )
    }
    // case-contract: test_codex_turn_progress_reaches_other_windows_mid_turn | While a Codex app-server fixture turn started by another caller is still running, its commentary and tool activity raise the task's conversation revision in the daemon's runtime snapshot, a held turn with no visible output yet leaves that revision unchanged, and mid-turn history, read from Playhouse's own transcript store while the turn holds, already returns the prompt, the commentary, and the in-progress tool activity before any final answer. A conversation reopened after its send, and so no longer reading that turn's stream, shows the commentary and the running tool row while the turn is still held, then the final answer once it settles; the revision rises again when the turn ends. With a non-default model selected, those mid-turn history reads never send thread/resume, since history comes from Playhouse's store. Reopening it while the turn holds reads the newest page once: that read, with the task, already holds the running turn's prompt, so following the turn reads no second page.
    func test_codex_turn_progress_reaches_other_windows_mid_turn() throws {
        try assertTurnProgressReachesReopenedConversation(
            provider: "codex", fixtureSource: "codex-fixture-ui",
            executableName: "codex-fixture-follow-active-turn", activityID: "item_follow_active_command", modelID: "gpt-6-sol"
        )
    }
    // case-contract: test_conversation_follows_latest_streamed_messages | While a Claude Code fixture reply streams in held stages below its question, mid-turn CLI/XPC history holds every streamed line before the newest, which Claude may still extend as its answer, once each and in order after the question, with no final line until the reply is released, and the settled turn ends with its final line after every streamed line. In the visible transcript, a reader at the bottom follows the reply: once it outgrows the viewport, the newest streamed line stays in view and the question scrolls away. Scrolling up stops following, so the next stage leaves the reader's position unchanged and its lines out of view; scrolling back to the bottom resumes following, so the next stage's newest line is in view while the turn is still running; reopening the conversation while that turn is still running opens it at that newest line instead of at the question and keeps following, so the next stage's newest line is in view while the turn is still running and the settled turn leaves its final line in view. A short follow-up with a tool call then becomes the newest turn, and the newest history page ends with its question, tool call, and answer after the streamed turn. Scrolled as far down as it goes, the transcript has no blank overscroll: while the held reply outgrows the viewport it ends at its newest line, and the settled reply, whose streamed lines fold into Worked for, and the short follow-up, both once it settles and after the settled conversation is reopened, keep the newest question pinned near the top. Following is shared transcript presentation, so one representative provider covers it.
    func test_conversation_follows_latest_streamed_messages() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-stream-follow")
        func ready(_ stage: Int) -> URL { URL(fileURLWithPath: executable.path + ".stream-follow-ready-\(stage)") }
        func release(_ stage: Int) throws {
            try Data("Continue.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".stream-follow-release-\(stage)"))
        }
        defer {
            for stage in 1...5 where FileManager.default.fileExists(atPath: ready(stage).path) { try? release(stage) }
        }
        let title = "Streamed follow turn"
        let prompt = "Please stream-follow-latest."
        func line(_ number: Int) -> XCUIElement {
            let text = String(format: "Streamed follow line %02d:", number)
            return app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "assistant-message-", text))
                .firstMatch
        }

        launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude"])
        let taskID = try taskID(named: title)
        let finalLine = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "assistant-message-", "Streamed follow reply finished."))
            .firstMatch
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        let scrollView = element("conversation-scroll-view")
        // The opening history load re-pins the newest turn when it lands; sending first lets that
        // pin land after the reply outgrew the viewport, which is not "at the bottom".
        XCTAssertTrue(waitUntil({ scrollView.exists && scrollView.value as? String != "Loading conversation history" }, timeout: 15),
                      "The conversation should finish loading before the message is sent.")
        composer.click()
        composer.typeText(prompt)
        element("send-message-button").click()
        // A row far from the viewport stops rendering as the transcript scrolls, so its frame is
        // read only while it is rendered.
        func isInView(_ candidate: XCUIElement) -> Bool {
            renderedFrame(candidate).map { scrollView.frame.insetBy(dx: 0, dy: -2).contains($0) } ?? false
        }
        func isOutOfView(_ candidate: XCUIElement) -> Bool {
            renderedFrame(candidate).map { !scrollView.frame.intersects($0) } ?? true
        }

        // At the bottom when the reply starts, the transcript follows it past its question.
        // Claude's newest text is shown once something follows it, so each held
        // stage shows every line but its last.
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready(1).path) }, timeout: 20), "The fixture should hold the first streamed stage.")
        XCTAssertTrue(line(19).waitToExist(timeout: 10), "The first stage's lines should stream into the transcript.")
        XCTAssertTrue(waitUntil({ isInView(line(19)) }, timeout: 5), "Following the bottom should keep the newest streamed line in view; line=\(line(19).frame), viewport=\(scrollView.frame).")
        let question = transcriptMessage(prompt)
        XCTAssertTrue(isOutOfView(question), "A reply taller than the viewport should carry the question out of view while following; question=\(question.frame), viewport=\(scrollView.frame).")
        attachScreenshot(named: "Following the newest streamed line")

        try release(1)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready(2).path) }, timeout: 20), "The fixture should hold the second streamed stage.")
        XCTAssertTrue(line(27).waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ isInView(line(27)) }, timeout: 5), "Following should continue as later lines arrive; line=\(line(27).frame), viewport=\(scrollView.frame).")

        // Scrolling up stops following: the next stage leaves the reader where they were.
        for _ in 0..<10 {
            guard !isOutOfView(line(27)) else { break }
            scrollView.scroll(byDeltaX: 0, deltaY: 200)
        }
        XCTAssertTrue(isOutOfView(line(27)), "Scrolling up should move the newest line out of view.")
        // The lowest line still in view marks the reader's position; record it once the wheel settles.
        var readingFrame = CGRect.null
        _ = waitUntil({
            let frame = (1...26).reversed().map(line).first(where: isInView)?.frame ?? .null
            defer { readingFrame = frame }
            return frame == readingFrame
        }, timeout: 3)
        let readingLine = try XCTUnwrap((1...26).reversed().map(line).first(where: isInView), "Scrolling up should leave earlier lines in view to read.")
        readingFrame = readingLine.frame
        try release(2)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready(3).path) }, timeout: 20), "The fixture should hold the third streamed stage.")
        // The transcript can virtualize the new row while the reader is scrolled up.
        XCTAssertTrue(waitUntil({
            let response = try? runCLI(["conversation", "history", taskID])
            let history = response?["result"] as? [String: Any]
            let messages = history?["messages"] as? [[String: Any]] ?? []
            return messages.contains { ($0["text"] as? String)?.hasPrefix("Streamed follow line 35:") == true }
        }, timeout: 10), "The third stage should reach history while the reader stays above it.")
        // Give a wrongly resumed follow time to move the viewport before judging it.
        _ = waitUntil({ !isOutOfView(line(35)) }, timeout: 2)
        XCTAssertTrue(isOutOfView(line(35)), "After scrolling up, new lines should arrive below without pulling the reader down; line=\(line(35).frame), viewport=\(scrollView.frame).")
        XCTAssertLessThanOrEqual(abs(readingLine.frame.minY - readingFrame.minY), 4, "The line being read should stay where it was while new lines arrive below; before=\(readingFrame), after=\(readingLine.frame).")
        attachScreenshot(named: "Scrolled up while the reply keeps streaming")

        // Scrolling back to the bottom resumes following.
        for _ in 0..<30 {
            guard !isInView(line(35)) else { break }
            scrollView.scroll(byDeltaX: 0, deltaY: -300)
        }
        for _ in 0..<3 { scrollView.scroll(byDeltaX: 0, deltaY: -300) }
        XCTAssertTrue(isInView(line(35)), "Scrolling down should reach the newest line.")
        try release(3)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready(4).path) }, timeout: 20), "The fixture should hold the fourth streamed stage.")
        XCTAssertTrue(line(43).waitToExist(timeout: 10), "The fourth stage's lines should stream in.")
        XCTAssertTrue(waitUntil({ isInView(line(43)) }, timeout: 5), "Back at the bottom, following should resume and keep the newest line in view while the turn runs; line=\(line(43).frame), viewport=\(scrollView.frame).")
        attachScreenshot(named: "Following resumed at the bottom")
        // The held reply is far taller than the viewport, so its bottom is its newest line.
        assertTranscriptEndsWithoutOverscroll(question: question, lastRow: line(43), in: scrollView, turnFitsViewport: false)
        // A conversation reopened while its turn is still running opens at the newest line, not
        // at the turn's question, and follows the reply from there.
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 10), "The running conversation should return to the board before reopening.")
        openTask(named: title)
        XCTAssertTrue(waitUntil({ isInView(line(43)) }, timeout: 15), "A conversation reopened mid-turn should open at its newest line; line=\(line(43).frame), viewport=\(scrollView.frame).")
        XCTAssertTrue(isOutOfView(question), "A conversation reopened mid-turn should open at the end of the reply, past its question; question=\(question.frame), viewport=\(scrollView.frame).")
        attachScreenshot(named: "Reopened running conversation opens at its newest line")
        // Nothing scrolls from here on: only following keeps the next stage's lines in view.
        try release(4)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready(5).path) }, timeout: 20), "The fixture should hold the fifth streamed stage.")
        XCTAssertTrue(line(51).waitToExist(timeout: 10), "The fifth stage's lines should stream into the reopened conversation.")
        XCTAssertTrue(waitUntil({ isInView(line(51)) }, timeout: 5), "A conversation reopened mid-turn should keep following the reply while it runs; line=\(line(51).frame), viewport=\(scrollView.frame).")
        XCTAssertTrue(isOutOfView(line(35)), "Following the reopened reply should carry its earlier lines out of view; line=\(line(35).frame), viewport=\(scrollView.frame).")
        attachScreenshot(named: "Reopened running conversation keeps following")
        try release(5)
        XCTAssertTrue(finalLine.waitToExist(timeout: 30), "The final line should arrive once the reply is released.")
        XCTAssertTrue(waitUntil({ isInView(finalLine) }, timeout: 10), "The settled turn should leave its final line in view; line=\(finalLine.frame), viewport=\(scrollView.frame).")
        // Settling folds the streamed lines into Worked for, so the settled turn fits the
        // viewport again and its question returns to the top.
        assertTranscriptEndsWithoutOverscroll(question: question, lastRow: try latestMessageRow(titled: title), in: scrollView, turnFitsViewport: false)
        attachScreenshot(named: "Scrolled to the bottom of the settled reply")

        // A follow-up whose turn fits the viewport is pinned to the top, and the space below it
        // is sized from the turn as it settles, tool row and answer included, not from the
        // question alone at the moment it was sent.
        let followUp = "Summarize the release notes."
        let closing = app.groups.matching(NSPredicate(format: "label CONTAINS %@", "Tell me if you want the upgrade command.")).firstMatch
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText(followUp)
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ self.fixtureTurnCount(executable, containing: followUp) > 0 && self.noTurnIsRunning() }, timeout: 30),
                      "The follow-up turn should finish.")
        XCTAssertTrue(closing.waitToExist(timeout: 10), "The follow-up's answer should render.")
        assertTranscriptEndsWithoutOverscroll(question: transcriptMessage(followUp), lastRow: try latestMessageRow(titled: title), in: scrollView, turnFitsViewport: false)
        attachScreenshot(named: "Scrolled to the bottom after a short follow-up")

        // Reopening the settled conversation is a fresh view that opens on the newest turn, with
        // the earlier one held back above it; scrolling straight down must reach the same end.
        element("back-to-board-button").click()
        openTask(named: title)
        XCTAssertTrue(closing.waitToExist(timeout: 10), "The reopened conversation should show the newest answer.")
        assertTranscriptEndsWithoutOverscroll(question: transcriptMessage(followUp), lastRow: try latestMessageRow(titled: title), in: scrollView, turnFitsViewport: false)
        attachScreenshot(named: "Reopened conversation scrolled to the bottom")
    }
    // case-contract: test_claude_earlier_turn_tool_calls_render_inline | A Claude Code fixture turn that writes commentary, runs shell commands (one failing) and an MCP call, then answers keeps each call in Playhouse's own transcript placed after the message written before it. Once a later turn starts, CLI/XPC history still returns the earlier turn's calls as timeline activities, apart from the latest turn's activities: each shell call carries its stated purpose, its exact command and the output it returned, the failing call reports failed, and the MCP call exposes neither its arguments nor its raw result. A history page returns only the calls placed on its own messages, so the newest page carries none of them and the page before it carries them all. While its turn is the latest, a call stays in Worked for and is not shown inline. Once a later turn starts, the visible conversation shows a single earlier call inline and three consecutive calls in a collapsed group after the second message. Expanding the group reveals each earlier call in order, each shell call as one line with the tool's name and the start of its command, a command longer than the row or spanning several lines cut to its first line with an ellipsis, which expands to its purpose and full IN and OUT blocks; the MCP row has no IN or OUT block, the turn's answer renders a numbered list written right under a paragraph line as separate items whose inline code text is unchanged, and the group is collapsed again after reopening the task.
    func test_claude_earlier_turn_tool_calls_render_inline() throws {
        try assertEarlierTurnToolCallsRenderInline(
            provider: "claude", executableName: "claude-fixture-timeline-tools",
            callIDs: ["toolu_timeline_status", "toolu_timeline_list", "toolu_timeline_fail", "toolu_timeline_mcp"],
            summaries: ["Check repository status", "List fixture files"]
        )
    }
    // case-contract: test_codex_earlier_turn_tool_calls_render_inline | A Codex app-server fixture thread whose earlier turn reports commentary, command executions (one failing) and an MCP call between its messages keeps those items in their place in history: once a later turn starts, CLI/XPC history returns each earlier call as a timeline activity placed after the message the thread listed before it, with its working directory, exact command and aggregated output, the failing command reports failed, and the MCP call exposes neither its arguments nor its raw result. Commentary on either side of a call stays a separate message instead of merging across it. A history page returns only the calls placed on its own messages, so the newest page carries none of them and the page before it carries them all. While its turn is the latest, a call stays in Worked for and is not shown inline. Once a later turn starts, the visible conversation shows a single earlier call inline and three consecutive calls in a collapsed group after the second message. Expanding the group reveals each earlier call in order, each shell call as one line with the tool's name and the start of its command, a command longer than the row or spanning several lines cut to its first line with an ellipsis, which expands to its working directory and full IN and OUT blocks; the MCP row has no IN or OUT block, the turn's answer renders a numbered list written right under a paragraph line as separate items whose inline code text is unchanged, and the group is collapsed again after reopening the task.
    func test_codex_earlier_turn_tool_calls_render_inline() throws {
        try assertEarlierTurnToolCallsRenderInline(
            provider: "codex", executableName: "codex-fixture-unique-turns-timeline-tool-calls",
            callIDs: ["item_timeline_status", "item_timeline_list", "item_timeline_fail", "item_timeline_mcp"],
            summaries: ["in /tmp/playhouse-fixture", "in /tmp/playhouse-fixture"]
        )
    }
    // case-contract: test_claude_running_turn_shows_tool_calls_after_their_messages | A Claude Code fixture turn that writes commentary, runs a shell call, writes more commentary and then runs further calls streams every update of each call with the message it follows, the same message Playhouse's transcript records, and CLI/XPC history read while the turn is still the latest returns each call with that message. Working for starts expanded and a Thinking spinner appears while a tool is running. The spinner disappears once the tools finish, before the answer, and stays gone when the turn settles. While the turn runs, the first call stays on its own line below its message. The next call also starts on its own line below the second message. A second call after that same message replaces both rows with a collapsed 2 tool calls disclosure. Expanding it reveals the original rows in order, with the second still running after the delay for showing a standalone process, and collapsing hides both again. Once the turn finishes, Worked for folds closed; opening it shows a collapsed 3 tool calls group, which reveals all three calls when expanded. A fresh CLI/XPC read retains the individual calls in order with the same message anchors.
    func test_claude_running_turn_shows_tool_calls_after_their_messages() throws {
        let executable = dataDirectory.appendingPathComponent("claude-fixture-timeline-tools")
        try copyFixtureFile(at: WorkspaceFixture.root.appendingPathComponent("claude-fixture-ui"), to: executable)
        claudeFixtureExecutable = executable.path
        try Data("Playhouse test owns this Claude Code protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-claude-fixture-owner"))
        // The fixture holds its turn after the call that followed its second message.
        let ready = URL(fileURLWithPath: executable.path + ".timeline-tools-ready")
        let release = URL(fileURLWithPath: executable.path + ".timeline-tools-release")
        try "hold\n".write(toFile: executable.path + ".timeline-tools-pause", atomically: true, encoding: .utf8)
        defer { try? "release\n".write(to: release, atomically: true, encoding: .utf8) }
        let groupReady = URL(fileURLWithPath: executable.path + ".timeline-tools-group-ready")
        let groupRelease = URL(fileURLWithPath: executable.path + ".timeline-tools-group-release")
        try "hold\n".write(toFile: executable.path + ".timeline-tools-group-pause", atomically: true, encoding: .utf8)
        defer { try? "release\n".write(to: groupRelease, atomically: true, encoding: .utf8) }
        let toolsFinished = URL(fileURLWithPath: executable.path + ".timeline-tools-finished-ready")
        let answerRelease = URL(fileURLWithPath: executable.path + ".timeline-tools-finished-release")
        try "hold\n".write(toFile: executable.path + ".timeline-tools-finished-pause", atomically: true, encoding: .utf8)
        defer { try? "release\n".write(to: answerRelease, atomically: true, encoding: .utf8) }
        let callIDs = ["toolu_timeline_status", "toolu_timeline_list", "toolu_timeline_fail", "toolu_timeline_mcp"]
        let title = "Running turn tool calls"
        launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude"])
        let taskID = try taskID(named: title)
        openTask(named: title)
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Please show-tool-calls-inline.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready.path) }, timeout: 30),
                      "The fixture should hold its turn after listing the files.")

        func visibleText(_ text: String) -> XCUIElement {
            app.groups.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        let scrollView = element("conversation-scroll-view")
        let intro = visibleText("I'll check the repository status first.")
        let middle = visibleText("The status is clean. Next I'll list the files and run the check.")
        let statusRow = element("conversation-tool-call-\(callIDs[0])")
        let listRow = element("conversation-tool-call-\(callIDs[1])")
        XCTAssertTrue(listRow.waitToExist(timeout: 10), "A running turn's call should show after the message it followed.")
        XCTAssertTrue(statusRow.exists && intro.exists && middle.exists, "The running turn's messages and its first call should be shown.")
        // Each call joined its message's rows while it ran and settles there.
        for row in [statusRow, listRow] {
            XCTAssertTrue(waitUntil({ row.label.contains("Completed") }, timeout: 10), "The call should settle to Completed in place: \(row.label)")
        }
        XCTAssertTrue(scrollFullyIntoView(listRow, in: scrollView))
        XCTAssertLessThan(intro.frame.minY, statusRow.frame.minY, "The first call should render below the message written before it.")
        XCTAssertLessThan(statusRow.frame.minY, middle.frame.minY, "The first call should render above the next message.")
        XCTAssertLessThan(middle.frame.minY, listRow.frame.minY,
                          "A call made after a progress message should render below it, not above it in Working for.")
        let disclosure = element("codex-activity-disclosure")
        XCTAssertEqual(disclosure.value as? String, "Expanded, down chevron", "Working for starts expanded for tool calls.")
        for id in callIDs.prefix(2) {
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "codex-activity-row-\(id)").firstMatch.exists,
                           "A call shown after its message should not also be listed in Working for: \(id)")
        }
        attachScreenshot(named: "Running turn shows each call after its message")
        attachScreenshot(named: "Running turn's calls between its messages", around: [intro, middle, listRow])

        let group = element("conversation-tool-group-\(callIDs[1])")
        XCTAssertFalse(group.exists, "A single call keeps its own row.")
        try "release\n".write(to: release, atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: groupReady.path) }, timeout: 10))
        XCTAssertTrue(group.waitToExist(timeout: 10))
        XCTAssertEqual(group.label, "2 tool calls")
        XCTAssertEqual(group.value as? String, "collapsed")
        XCTAssertFalse(listRow.exists)
        XCTAssertFalse(element("conversation-tool-call-\(callIDs[2])").exists)
        XCTAssertTrue(statusRow.exists, "Commentary separates the first call from the group.")
        XCTAssertTrue(revealInConversation(group))
        attachAppWindowScreenshot(named: "Consecutive tool calls collapsed")
        attachElementScreenshot(group, named: "Two tool calls")
        group.click()
        XCTAssertTrue(listRow.waitToExist(timeout: 5))
        let secondRow = element("conversation-tool-call-\(callIDs[2])")
        XCTAssertTrue(secondRow.waitToExist(timeout: 5))
        XCTAssertLessThan(listRow.frame.minY, secondRow.frame.minY)
        let promotionDeadline = Date().addingTimeInterval(1.2)
        XCTAssertTrue(waitUntil({ Date() >= promotionDeadline }, timeout: 3))
        XCTAssertTrue(secondRow.exists && secondRow.label.contains("In progress"))
        XCTAssertTrue(element("codex-activity-thinking").waitToExist(timeout: 5), "The loader stays visible while a tool runs.")
        XCTAssertEqual(group.value as? String, "expanded")
        XCTAssertFalse(element("codex-activity-row-\(callIDs[2])").exists, "The running call stays in the group.")
        XCTAssertTrue(revealInConversation(secondRow))
        attachAppWindowScreenshot(named: "Consecutive tool calls expanded")
        XCTAssertTrue(revealInConversation(group))
        group.click()
        XCTAssertTrue(waitUntil({ !listRow.exists && !secondRow.exists }, timeout: 5))
        try "release\n".write(to: groupRelease, atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: toolsFinished.path) }, timeout: 10))
        XCTAssertTrue(waitUntil({ !self.element("codex-activity-thinking").exists }, timeout: 5))
        XCTAssertTrue(disclosure.label.hasPrefix("Working for"), "Thinking stops once the tools finish, before the answer.")
        try "release\n".write(to: answerRelease, atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil({
            let history = (try? self.runCLI(["conversation", "history", taskID]))?["result"] as? [String: Any]
            let messages = history?["messages"] as? [[String: Any]] ?? []
            let runtime = (try? self.runCLI(["conversation", "runtime"]))?["result"] as? [String: Any]
            let task = (try? self.runCLI(["task", "get", taskID]))?["result"] as? [String: Any]
            guard let session = task?["claudeSessionID"] as? String else { return false }
            return messages.contains { $0["phase"] as? String == "final_answer" }
                && !(runtime?["activeThreadIDs"] as? [String] ?? []).contains(session)
        }, timeout: 40), "The fixture turn should finish with an answer.")
        // The finished turn folds its progress, and the calls with it, into Worked for.
        XCTAssertTrue(waitUntil({ callIDs.allSatisfy { !self.element("conversation-tool-call-\($0)").exists } }, timeout: 10),
                      "Once the turn finishes, its calls leave the transcript.")
        XCTAssertFalse(group.exists, "The inline group leaves with its calls when the turn settles.")
        XCTAssertTrue(waitUntil({ !self.element("codex-activity-thinking").exists }, timeout: 5))
        XCTAssertTrue(waitUntil({ disclosure.value as? String == "Collapsed, right chevron" }, timeout: 5),
                      "The final answer folds Worked for closed.")
        XCTAssertTrue(expandLatestWorkedFor(), "The finished turn should offer its Worked for list.")
        let details = element("codex-activity-details")
        let workedGroup = element("codex-activity-tool-group-\(callIDs[1])")
        XCTAssertTrue(workedGroup.waitToExist(timeout: 5))
        XCTAssertEqual(workedGroup.label, "3 tool calls")
        XCTAssertEqual(workedGroup.value as? String, "collapsed")
        XCTAssertTrue(revealInConversation(disclosure))
        attachAppWindowScreenshot(named: "Worked for open with tool calls collapsed")
        attachElementScreenshot(workedGroup, named: "Collapsed finished tool group")
        openToolCallGroup(workedGroup.identifier)
        for id in callIDs {
            XCTAssertTrue(details.descendants(matching: .any).matching(identifier: "codex-activity-row-\(id)").firstMatch.waitToExist(timeout: 5),
                          "Worked for should list the finished turn's call \(id).")
        }
        attachScreenshot(named: "Finished turn folds its calls into Worked for")
    }
    // case-contract: test_conversation_rejects_invalid_image_attachments | Malformed image data is rejected with a visible composer error and an invalid_argument bridge response, without creating conversation history or advancing task status.
    func test_conversation_rejects_invalid_image_attachments() throws {
        launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Invalid image conversation", roots: [fixture.primary.path])
        openTask(named: "Invalid image conversation")
        let invalid = dataDirectory.appendingPathComponent("invalid-chat-image.png")
        try Data("not an image".utf8).write(to: invalid)
        let composer = element("message-composer")
        XCTAssertTrue(composer.waitToExist(timeout: 10))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(try Data(contentsOf: invalid), forType: .png)
        composer.click()
        composer.typeKey("v", modifierFlags: .command)
        let error = element("codex-chat-error")
        XCTAssertTrue(error.waitToExist(timeout: 5), "Pasting malformed image bytes should show a visible validation error.")
        XCTAssertTrue(error.label.localizedCaseInsensitiveContains("valid images"))
        XCTAssertTrue(element("send-message-button").isEnabled == false, "An invalid image must not enable send.")

        let taskID = try taskID(named: "Invalid image conversation")
        let bridgeResult = try runCLI(["conversation", "send", taskID, "--image", invalid.path], expectedStatus: 2)
        XCTAssertEqual((bridgeResult["error"] as? [String: Any])?["code"] as? String, "invalid_argument")
        XCTAssertEqual(try taskRecord(id: taskID)?["status"] as? String, "Backlog")
        let history = try runCLI(["conversation", "history", taskID])["result"] as? [String: Any]
        XCTAssertEqual((history?["messages"] as? [Any])?.count, 0)
    }
    // case-contract: test_conversation_shows_mcp_and_dynamic_tool_activity | MCP and dynamic tool lifecycle updates coalesce by stable item ID into distinct visible conversation rows; each call reports its start and measured duration, and completed durations persist through history reload. While a tool call holds the sent turn active, the transcript never shows blank space: the submitted user message is in view, or, once the turn's activity has outgrown the viewport and the transcript follows it, the message sits above the latest live activity, which is in view. The three MCP and dynamic calls start together in a collapsed group with the fixture's setup call. After the reader expands it, the long running command joins the group and the group stays expanded. The command stays inside the group while running and as it completes. The conversation header has no live activity line while responding. Working for starts expanded, with tool groups collapsed, including after reopening the task mid-turn. A Thinking spinner is visible while tools are running, whether the section is collapsed or open, and disappears once they finish. Every in-flight call is readable from mid-turn history. A collapse the reader performs mid-turn is honored and survives the activity updates that follow, and the final answer folds the section into a collapsed Worked for. The expanded Working for list shows each call's live duration; each finished call is one line until the reader expands it, which reveals its detail and completed duration, and collapsing returns it to one line. In-progress, completed, and failed statuses, server/tool identity, and safe result summaries render without duplicate rows in the live turn and in history reloaded from Playhouse's store. Arguments and raw result text are never exposed. Reopening the settled turn shows the settled call count before expansion, and the deferred history read carries only the group summary for those calls.
    func test_conversation_shows_mcp_and_dynamic_tool_activity() throws {
        codexFixtureExecutable = WorkspaceFixture.root.appendingPathComponent("codex-fixture-tool-activity").path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: try XCTUnwrap(codexFixtureExecutable)))
        // Hold the long command until the reader opens the group.
        let commandStart = try XCTUnwrap(codexFixtureExecutable) + ".tool-command-start"
        for suffix in ["-ready", "-release"] { try? FileManager.default.removeItem(atPath: commandStart + suffix) }
        try "hold\n".write(toFile: commandStart + "-pause", atomically: true, encoding: .utf8)
        defer {
            try? "release\n".write(toFile: commandStart + "-release", atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: commandStart + "-pause")
        }
        launchApp(defaultParent: fixture.primary.path)
        _ = try runCLI(["task", "create", "--title", "Tool activity", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try taskID(named: "Tool activity")
        openTask(named: "Tool activity")
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Show tool activity.")
        element("send-message-button").click()

        let fixture = URL(fileURLWithPath: try XCTUnwrap(codexFixtureExecutable))
        let toolReady = URL(fileURLWithPath: fixture.path + ".tool-ready")
        let toolReleaseLatest = URL(fileURLWithPath: fixture.path + ".tool-release-latest")
        let toolRelease = URL(fileURLWithPath: fixture.path + ".tool-release")
        defer {
            try? "Release newest tool after assertion failure.\n".write(to: toolReleaseLatest, atomically: true, encoding: .utf8)
            try? "Release tool completions after assertion failure.\n".write(to: toolRelease, atomically: true, encoding: .utf8)
        }
        let activityDisclosure = element("codex-activity-disclosure")
        let activityDetails = element("codex-activity-details")
        let thinking = element("codex-activity-thinking")
        let group = element("codex-activity-tool-group-item_playhouse_subagent")
        let latestActiveRow = element("codex-activity-row-item_fixture_active_long_command")
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: commandStart + "-ready") }, timeout: 20), "The other tool calls should have started.")
        XCTAssertTrue(waitUntil({
            activityDisclosure.exists && activityDisclosure.value as? String == "Expanded, down chevron" && thinking.exists
        }, timeout: 10), "Running tools should show Thinking alongside the expanded work disclosure.")
        XCTAssertTrue(waitUntil({ group.exists && group.label == "4 tool calls" }, timeout: 15),
                      "The setup call and all three MCP and dynamic calls should be grouped.")
        XCTAssertEqual(group.value as? String, "collapsed")
        XCTAssertTrue(revealInConversation(group))
        attachAppWindowScreenshot(named: "Working for open with tool calls collapsed")
        attachElementScreenshot(group, named: "Collapsed running tool group")
        openToolCallGroup(group.identifier)
        try "release\n".write(toFile: commandStart + "-release", atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: toolReady.path) }, timeout: 20), "The fixture should pause after the tool start notifications.")
        XCTAssertTrue(waitUntil({ group.label == "5 tool calls" }, timeout: 5))
        XCTAssertEqual(group.value as? String, "expanded", "An incoming call should leave the group expanded.")
        XCTAssertTrue(latestActiveRow.waitToExist(timeout: 5))
        XCTAssertFalse(element("current-activity-indicator").exists, "The conversation header should not show a live activity line while responding.")
        // The open Working for list can outgrow the viewport, and then the transcript follows
        // the live activity. Either way the viewport must show the turn, never blank space.
        let sentMessage = transcriptMessage("Show tool activity.")
        let transcriptViewport = element("conversation-scroll-view")
        XCTAssertTrue(waitUntil({
            let viewport = transcriptViewport.frame
            let message = sentMessage.frame
            let latest = latestActiveRow.frame
            guard sentMessage.exists else { return false }
            if viewport.contains(message) { return true }
            return message.maxY <= latest.minY && viewport.contains(latest)
        }, timeout: 5), "While the sent turn is still held active, the transcript must show the submitted message, or the latest live activity below it, instead of blank space.")
        XCTAssertLessThan(latestActiveRow.frame.height, 45, "The long active command should remain a single truncated line.")
        XCTAssertEqual(activityDisclosure.value as? String, "Expanded, down chevron")
        XCTAssertTrue(activityDetails.waitToExist(timeout: 5), "Expanding Working for should list its tool activity.")
        XCTAssertTrue(element("codex-activity-row-item_fixture_mcp_call").waitToExist(timeout: 10))
        XCTAssertTrue(thinking.exists, "Opening Working for should leave the live loader visible.")
        attachAppWindowScreenshot(named: "Expanded tool activity with Thinking")
        // Activity rows are groups that stay one line until expanded; their details and
        // durations are child texts of the expanded row, so reading them expands it.
        func rowText(_ id: String) -> String {
            let toggle = element("codex-activity-toggle-\(id)")
            if toggle.exists, toggle.value as? String == "collapsed" {
                bringIntoTranscriptViewport(toggle, scrollView: element("conversation-scroll-view"))
                toggle.click()
                XCTAssertTrue(element("codex-activity-duration-\(id)").waitToExist(timeout: 5), "Expanding \(id) shows its duration.")
            }
            return [element("codex-activity-row-\(id)").label,
                    element("codex-activity-detail-\(id)").value as? String ?? "",
                    element("codex-activity-duration-\(id)").value as? String ?? ""].joined(separator: " ")
        }
        func containsPositiveDuration(_ value: String) -> Bool {
            value.range(of: #"Duration · [1-9][0-9]* ms"#, options: .regularExpression) != nil
        }
        func containsPositiveRunningDuration(_ value: String) -> Bool {
            value.range(of: #"Running · [1-9][0-9]* ms"#, options: .regularExpression) != nil
        }
        let mcpRow = activityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_mcp_call").firstMatch
        let dynamicRow = activityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_call").firstMatch
        let legacyDynamicRow = activityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_legacy").firstMatch
        let commandRow = activityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_active_long_command").firstMatch
        XCTAssertTrue(mcpRow.waitToExist(timeout: 10), "Older MCP calls should remain inside expanded Working for.")
        XCTAssertTrue(dynamicRow.waitToExist(timeout: 10), "Older dynamic calls should remain inside expanded Working for.")
        XCTAssertTrue(legacyDynamicRow.waitToExist(timeout: 10), "The legacy dynamic call should remain inside expanded Working for.")
        XCTAssertTrue(commandRow.exists, "The active command stays inside its group.")
        XCTAssertTrue(latestActiveRow.label.contains("In progress"))
        for identifier in ["item_fixture_mcp_call", "item_fixture_dynamic_call"] {
            let liveDuration = activityDetails.descendants(matching: .any).matching(identifier: "codex-activity-duration-\(identifier)").firstMatch
            XCTAssertTrue(liveDuration.exists, "Expanded Working for should show a live duration for \(identifier).")
            XCTAssertTrue(containsPositiveRunningDuration(liveDuration.value as? String ?? ""), "The live duration for \(identifier) should contain positive elapsed time in milliseconds.")
        }
        XCTAssertTrue(mcpRow.label.contains("In progress"))
        XCTAssertTrue(dynamicRow.label.contains("In progress"))
        // Leaving and reopening the task mid-turn lands on the same open section,
        // with this turn's calls still readable; a cold reopen cannot reconstruct
        // the live elapsed-time display the continuously-open window shows above,
        // so this checks status and content, not the running duration.
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 10))
        openTask(named: "Tool activity")
        XCTAssertTrue(activityDisclosure.waitToExist(timeout: 20))
        XCTAssertTrue(waitUntil({ activityDisclosure.value as? String == "Expanded, down chevron" }, timeout: 15))
        XCTAssertTrue(thinking.waitToExist(timeout: 10), "The reopened live turn should still show Thinking.")
        XCTAssertTrue(group.waitToExist(timeout: 10))
        XCTAssertEqual(group.value as? String, "collapsed")
        openToolCallGroup("codex-activity-tool-group-item_playhouse_subagent")
        XCTAssertTrue(mcpRow.waitToExist(timeout: 10), "Reopening mid-turn should still show in-flight calls inside Working for.")
        XCTAssertTrue(dynamicRow.waitToExist(timeout: 5))
        XCTAssertTrue(legacyDynamicRow.waitToExist(timeout: 5))
        XCTAssertTrue(mcpRow.label.contains("In progress"), "A reopened in-flight call should still read as in progress.")
        XCTAssertTrue(commandRow.waitToExist(timeout: 10), "The reopened window should still show the latest active call in its group.")
        // The open section is a default, not a lock: a reader can fold it mid-turn,
        // and it must stay folded across the activity updates that follow. The reopened window
        // follows the live turn to its bottom, which can leave the disclosure above the viewport.
        bringIntoTranscriptViewport(activityDisclosure, scrollView: element("conversation-scroll-view"))
        XCTAssertTrue(waitForStableFrame(activityDisclosure) && activityDisclosure.isHittable, "The open section's disclosure should be in view before folding it.")
        activityDisclosure.click()
        XCTAssertTrue(waitUntil({ !activityDetails.exists }, timeout: 5), "Collapsing mid-turn should hide this turn's activity rows.")
        XCTAssertFalse(element("codex-activity-row-item_fixture_mcp_call").exists)
        XCTAssertFalse(element("codex-activity-row-item_fixture_dynamic_call").exists)
        XCTAssertTrue(thinking.exists, "Thinking stays visible when Working for is manually collapsed.")
        attachScreenshot(named: "A reader can fold the section while the turn runs")
        try "Finish the newest call first.\n".write(to: toolReleaseLatest, atomically: true, encoding: .utf8)
        let commandCompleted = URL(fileURLWithPath: fixture.path + ".tool-active-command-completed")
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: commandCompleted.path) }, timeout: 10))
        XCTAssertEqual(activityDisclosure.value as? String, "Collapsed, right chevron",
                       "An activity update arriving mid-turn must not reopen a section the reader folded.")
        XCTAssertFalse(activityDetails.exists, "The reader's mid-turn collapse should survive the completing command.")
        activityDisclosure.click()
        XCTAssertTrue(activityDetails.waitToExist(timeout: 5), "Expanded Working for should contain tool activity rows.")
        XCTAssertTrue(waitUntil({ commandRow.waitToExist(timeout: 0.1) }, timeout: 10), "A completed command should move inside Working for.")
        XCTAssertTrue(commandRow.label.contains("Completed"), "The command should read Completed once the section is reopened.")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_mcp_call").count, 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_call").count, 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_legacy").count, 1)
        try "Release tool completions.\n".write(to: toolRelease, atomically: true, encoding: .utf8)
        func activityRow(_ id: String) -> XCUIElement {
            element("codex-activity-details").descendants(matching: .any).matching(identifier: "codex-activity-row-\(id)").firstMatch
        }
        func activityRowShows(_ id: String, _ status: String) -> Bool {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@", "codex-activity-row-\(id)", status
            )).firstMatch.exists
        }
        // The final answer folds the turn's activity into a collapsed Worked for; open it once settled.
        XCTAssertTrue(waitUntil({ self.element("codex-activity-disclosure").exists && self.element("codex-activity-disclosure").label.hasPrefix("Worked for") }, timeout: 30), "The turn should settle into Worked for.")
        XCTAssertTrue(waitUntil({ self.element("codex-activity-disclosure").value as? String == "Collapsed, right chevron" }, timeout: 5),
                      "The final answer should fold the section into a collapsed Worked for.")
        XCTAssertTrue(waitUntil({ !thinking.exists }, timeout: 5), "Thinking should stop when the tools finish.")
        XCTAssertFalse(activityDetails.exists, "A collapsed Worked for hides the turn's activity rows.")
        attachScreenshot(named: "Worked for closes when the final answer arrives")
        XCTAssertTrue(expandActivityDetails(), "The settled Worked for opens.")
        XCTAssertTrue(waitUntil({
            let shown = activityRowShows("item_fixture_mcp_call", "Completed")
                && activityRowShows("item_fixture_dynamic_call", "Failed")
                && activityRowShows("item_fixture_dynamic_legacy", "Completed")
            // Expanded rows can extend below the visible transcript.
            if !shown { self.element("conversation-scroll-view").scroll(byDeltaX: 0, deltaY: -200) }
            return shown
        }, timeout: 30), "Lifecycle completions should update the existing rows.")
        let completedMcpRow = activityRow("item_fixture_mcp_call")
        let completedDynamicRow = activityRow("item_fixture_dynamic_call")
        let completedLegacyDynamicRow = activityRow("item_fixture_dynamic_legacy")
        // A finished row is one line; expanding it shows its detail and duration.
        XCTAssertLessThan(completedDynamicRow.frame.height, 45, "A collapsed tool row is a single line: \(completedDynamicRow.frame)")
        XCTAssertFalse(element("codex-activity-detail-item_fixture_dynamic_call").exists, "A collapsed row hides its detail.")
        XCTAssertFalse(element("codex-activity-duration-item_fixture_dynamic_call").exists, "A collapsed row hides its duration.")
        let dynamicToggle = element("codex-activity-toggle-item_fixture_dynamic_call")
        XCTAssertEqual(dynamicToggle.value as? String, "collapsed")
        bringIntoTranscriptViewport(completedDynamicRow, scrollView: element("conversation-scroll-view"))
        attachElementScreenshot(completedDynamicRow, named: "Collapsed tool row is one line")
        dynamicToggle.click()
        let dynamicDetail = element("codex-activity-detail-item_fixture_dynamic_call")
        XCTAssertTrue(dynamicDetail.waitToExist(timeout: 5), "Expanding a row shows its detail.")
        XCTAssertTrue("\(dynamicDetail.label) \(dynamicDetail.value as? String ?? "")".contains("Tool call failed"))
        XCTAssertEqual(element("codex-activity-duration-item_fixture_dynamic_call").value as? String, "Duration · 37 ms", "Expanding a row shows its duration.")
        XCTAssertGreaterThan(completedDynamicRow.frame.height, 45, "The expanded row grows past one line: \(completedDynamicRow.frame)")
        attachElementScreenshot(completedDynamicRow, named: "Expanded tool row shows its detail and duration")
        dynamicToggle.click()
        XCTAssertTrue(waitUntil({ !dynamicDetail.exists && completedDynamicRow.frame.height < 45 }, timeout: 5), "Collapsing returns the row to one line.")
        XCTAssertTrue(completedMcpRow.label.contains("MCP · lookup"))
        XCTAssertTrue(rowText("item_fixture_mcp_call").contains("fixture-server"))
        XCTAssertTrue(rowText("item_fixture_mcp_call").contains("Returned 1 result item"))
        XCTAssertTrue(containsPositiveDuration(rowText("item_fixture_mcp_call")), "The completed MCP call should display its positive measured duration in milliseconds.")
        XCTAssertTrue(rowText("item_fixture_dynamic_call").contains("Tool call failed"))
        XCTAssertTrue(rowText("item_fixture_dynamic_call").contains("Duration · 37 ms"))
        XCTAssertTrue(completedDynamicRow.label.contains("Tool · summarize"))
        XCTAssertTrue(completedLegacyDynamicRow.label.contains("Tool · legacySummary"))
        XCTAssertTrue(rowText("item_fixture_dynamic_legacy").contains("Returned 1 result item"))
        XCTAssertTrue(containsPositiveDuration(rowText("item_fixture_dynamic_legacy")), "The completed legacy call should display its positive measured duration in milliseconds.")
        let renderedToolRows = "\(completedMcpRow.label) \(rowText("item_fixture_mcp_call")) \(completedDynamicRow.label) \(rowText("item_fixture_dynamic_call")) \(completedLegacyDynamicRow.label) \(rowText("item_fixture_dynamic_legacy"))"
        XCTAssertFalse(renderedToolRows.contains("RAW_ARGUMENT_SECRET"))
        XCTAssertFalse(renderedToolRows.contains("RAW_RESULT_SECRET"))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_mcp_call").count, 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_call").count, 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_legacy").count, 1)

        let history = try runCLI(["conversation", "history", taskID])["result"] as? [String: Any]
        let savedActivities = history?["activities"] as? [[String: Any]] ?? []
        XCTAssertEqual(savedActivities.filter { $0["id"] as? String == "item_fixture_mcp_call" }.count, 1)
        XCTAssertEqual(savedActivities.filter { $0["id"] as? String == "item_fixture_dynamic_call" }.count, 1)
        element("back-to-board-button").click()
        openTask(named: "Tool activity")
        XCTAssertTrue(waitUntil({ activityDisclosure.value as? String == "Collapsed, right chevron" }, timeout: 15),
                      "The reopened settled turn shows a collapsed Worked for.")
        XCTAssertTrue(expandActivityDetails(activityDisclosure), "The reopened Worked for opens.")
        let reloadedActivityDetails = element("codex-activity-details")
        XCTAssertTrue(reloadedActivityDetails.waitToExist(timeout: 5))
        let reopenedGroup = element("codex-activity-tool-group-item_playhouse_subagent")
        XCTAssertTrue(reopenedGroup.waitToExist(timeout: 5))
        let setup = try XCTUnwrap(savedActivities.first { $0["id"] as? String == "item_playhouse_subagent" })
        let count = savedActivities.filter {
            $0["afterMessageID"] as? String == setup["afterMessageID"] as? String
                && $0["turnID"] as? String == setup["turnID"] as? String
                && $0["childThreadID"] == nil && $0["isContextCompaction"] as? Bool != true
        }.count
        XCTAssertEqual(reopenedGroup.label, "\(count) tool calls")
        XCTAssertFalse(element("codex-activity-row-item_fixture_mcp_call").exists)
        openToolCallGroup("codex-activity-tool-group-item_playhouse_subagent")
        let reloadedMcpRow = reloadedActivityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_mcp_call").firstMatch
        XCTAssertTrue(reloadedMcpRow.waitToExist(timeout: 20), "Completed MCP activity should remain in Working for after history reload.")
        let reloadedDynamicRow = reloadedActivityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_call").firstMatch
        let reloadedLegacyDynamicRow = reloadedActivityDetails.descendants(matching: .any).matching(identifier: "codex-activity-row-item_fixture_dynamic_legacy").firstMatch
        XCTAssertTrue(reloadedDynamicRow.waitToExist(timeout: 10), "Failed dynamic activity should remain after history reload.")
        XCTAssertTrue(reloadedLegacyDynamicRow.waitToExist(timeout: 10), "Legacy dynamic activity should remain after history reload.")
        XCTAssertTrue(reloadedMcpRow.label.contains("MCP · lookup"))
        XCTAssertTrue(reloadedMcpRow.label.contains("Completed"))
        XCTAssertTrue(rowText("item_fixture_mcp_call").contains("fixture-server"))
        XCTAssertTrue(rowText("item_fixture_mcp_call").contains("Returned 1 result item"))
        XCTAssertTrue(containsPositiveDuration(rowText("item_fixture_mcp_call")), "The positive MCP duration must survive history reload in milliseconds.")
        XCTAssertTrue(reloadedDynamicRow.label.contains("Tool · summarize"))
        XCTAssertTrue(reloadedDynamicRow.label.contains("Failed"))
        XCTAssertTrue(rowText("item_fixture_dynamic_call").contains("Tool call failed"))
        XCTAssertTrue(rowText("item_fixture_dynamic_call").contains("Duration · 37 ms"), "Optional duration should survive history reload and render.")
        XCTAssertTrue(reloadedLegacyDynamicRow.label.contains("Tool · legacySummary"))
        XCTAssertTrue(reloadedLegacyDynamicRow.label.contains("Completed"))
        XCTAssertTrue(rowText("item_fixture_dynamic_legacy").contains("Returned 1 result item"))
        XCTAssertTrue(containsPositiveDuration(rowText("item_fixture_dynamic_legacy")), "The positive legacy tool duration must survive history reload in milliseconds.")
        let reloadedToolRows = reloadedMcpRow.label + " " + rowText("item_fixture_mcp_call")
            + " " + reloadedDynamicRow.label + " " + rowText("item_fixture_dynamic_call")
            + " " + reloadedLegacyDynamicRow.label + " " + rowText("item_fixture_dynamic_legacy")
        XCTAssertFalse(reloadedToolRows.contains("RAW_ARGUMENT_SECRET"))
        XCTAssertFalse(reloadedToolRows.contains("RAW_RESULT_SECRET"))
    }
    // case-contract: test_conversation_shows_context_compaction | contextCompaction item/started and item/completed coalesce into one concise timeline event; missing summaries ignore malformed opaque payload fields and never render their data, and the event survives a fresh history reload from Playhouse's transcript store with correct prompt/response ordering. While the compaction runs, its row shows a running time that moves every second and a note that new messages wait until it finishes; both go away when it ends.
    func test_conversation_shows_context_compaction() throws {
        codexFixtureExecutable = WorkspaceFixture.root.appendingPathComponent("codex-fixture-context-compaction").path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: try XCTUnwrap(codexFixtureExecutable)))
        launchApp(defaultParent: fixture.primary.path)
        _ = try runCLI(["task", "create", "--title", "Context compaction", "--prompt", "Fixture task description.", "--root", fixture.primary.path])
        let taskID = try taskID(named: "Context compaction")
        openTask(named: "Context compaction")
        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Compact the context.")
        element("send-message-button").click()

        let executable = URL(fileURLWithPath: try XCTUnwrap(codexFixtureExecutable))
        let ready = URL(fileURLWithPath: executable.path + ".compaction-ready")
        let release = URL(fileURLWithPath: executable.path + ".compaction-release")
        defer { try? "Release compaction after assertion failure.\n".write(to: release, atomically: true, encoding: .utf8) }
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: ready.path) }, timeout: 20))
        let row = element("context-compaction-row-item_playhouse_compaction")
        XCTAssertTrue(row.waitToExist(timeout: 10))
        XCTAssertTrue(row.label.contains("In progress"))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "context-compaction-row-item_playhouse_compaction").count, 1)
        XCTAssertFalse((row.label + " " + (row.value as? String ?? "")).contains("COMPACTION_OPAQUE_SENTINEL"))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "COMPACTION_OPAQUE_SENTINEL")).count, 0)
        let elapsed = element("context-compaction-elapsed-item_playhouse_compaction")
        XCTAssertTrue(elapsed.waitToExist(timeout: 5), "A running compaction shows how long it has run.")
        let firstElapsed = elapsed.value as? String ?? ""
        XCTAssertTrue(firstElapsed.hasSuffix("s"), "The running time reads in seconds: \(firstElapsed)")
        XCTAssertTrue(waitUntil({ (elapsed.value as? String ?? firstElapsed) != firstElapsed }, timeout: 5), "The running time moves while the compaction runs.")
        let note = element("context-compaction-note-item_playhouse_compaction")
        XCTAssertTrue(accessibleLabelOrValue(of: note).contains("New messages wait until it finishes."))
        attachAppWindowScreenshot(named: "Codex context compaction timer and queue note")
        attachElementScreenshot(row, named: "Codex compaction row with elapsed timer")
        try "Release context compaction.\n".write(to: release, atomically: true, encoding: .utf8)
        // Query by label: reading `row.label` while the reload below briefly removes the
        // row is a fatal snapshot error, not a polled false.
        let completedRow = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "context-compaction-row-item_playhouse_compaction", "Completed"
        )).firstMatch
        XCTAssertTrue(waitUntil({ completedRow.exists }, timeout: 20))
        // The turn's end reloads the transcript; the row is briefly absent while
        // that happens, so wait for the reloaded state before counting rows.
        XCTAssertTrue(waitUntil({
            app.descendants(matching: .any).matching(identifier: "context-compaction-row-item_playhouse_compaction").count == 1
        }, timeout: 5), "The completed compaction should remain exactly one row after the transcript reloads.")
        XCTAssertFalse(elapsed.exists, "A finished compaction shows no running time.")
        XCTAssertFalse(element("context-compaction-note-item_playhouse_compaction").exists, "A finished compaction holds no message back.")
        XCTAssertFalse((row.label + " " + (row.value as? String ?? "")).contains("COMPACTION_OPAQUE_SENTINEL"))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "COMPACTION_OPAQUE_SENTINEL")).count, 0)
        let finalMessage = app.staticTexts["Context compaction completed."]
        XCTAssertTrue(finalMessage.waitToExist(timeout: 10))
        XCTAssertLessThan(row.frame.minY, finalMessage.frame.minY)
        let history = try runCLI(["conversation", "history", taskID])["result"] as? [String: Any]
        XCTAssertEqual((history?["activities"] as? [[String: Any]] ?? []).filter { $0["isContextCompaction"] as? Bool == true }.count, 1)
        element("back-to-board-button").click()
        openTask(named: "Context compaction")
        let reloaded = element("context-compaction-row-item_playhouse_compaction")
        XCTAssertTrue(reloaded.waitToExist(timeout: 20))
        XCTAssertTrue(reloaded.label.contains("Completed"))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "context-compaction-row-item_playhouse_compaction").count, 1)
        XCTAssertFalse((reloaded.label + " " + (reloaded.value as? String ?? "")).contains("COMPACTION_OPAQUE_SENTINEL"))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "COMPACTION_OPAQUE_SENTINEL")).count, 0)
        XCTAssertLessThan(reloaded.frame.minY, app.staticTexts["Context compaction completed."].frame.minY)
    }
    // case-contract: test_conversation_loads_newest_messages_before_older_history | Reopening a 120-message conversation, whose turns Playhouse holds in its own store, immediately presents the latest user question, pinned to the top of the viewport with its answer below, which is taller than the viewport and runs on past its bottom. After the opening view is displayed, older messages render in small background batches up to a buffer of ten viewport heights above the pinned question. A short upward scroll uses the existing buffer, and scrolling farther replenishes it while preserving the reader's position and chronological order. A conversation that was empty when it opened establishes no window: when its sent turn streams 100 replies, each stored as its own message in order, it keeps the newest 40 of those 101 messages rendered once the turn settles. Reopened once that turn settles, its 100 replies, all the turn's own with none of them progress that collapses, make a newest turn far longer than what a conversation renders when it opens: it opens at its end on the newest reply, fills the viewport and buffers older replies in small batches, and scrolling up reveals the earlier replies and reaches that question. An in-place provider switch keeps the revealed history and the reader on the newest message, with the switch's divider below it; reopening the conversation after it opens on that same latest turn, pinned the same way, and keeps upward paging working: scrolling on to the top reveals every message, reading the stored page as needed, and reaches the first messages. CLI/XPC history remains complete and ordered across fresh reads and across an in-place provider switch, and a paged read returns only the newest 80 messages with the count of the 40 before them, while paging backward returns those earlier messages in order. While a single turn is held open past the newest history page, reopening during that turn fills the viewport from the newest replies and shows two later user messages in order without repeating the original prompt. The CLI page omits that stored prompt and returns no unrecorded stand-in while the task still marks the submission pending; the previous page preserves its original message ID and timestamp. An explicit submission check after the previous turn proves delivery even when the prompt is outside the page. An anchor at the prompt itself fails that check. The sending view also settles a turn longer than one page without appending its prompt as a new message. If the provider reports failure after writing a long turn, the latest replies remain visible and the delivered prompt stays out of the composer and saved draft.
    func test_conversation_loads_newest_messages_before_older_history() throws {
        // Three live 100-reply turns, a relaunch and a 120-message history paged to its start:
        // about 185 seconds of real work, past the suite's 180-second default.
        executionTimeAllowance = 240
        let fixtureCopy = WorkspaceFixture.root.appendingPathComponent("codex-fixture-long-history-success")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: fixtureCopy.path), "The UI runner must prepare the long-history fixture before launch.")
        codexFixtureExecutable = fixtureCopy.path
        // The case switches provider to reload history in place; the Claude
        // fixture keeps that switch from reaching an installed Claude CLI.
        let claudeExecutable = WorkspaceFixture.root.appendingPathComponent("claude-fixture-ui")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: claudeExecutable.path), "The UI runner must prepare the Claude fixture before launch.")
        claudeFixtureExecutable = claudeExecutable.path
        launchApp(defaultParent: fixture.primary.path)
        try createTaskFixture(title: "Long conversation history", roots: [fixture.primary.path])
        openTask(named: "Long conversation history")

        let composer = element("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 10))
        composer.click()
        composer.typeText("Create a long history.")
        element("send-message-button").click()

        let latest = element("assistant-message-item_long_history_assistant_60")
        let latestQuestion = element("user-message-item_long_history_user_60")
        let oldest = element("user-message-item_long_history_user_1")
        // A conversation that was empty when it opened establishes no window, so the sent
        // turn's one hundred replies keep the newest batch rendered rather than collapsing to the
        // turn being answered.
        let liveScrollView = element("conversation-scroll-view")
        XCTAssertTrue(waitUntil({
            liveScrollView.value as? String == "Showing latest 40 of 101 messages" && self.noTurnIsRunning()
        }, timeout: 60), "The sending window applies the completed page.")
        XCTAssertTrue(transcriptMessage("Live long history reply 100.").waitToExist(timeout: 10), "The newest live reply is rendered.")
        attachScreenshot(named: "long-history-0-live-newest-batch")
        XCTAssertTrue(waitUntil({
            !self.element("codex-working-duration").exists && self.noTurnIsRunning()
        }, timeout: 20), "The sent turn should settle before earlier history is seeded.")
        // The settled turn's one hundred replies are its own, so the newest turn is far longer than
        // what a conversation renders when it opens. Reopened, it opens at its end on its newest
        // messages, and older replies render to fill the viewport and the buffer above it.
        let seededTaskID = try taskID(named: "Long conversation history")
        XCTAssertTrue((liveScrollView.value as? String ?? "").hasSuffix(" of 101 messages"))
        XCTAssertFalse(transcriptContains("Create a long history."), "The completed page must not append the off-page prompt.")
        let liveHistory = try XCTUnwrap(try runCLI(["conversation", "history", seededTaskID])["result"] as? [String: Any])
        let liveQuestionID = try XCTUnwrap(((liveHistory["messages"] as? [[String: Any]])?.first)?["id"] as? String)
        openTask(named: "Long conversation history")
        let reopenedLive = element("conversation-scroll-view")
        func reopenedLiveCount() -> Int {
            (reopenedLive.value as? String ?? "").split(separator: " ").compactMap { Int($0) }.first ?? 0
        }
        let newestLiveReply = transcriptMessage("Live long history reply 100.")
        XCTAssertTrue(waitUntil({
            (reopenedLive.value as? String ?? "").hasSuffix(" of 101 messages") && newestLiveReply.exists
                && reopenedLive.frame.intersects(newestLiveReply.frame)
        }, timeout: 20), "Reopening a long newest turn should show its newest reply; value=\(reopenedLive.value as? String ?? "nil").")
        // The window fills the viewport and buffers older replies a few at a time, then rests.
        var settledCount = reopenedLiveCount()
        var settledSince = Date()
        XCTAssertTrue(waitUntil({
            let count = reopenedLiveCount()
            if count != settledCount { settledCount = count; settledSince = Date() }
            return Date().timeIntervalSince(settledSince) >= 1.5
        }, timeout: 15), "The opening window should stop growing once the buffer is ready.")
        // Six messages open the window; one-line replies that short leave the viewport to fill.
        XCTAssertGreaterThan(settledCount, 6, "The messages above the newest few should render to fill the viewport and its buffer; rendered=\(settledCount).")
        XCTAssertGreaterThanOrEqual(newestLiveReply.frame.maxY, reopenedLive.frame.maxY - 140,
                                    "The long turn opens at its end; reply=\(newestLiveReply.frame), viewport=\(reopenedLive.frame).")
        XCTAssertLessThanOrEqual(newestLiveReply.frame.maxY, reopenedLive.frame.maxY + 4,
                                 "The newest reply is fully in view, not cut off below it; reply=\(newestLiveReply.frame), viewport=\(reopenedLive.frame).")
        attachScreenshot(named: "long-history-1-long-turn-opens-at-end")
        // Reopen again and scroll as soon as the tail appears, without waiting for the buffer.
        openTask(named: "Long conversation history")
        XCTAssertTrue(newestLiveReply.waitToExist(timeout: 15))
        reopenedLive.scroll(byDeltaX: 0, deltaY: 300)
        let earlier = transcriptMessage("Live long history reply 93.")
        let following = transcriptMessage("Live long history reply 94.")
        XCTAssertTrue(waitUntil({
            earlier.exists && following.exists && earlier.frame.minY < following.frame.minY
                && (!newestLiveReply.exists || newestLiveReply.frame.maxY > reopenedLive.frame.maxY)
        }, timeout: 10), "Immediate scrolling reveals the replies before the opening six and keeps the reader above the end.")
        reopenedLive.scroll(byDeltaX: 0, deltaY: 1500)
        reopenedLive.scroll(byDeltaX: 0, deltaY: 40_000)
        for _ in 0..<40 {
            guard !element("user-message-\(liveQuestionID)").exists else { break }
            reopenedLive.scroll(byDeltaX: 0, deltaY: 1500)
            _ = waitUntil({ self.element("user-message-\(liveQuestionID)").exists }, timeout: 0.5)
        }
        XCTAssertTrue(element("user-message-\(liveQuestionID)").waitToExist(timeout: 5), "Scrolling up reaches the long turn's question.")
        attachAppWindowScreenshot(named: "long-history-2-long-turn-question-revealed")
        let heldPrompt = "Keep this long turn running."
        let release = URL(fileURLWithPath: fixtureCopy.path + ".resolve-continue")
        element("back-to-board-button").click()
        let heldSend = try startCLIProcess(["conversation", "send", seededTaskID, "--message", heldPrompt])
        defer { try? Data().write(to: release) }
        XCTAssertTrue(waitUntil({
            guard FileManager.default.fileExists(atPath: fixtureCopy.path + ".resolve-ready"),
                  let history = try? self.runCLI(["conversation", "history", seededTaskID, "--limit", "1"])["result"] as? [String: Any],
                  let latest = (history["messages"] as? [[String: Any]])?.last?["text"] as? String else { return false }
            return ["Live long history reply 99.", "Live long history reply 100."].contains(latest)
        }, timeout: 20), "The held turn must store its replies before the later user messages are sent.")
        for text in ["Status check one.", "Status check two."] {
            let result = try runCLI(["conversation", "steer", seededTaskID, "--message", text])["result"] as? [String: Any]
            XCTAssertEqual(result?["accepted"] as? Bool, true)
        }
        openTask(named: "Long conversation history")
        let firstCheck = transcriptMessage("Status check one.")
        let secondCheck = transcriptMessage("Status check two.")
        // Opening scrolls to the newest messages after layout. Before that scroll settles,
        // separate accessibility reads can see frames from two different scroll positions.
        XCTAssertTrue(waitUntil({
            firstCheck.exists && secondCheck.exists && firstCheck.frame.minY < secondCheck.frame.minY
        }, timeout: 10), "Both stored status checks are in order after reopening.")
        XCTAssertFalse(transcriptContains(heldPrompt), "The stored prompt is above the newest page.")
        attachAppWindowScreenshot(named: "long-history-running-latest-messages")
        try Data().write(to: release)
        // Drain the long history response before waiting for the CLI to exit.
        let heldResult = heldSend.stdout.fileHandleForReading.readDataToEndOfFile()
        heldSend.process.waitUntilExit()
        XCTAssertEqual(heldSend.process.terminationStatus, 0, String(decoding: heldResult.suffix(512), as: UTF8.self))
        XCTAssertTrue(waitUntil({ self.noTurnIsRunning() }, timeout: 60))

        // The turn's 100 replies stream into a window that now holds over 200 messages, and every
        // accessibility query walks all of them on the app's main thread: polling for the error
        // while they arrived slowed the window's send several times over. The app records when
        // that send has handled the whole turn, so wait for that record, then look for the error.
        func failedWindowSends() -> Int {
            ((try? diagnosticEvents()) ?? []).filter {
                $0["event"] as? String == "app.command.failed" && $0["command"] as? String == "conversation.send"
            }.count
        }
        let earlierFailedSends = failedWindowSends()
        composer.click()
        composer.typeText("Fail after a long turn.")
        element("send-message-button").click()
        XCTAssertTrue(waitUntil({ failedWindowSends() > earlierFailedSends }, timeout: 60), "The window's send ends with the failed turn.")
        XCTAssertTrue(element("codex-chat-error").waitToExist(timeout: 10))
        XCTAssertEqual(composer.value as? String, "", "The prompt reached the transcript before the failure.")
        XCTAssertTrue(transcriptMessage("Live long history reply 100.").exists)
        attachAppWindowScreenshot(named: "long-history-delivered-before-failure")

        // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
        XCTAssertTrue(terminateAppAndWait(app), "Playhouse must stop before its stored history is seeded.")
        try seedLongHistory(seededTaskID, tallLatestAnswer: true)
        launchAppWithOpen()
        waitForBoardOrAbortSuite()
        openTask(named: "Long conversation history")
        let scrollView = element("conversation-scroll-view")
        XCTAssertTrue(waitUntil({
            (scrollView.value as? String ?? "").hasSuffix(" of 120 messages") && latestQuestion.exists
        }, timeout: 20), "Reopening should load the newest history.")
        XCTAssertTrue(latestQuestion.exists, "The latest user question should be rendered with its answer.")
        XCTAssertTrue(waitUntil({ latestQuestion.isHittable }, timeout: 10),
                      "The latest user question should be visible when the opening layout settles.")
        XCTAssertTrue(latest.exists, "Reopening a populated conversation should immediately present the newest message.")
        // The newest answer is taller than the viewport, so a conversation opened at its end
        // rather than on its question would have carried the question out of view.
        func assertPinnedToLatestQuestion(_ context: String) {
            var topGap: CGFloat = .infinity
            var answerBottomGap: CGFloat = .infinity
            XCTAssertTrue(waitUntil({
                let viewport = scrollView.frame
                guard let question = renderedFrame(latestQuestion), let answer = renderedFrame(latest) else { return false }
                topGap = question.minY - viewport.minY
                answerBottomGap = answer.maxY - viewport.maxY
                return (-30...120).contains(topGap) && viewport.intersects(answer)
                    && answer.minY > question.minY && answerBottomGap > 0
            }, timeout: 5), "\(context): the latest question should be pinned with its answer below it and extending past the viewport. Question gap=\(topGap), answer bottom gap=\(answerBottomGap).")
        }
        assertPinnedToLatestQuestion("Reopening")
        let bufferedReply = element("assistant-message-item_long_history_assistant_59")
        XCTAssertTrue(bufferedReply.waitToExist(timeout: 10), "Older replies should render before the reader scrolls.")
        XCTAssertTrue(waitUntil({
            ((try? diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "conversation.history.prefetch_started"
                    && $0["firstMessageID"] as? String == "item_long_history_user_60"
                    && $0["laidOutMessages"] as? String == "2"
            }
        }, timeout: 5), "The latest turn must lay out alone before the first background batch.")
        XCTAssertFalse(oldest.exists, "The bounded opening buffer should leave the oldest message out of the window.")
        let longTaskID = try taskID(named: "Long conversation history")
        let history = try XCTUnwrap(try runCLI(["conversation", "history", longTaskID])["result"] as? [String: Any])
        let allMessages = try XCTUnwrap(history["messages"] as? [[String: Any]])
        XCTAssertEqual(allMessages.count, 120, "The CLI should retain complete history while the UI renders a recent window.")
        let newestPage = try XCTUnwrap(try runCLI(["conversation", "history", longTaskID, "--limit", "80"])["result"] as? [String: Any])
        let newestMessages = try XCTUnwrap(newestPage["messages"] as? [[String: Any]])
        XCTAssertEqual(newestPage["earlierMessageCount"] as? Int, 40, "A paged read reports the messages left before it.")
        XCTAssertEqual(newestMessages.compactMap { $0["text"] as? String }, allMessages[40...].compactMap { $0["text"] as? String })
        let olderPage = try XCTUnwrap(try runCLI([
            "conversation", "history", longTaskID, "--limit", "80", "--before", try XCTUnwrap(newestMessages.first?["id"] as? String),
        ])["result"] as? [String: Any])
        XCTAssertEqual(olderPage["earlierMessageCount"] as? Int, 0)
        XCTAssertEqual((olderPage["messages"] as? [[String: Any]])?.compactMap { $0["text"] as? String }, allMessages[..<40].compactMap { $0["text"] as? String })

        let intermediate = element("user-message-item_long_history_user_21")
        let firstLoadedUser = element("user-message-item_long_history_user_40")
        // Wheel scrolling keeps the gesture deterministic: a swipe carries
        // momentum past the newly revealed messages.
        func renderedCount() -> Int {
            (scrollView.value as? String ?? "").split(separator: " ").compactMap { Int($0) }.first ?? 0
        }
        // A lazy row that leaves the hierarchy simply reads as not visible.
        func isVisible(_ candidate: XCUIElement) -> Bool {
            renderedFrame(candidate).map { scrollView.frame.intersects($0) } ?? false
        }
        func scrollTranscript(by delta: CGFloat, until condition: () -> Bool, limit: Int = 40, settle: TimeInterval = 0) {
            for _ in 0..<limit {
                guard !condition() else { break }
                scrollView.scroll(byDeltaX: 0, deltaY: delta)
                // Revealing messages and restoring their anchor is asynchronous;
                // scrolling again before it lands would move past the anchor.
                if settle > 0 { _ = waitUntil(condition, timeout: settle) }
            }
        }
        var bufferedCount = 0
        var bufferStableSince = Date()
        XCTAssertTrue(waitUntil({
            let count = renderedCount()
            if count != bufferedCount {
                bufferedCount = count
                bufferStableSince = Date()
            }
            guard Date().timeIntervalSince(bufferStableSince) >= 0.75, (6..<80).contains(count) else { return false }
            let viewport = scrollView.frame
            return allMessages.suffix(count).prefix(4).contains { message in
                guard let row = try? transcriptRow(for: message), let frame = renderedFrame(row) else { return false }
                return (9.5...11.0).contains((viewport.minY - frame.minY) / viewport.height)
            }
        }, timeout: 10), "The opening buffer should extend about ten viewport heights above the latest question.")
        XCTAssertTrue(waitUntil({
            guard let frame = renderedFrame(bufferedReply) else { return false }
            return frame.maxY <= scrollView.frame.minY + 20
        }, timeout: 5), "The buffered reply should be above the pinned question once its frame settles.")
        assertPinnedToLatestQuestion("After buffering")
        XCTAssertFalse(intermediate.exists, "The first message in the excluded prior page should not be rendered before scrolling.")
        attachScreenshot(named: "Reopened on the latest question")
        scrollView.scroll(byDeltaX: 0, deltaY: 200)
        XCTAssertTrue(waitUntil({ isVisible(bufferedReply) }, timeout: 5),
                      "A short upward scroll should enter the buffered history.")
        XCTAssertTrue(waitUntil({ isVisible(latestQuestion) }, timeout: 5), "Revealing older messages should keep the message the reader was on in view instead of jumping.")
        // Older messages are revealed a few at a time and only while the reader is near the
        // oldest rendered one, so a short scroll reveals a short stretch of them. The question
        // moves down by no more than the scroll itself.
        XCTAssertLessThanOrEqual(abs(latestQuestion.frame.minY - scrollView.frame.minY), 350, "The message that was at the top should stay where the scroll left it when older messages are inserted above it.")
        XCTAssertFalse(waitUntil({ renderedCount() != bufferedCount }, timeout: 0.75),
                       "A short scroll should use the established buffer; rendered=\(renderedCount()).")
        XCTAssertFalse(isVisible(oldest), "The first older messages should not yet reach the oldest message.")
        attachScreenshot(named: "Older messages revealed above the latest question")

        scrollTranscript(by: 400, until: { isVisible(firstLoadedUser) }, limit: 80, settle: 0.3)
        XCTAssertTrue(waitUntil({ isVisible(firstLoadedUser) }, timeout: 5), "Scrolling toward the top should keep revealing older messages to scroll into.")
        // Messages keep being revealed above the reader while one they can see stays where it
        // is. Had the viewport not held its place, each insertion would have carried the reader
        // into older messages, revealing more, until the whole history had rendered.
        XCTAssertTrue(waitUntil({ renderedCount() > bufferedCount }, timeout: 5), "The messages above the one the reader reached should be rendered ahead of them; rendered=\(renderedCount()).")
        XCTAssertTrue(waitForStableFrame(firstLoadedUser), "The last wheel step should finish before measuring the reading position.")
        XCTAssertTrue(isVisible(firstLoadedUser), "The reader's question stays in view as the buffer grows.")
        let restingTop = firstLoadedUser.frame.minY - scrollView.frame.minY
        let restingCount = renderedCount()
        // During a layout pass an AX snapshot can briefly report the old scroll offset.
        // Consecutive displaced samples establish that the reading position really moved.
        var displacedSamples = 0
        XCTAssertFalse(waitUntil({
            let top = renderedFrame(firstLoadedUser).map { $0.minY - scrollView.frame.minY } ?? .infinity
            displacedSamples = abs(top - restingTop) > 20 ? displacedSamples + 1 : 0
            return displacedSamples >= 2
        }, timeout: 2), "Revealing older messages should not move the reader's question from \(restingTop) points below the viewport top.")
        XCTAssertGreaterThanOrEqual(renderedCount(), restingCount, "Revealed messages stay rendered.")
        XCTAssertLessThan(renderedCount(), 120, "Automatic pagination should stop while the reader rests away from the top; rendered=\(renderedCount()).")
        XCTAssertFalse(isVisible(oldest), "The oldest page should still be out of view.")
        attachScreenshot(named: "Older messages keep revealing above the reader")
        scrollTranscript(by: 1500, until: { scrollView.value as? String == "Showing latest 120 of 120 messages" }, limit: 80, settle: 0.5)
        XCTAssertEqual(scrollView.value as? String, "Showing latest 120 of 120 messages")
        scrollTranscript(by: 1500, until: { isVisible(oldest) }, limit: 40)
        XCTAssertTrue(waitUntil({ isVisible(oldest) }, timeout: 5), "Scrolling to the top should bring the oldest message into view.")
        let firstAssistant = element("assistant-message-item_long_history_assistant_1")
        XCTAssertTrue(waitUntil({ isVisible(firstAssistant) }, timeout: 5))
        XCTAssertLessThan(oldest.frame.minY, firstAssistant.frame.minY, "Older messages should retain chronological order after they are inserted.")
        let lastOlderAssistant = element("assistant-message-item_long_history_assistant_59")
        // Every page is loaded, so cross the older history in steps shorter than the viewport:
        // the last older answer, which comes before the latest question, cannot pass by unseen.
        // Then step by less than the overlap between adjacent rows so a large scroll cannot
        // jump past the position where the last older answer and latest turn are both visible.
        scrollTranscript(by: -max(200, scrollView.frame.height * 0.9), until: { isVisible(lastOlderAssistant) }, limit: 60)
        scrollTranscript(by: -200, until: { isVisible(lastOlderAssistant) && isVisible(latestQuestion) }, limit: 60, settle: 0.2)
        XCTAssertTrue(waitUntil({ isVisible(lastOlderAssistant) }, timeout: 5), "The last earlier answer should remain reachable after all pages load.")
        XCTAssertTrue(waitUntil({ isVisible(latestQuestion) }, timeout: 5), "The start of the initially rendered latest turn should be reachable.")
        XCTAssertLessThan(lastOlderAssistant.frame.minY, latestQuestion.frame.minY, "Earlier history should remain in chronological order across the boundary into the latest turn.")
        attachScreenshot(named: "Older answer remains ordered above the latest question")
        scrollTranscript(by: -1500, until: { isVisible(latest) }, limit: 40)
        XCTAssertTrue(waitUntil({ isVisible(latest) }, timeout: 5), "Loading earlier messages should preserve and return to the newest content.")
        // The newest message can show while the view is still short of the end; the switch
        // below is checked with the reader at the end, so scroll the rest of the way there.
        scrollView.scroll(byDeltaX: 0, deltaY: -40000)
        XCTAssertTrue(waitUntil({ isVisible(latest) }, timeout: 5), "The end of the transcript shows the newest message.")

        // A provider switch only decides who runs the next turn, so the transcript stays as the
        // reader left it: every revealed message, with the reader still at the newest one. The
        // switch's divider goes below it, and the view stays at the end to show the divider.
        let providerMenu = element("conversation-provider-menu")
        XCTAssertTrue(waitUntil({ providerMenu.isEnabled }, timeout: 10), "The provider menu should be available once the long history settles.")
        providerMenu.click()
        let claudeChoice = app.menuItems["conversation-provider-claude"]
        XCTAssertTrue(claudeChoice.waitToExist(timeout: 5))
        claudeChoice.click()
        XCTAssertTrue(waitUntil({ providerMenu.value as? String == "claude" }, timeout: 10), "The conversation switches to Claude in place.")
        XCTAssertFalse(waitUntil({ scrollView.value as? String != "Showing latest 120 of 120 messages" }, timeout: 3),
                       "Switching providers keeps the revealed history; value=\(scrollView.value as? String ?? "nil").")
        let divider = element("provider-boundary-claude")
        XCTAssertTrue(waitUntil({ isVisible(divider) }, timeout: 5), "The switch's divider shows at the end of the transcript.")
        XCTAssertTrue(isVisible(latest), "Switching providers keeps the reader on the newest message.")
        XCTAssertGreaterThan(divider.frame.minY, latest.frame.maxY - 1, "The divider sits below the newest message.")
        XCTAssertLessThanOrEqual(divider.frame.maxY, scrollView.frame.maxY + 1, "The view stays at the end, with the divider fully in view; divider=\(divider.frame), viewport=\(scrollView.frame).")
        // The menu shows a switch before it is saved and returns to Codex if saving fails, so
        // the switch counts only once the task records it and the menu still reads Claude.
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: longTaskID))?["conversationProvider"] as? String == "claude" }, timeout: 10),
                      "The task records the switch to Claude.")
        XCTAssertEqual(providerMenu.value as? String, "claude", "The switch holds once saved.")
        XCTAssertFalse(element("codex-chat-error").exists, "The switch saves without an error.")
        XCTAssertEqual(scrollView.value as? String, "Showing latest 120 of 120 messages", "Saving the switch keeps the revealed history too.")
        attachScreenshot(named: "A provider switch keeps the revealed history")

        // Reopened, the conversation opens on the latest turn again and upward paging works
        // from that fresh window.
        element("back-to-board-button").click()
        openTask(named: "Long conversation history")
        XCTAssertTrue(waitUntil({
            (scrollView.value as? String ?? "").hasSuffix(" of 120 messages") && latestQuestion.exists
        }, timeout: 20), "Reopening after the switch should load the newest history.")
        XCTAssertEqual(element("conversation-provider-menu").value as? String, "claude", "The reopened conversation keeps the saved switch.")
        XCTAssertTrue(waitUntil({ isVisible(latestQuestion) }, timeout: 5), "The latest question should be visible again after reopening.")
        assertPinnedToLatestQuestion("Reopening after the switch")
        attachScreenshot(named: "Reopening after the switch opens on the latest question")
        XCTAssertFalse(oldest.exists, "Reopening should not keep older messages rendered.")
        XCTAssertTrue(bufferedReply.waitToExist(timeout: 10), "Reopening after the switch should buffer older replies again.")
        // Long upward scrolls, as dragging the scroller's knob to the top does, each land on the
        // oldest rendered message and reveal the messages above it, including the page still in
        // the store, until the first messages are reached.
        XCTAssertTrue(revealWholeTranscript(step: 40_000, timeout: 90), "Scrolling on to the top of the history should reveal every message above the window.")
        XCTAssertEqual(scrollView.value as? String, "Showing latest 120 of 120 messages")
        scrollTranscript(by: 40_000, until: { isVisible(oldest) }, limit: 5, settle: 1)
        XCTAssertTrue(waitUntil({ isVisible(oldest) }, timeout: 5), "Scrolling on to the top of the history should land on its first messages.")
        attachScreenshot(named: "Scrolling to the top of the history lands on the first messages")
    }
}
