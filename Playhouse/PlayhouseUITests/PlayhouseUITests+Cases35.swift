import AppKit
import Foundation
import XCTest

extension PlayhouseUITests {
    private static let parallelSaladPrompt = "Suggest a quick salad lunch."
    private static let parallelSaladAnswer = "A Greek salad takes ten minutes."
    private static let parallelSoupPrompt = "Suggest a quick soup supper."
    private static let parallelSoupAnswer = "Tomato soup takes twenty minutes."
    private static let parallelDressingPrompt = "Add a dressing."
    private static let parallelDressingAnswer = "Lemon and olive oil."
    private static let parallelJupiterPrompt = "Name the largest moon of Jupiter."
    private static let parallelJupiterAnswer = "Ganymede is the largest moon of Jupiter."
    private static let parallelPastaPrompt = "Suggest a quick pasta dinner."
    private static let parallelPastaAnswer = "Cacio e pepe takes fifteen minutes."
    private static let parallelTacoPrompt = "Suggest a quick taco breakfast."
    private static let parallelTacoAnswer = "Egg tacos take five minutes."

    /// The chat sidebar's own controls, apart from those of an opened bubble's conversation.
    private func chatSidebarElement(_ identifier: String) -> XCUIElement {
        element("chat-sidebar").descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func parallelPanelElement(_ identifier: String) -> XCUIElement {
        element("parallel-chat-panel").descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func parallelBubbles(environment: [String: String] = [:]) -> [[String: Any]] {
        ((try? runCLI(["chat", "bubble", "list"], extraEnvironment: environment))?["result"] as? [String: Any])?["bubbles"] as? [[String: Any]] ?? []
    }

    private func parallelHistoryTexts(_ taskID: String, environment: [String: String] = [:]) -> [String] {
        let history = (try? runCLI(["conversation", "history", taskID], extraEnvironment: environment))?["result"] as? [String: Any]
        return (history?["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    private func parallelChatPages(environment: [String: String] = [:]) -> [[String: Any]] {
        ((try? runCLI(["chat", "page", "list"], extraEnvironment: environment))?["result"] as? [String: Any])?["pages"] as? [[String: Any]] ?? []
    }

    /// Types `prompt` into the chat's composer and presses Send in parallel.
    private func sendInParallelFromChat(_ prompt: String, captureComposer: Bool = false) {
        let composer = chatSidebarElement("message-composer")
        XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 15))
        composer.click()
        composer.typeText(prompt)
        let button = chatSidebarElement("composer-send-in-parallel-button")
        XCTAssertTrue(button.waitToExist(timeout: 5), "The chat offers Send in parallel beside Send.")
        XCTAssertTrue(waitUntil({ button.isEnabled }, timeout: 5))
        let send = chatSidebarElement("send-message-button")
        XCTAssertTrue(send.exists)
        XCTAssertEqual(button.frame.midY, send.frame.midY, accuracy: 2)
        let gap = button.frame.minX - send.frame.maxX
        XCTAssertGreaterThanOrEqual(gap, 0)
        XCTAssertLessThanOrEqual(gap, 8)
        XCTAssertLessThan(button.frame.width, send.frame.width)
        if captureComposer {
            attachAppWindowScreenshot(named: "parallel-send-beside-send")
            let icon = XCTAttachment(screenshot: button.screenshot())
            icon.name = "parallel-send-icon"
            icon.lifetime = .keepAlways
            add(icon)
        }
        button.click()
    }

    /// The bubble showing `prompt`, found by its open button's label.
    private func parallelBubbleButton(_ prompt: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label == %@", "parallel-chat-bubble-open", prompt)).firstMatch
    }

    private func parallelBubbleClose(_ prompt: String) -> XCUIElement {
        let bubble = parallelBubbleButton(prompt)
        // The close button sits in the same bubble, level with its open button; the bubble shown
        // while a send starts has none, so it finds no close.
        guard bubble.exists else { return element("parallel-chat-bubble-close-of-missing-bubble") }
        let closes = app.descendants(matching: .any).matching(identifier: "parallel-chat-bubble-close").allElementsBoundByIndex
        return closes.first { abs($0.frame.midY - bubble.frame.midY) < 12 } ?? element("parallel-chat-bubble-close-of-missing-bubble")
    }

    private func parallelPlaceholder(_ prompt: String) -> XCUIElement {
        element("chat-sidebar").descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND (label == %@ OR value == %@)", "parallel-chat-placeholder-prompt", prompt, prompt)).firstMatch
    }

    private func openReturnedParallelPage(_ id: String, title: String) {
        let handle = element("chat-page-anchors-handle")
        XCTAssertTrue(handle.waitToExist(timeout: 10))
        handle.hover()
        let label = element("chat-page-anchor-\(id)")
        guard label.waitToExist(timeout: 10) else {
            XCTFail("The returned page \(title) has a label.")
            return
        }
        label.click()
        XCTAssertTrue(waitUntil({ self.chatPageSeparatorIsVisible(title) }, timeout: 15),
                      "Selecting the returned page shows its transcript separator.")
    }

    // case-contract: test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder | The standalone chat can ask a question in parallel: the CLI's chat bubble send, and in the chat the Send in parallel button beside Send, put the message on a new page of its own that runs in a parallel bubble, its own conversation with a fresh provider session that opens like a New page turn, while the chat itself stays free: a message sent in the chat while the bubble answers runs and finishes there at once. chat bubble list reports the bubble with its question, whether it is still answering, and the chat's turn that was last when it was sent; in the app the bubble floats out of the chat sidebar's right edge, below the board header, showing its question and a spinner, and the chat shows a small placeholder with the question where the bubble's page will return. Once answered, the bubble shows it is done and opens into a larger view of its own conversation, where a follow-up continues the bubble's page in the same provider session. Closing it removes the bubble and its placeholder and inserts the bubble's page, all its turns together, into the chat at that spot, keeping the chat's order by time without splitting a page: right after the turn that was last when it was sent, unless the chat went on with that turn's page, in which case it returns above that page, and never at or after the chat's current page. So a bubble sent on the current page returns above it, a bubble whose page the chat went on with and then left for a new page returns above that earlier page, and a bubble sent at the end of a page the chat then left returns between the two. The returned page belongs to the chat, is listed among the chat's pages in that place, its messages are filed on it, the page labels show it there and jumping to its label shows its window. Bubbles, placement and the merge are Playhouse-owned, and the bubble's turns run through the standalone chat's provider-neutral New page path, so one representative provider (Claude) covers the case. The standalone chat shows a native Claude suggestion. Its parallel bubble omits --prompt-suggestions.
    func test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-parallel-bubbles")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        launchApp(defaultParent: nil)
        element("chat-sidebar-button").click()
        XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
        let chatID = try XCTUnwrap((try runCLI(["chat", "open"])["result"] as? [String: Any])?["id"] as? String)
        XCTAssertTrue(modelPrompt().waitToExist(timeout: 15), "The empty main chat should finish loading before typing.")
        let composer = element("chat-sidebar").textViews.matching(identifier: "message-composer").firstMatch
        let scrollView = element("chat-sidebar").descendants(matching: .scrollView).matching(identifier: "conversation-scroll-view").firstMatch

        func fixtureTurns(endingWith prompt: String) -> [[String: Any]] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: executable + ".history")),
                  let history = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return (history["turns"] as? [[String: Any]] ?? []).filter {
                let text = ($0["userText"] as? String) ?? ""
                return text.hasSuffix(prompt) && !text.hasPrefix("Classify the latest user message")
            }
        }
        /// Sends from the chat and waits for the chat itself to finish, whatever bubbles still run.
        func sendInChat(_ prompt: String, expecting texts: [String]) {
            XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 15), "The main chat composer should be hittable.")
            typeIntoField(composer, text: prompt)
            chatSidebarElement("send-message-button").click()
            XCTAssertTrue(waitUntil({
                self.parallelHistoryTexts(chatID) == texts && !self.chatSidebarElement("pause-response-button").exists
            }, timeout: 30), "The chat turn \(prompt) should finish: \(parallelHistoryTexts(chatID))")
        }
        func historyMessages() -> [[String: Any]] {
            ((try? runCLI(["conversation", "history", chatID]))?["result"] as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        }
        /// The chat's messages with this text, top to bottom.
        func chatMessages(_ text: String) -> [XCUIElement] {
            scrollView.descendants(matching: .group).matching(NSPredicate(format: "label == %@ AND (identifier BEGINSWITH %@ OR identifier BEGINSWITH %@)", text, "user-message-", "assistant-message-"))
                .allElementsBoundByIndex.filter(\.exists).sorted { $0.frame.minY < $1.frame.minY }
        }
        func closeOf(_ prompt: String) -> XCUIElement {
            XCTAssertTrue(waitUntil({ self.parallelBubbleClose(prompt).exists }, timeout: 15), "The bubble \(prompt) has its close button.")
            return parallelBubbleClose(prompt)
        }

        sendInChat(Self.parallelJupiterPrompt, expecting: [Self.parallelJupiterPrompt, Self.parallelJupiterAnswer])
        let suggestionChip = waitForPromptSuggestionChip(Self.nativePromptSuggestion)
        XCTAssertEqual(storedPromptSuggestion(chatID)?["source"] as? String, "native")
        attachAppWindowScreenshot(named: "Standalone Claude suggestion")
        attachElementScreenshot(suggestionChip, named: "Standalone suggestion chip")
        let jupiterPageID = try XCTUnwrap(((try runCLI(["chat", "status"])["result"] as? [String: Any])?["activePage"] as? [String: Any])?["id"] as? String)
        let firstJupiterTurn = try XCTUnwrap(historyMessages().last?["turnID"] as? String)

        // Send in parallel: the bubble floats right of the chat with a spinner, and the chat keeps
        // a placeholder where its page will return: above the current page.
        try Data("Hold the salad bubble.\n".utf8).write(to: URL(fileURLWithPath: executable + ".hold-parallel-salad-lunch"))
        sendInParallelFromChat(Self.parallelSaladPrompt, captureComposer: true)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".parallel-salad-lunch-active") }, timeout: 30),
                      "The parallel turn is held.")
        let salad = parallelBubbleButton(Self.parallelSaladPrompt)
        XCTAssertTrue(salad.waitToExist(timeout: 10), "The bubble shows its question.")
        let saladClose = closeOf(Self.parallelSaladPrompt)
        XCTAssertGreaterThanOrEqual(salad.frame.minX, element("chat-sidebar").frame.maxX, "The bubble floats out of the chat's right edge.")
        XCTAssertGreaterThanOrEqual(salad.frame.minY, element(withAccessibilityLabel: "Kanban header").frame.maxY, "The bubble floats below the board header: bubble=\(salad.frame)")
        XCTAssertTrue(element("parallel-chat-bubble-progress").waitToExist(timeout: 5), "The bubble shows a spinner while it answers.")
        XCTAssertEqual(salad.value as? String, "Answering")
        XCTAssertFalse(saladClose.isEnabled, "A bubble that is still answering can't close.")
        XCTAssertEqual(composer.value as? String ?? "", "", "The question leaves the composer.")
        let listed = try XCTUnwrap(parallelBubbles().first)
        XCTAssertEqual(listed["prompt"] as? String, Self.parallelSaladPrompt)
        XCTAssertEqual(listed["isRunning"] as? Bool, true)
        XCTAssertEqual(listed["anchorTurnID"] as? String, firstJupiterTurn, "The bubble returns relative to the chat's last turn when it was sent.")
        let saladID = try XCTUnwrap(listed["id"] as? String)
        let placeholder = parallelPlaceholder(Self.parallelSaladPrompt)
        XCTAssertTrue(placeholder.waitToExist(timeout: 10), "The chat shows the bubble's placeholder.")
        XCTAssertLessThan(placeholder.frame.maxY, try XCTUnwrap(chatMessages(Self.parallelJupiterPrompt).first).frame.minY,
                          "The placeholder sits above the chat's current page, where the bubble's page will return.")
        bringIntoTranscriptViewport(placeholder, scrollView: scrollView)
        XCTAssertTrue(scrollView.frame.contains(placeholder.frame), "The placeholder is visible after scrolling to it.")
        attachScreenshot(named: "parallel-bubble-1-running-with-placeholder")
        attachRegionScreenshot([salad, element("parallel-chat-bubble-progress")], named: "parallel-bubble-1-running-close-up")
        attachElementScreenshot(placeholder, named: "parallel-bubble-1-placeholder-element")
        attachRegionScreenshot([placeholder, try XCTUnwrap(chatMessages(Self.parallelJupiterPrompt).first)], named: "parallel-bubble-1-placeholder-close-up")

        // The chat answers at once while the bubble is still running, and the placeholder stays
        // above the page the chat goes on with.
        sendInChat(Self.parallelJupiterPrompt, expecting: [
            Self.parallelJupiterPrompt, Self.parallelJupiterAnswer, Self.parallelJupiterPrompt, Self.parallelJupiterAnswer,
        ])
        XCTAssertTrue(element("parallel-chat-bubble-progress").exists, "The bubble still answers.")
        XCTAssertTrue(waitUntil({ chatMessages(Self.parallelJupiterAnswer).count == 2 }, timeout: 10))
        XCTAssertTrue(scrollTranscriptUntilExists(placeholder))
        XCTAssertLessThan(placeholder.frame.maxY, try XCTUnwrap(chatMessages(Self.parallelJupiterPrompt).first).frame.minY,
                          "The placeholder stays above the page's first turn.")

        touch(executable + ".parallel-salad-lunch-release")
        XCTAssertTrue(element("parallel-chat-bubble-done").waitToExist(timeout: 30), "The answered bubble shows it is done.")
        XCTAssertTrue(waitUntil({ saladClose.isEnabled && salad.value as? String == "Answered" }, timeout: 10))
        let fresh = try XCTUnwrap(fixtureTurns(endingWith: Self.parallelSaladPrompt).last)
        XCTAssertFalse(try XCTUnwrap(fresh["arguments"] as? [String]).contains("--prompt-suggestions"))
        let jupiterSession = try XCTUnwrap(fixtureTurns(endingWith: Self.parallelJupiterPrompt).last?["sessionID"] as? String)
        XCTAssertEqual(fresh["resumed"] as? Bool, false, "The bubble starts a provider session of its own.")
        XCTAssertNotEqual(fresh["sessionID"] as? String, jupiterSession)

        // The answered bubble opens into its own conversation; a follow-up stays on its page.
        salad.click()
        let panel = element("parallel-chat-panel")
        XCTAssertTrue(panel.waitToExist(timeout: 10), "The bubble opens into a larger view.")
        func panelShows(_ text: String) -> Bool {
            panel.descendants(matching: .group).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
        }
        XCTAssertTrue(waitUntil({ panelShows(Self.parallelSaladAnswer) }, timeout: 15), "The larger view shows the bubble's answer.")
        let panelComposer = parallelPanelElement("message-composer")
        XCTAssertTrue(panelComposer.waitToExist(timeout: 10))
        XCTAssertFalse(parallelPanelElement("composer-send-in-parallel-button").exists, "A bubble doesn't open bubbles of its own.")
        let back = parallelPanelElement("back-to-board-button")
        XCTAssertTrue(waitUntil({ back.isHittable && self.parallelPanelElement("task-view-title").exists }, timeout: 10))
        XCTAssertEqual(back.label, "Back to the bubble")
        for identifier in ["parallel-chat-panel-title", "parallel-chat-panel-collapse", "parallel-chat-panel-close"] {
            XCTAssertFalse(parallelPanelElement(identifier).exists, "The expanded page uses only its page header.")
        }
        attachAppWindowScreenshot(named: "parallel-bubble-page-navigation")
        attachElementScreenshot(panel, named: "parallel-bubble-page-navigation-detail")
        back.click()
        XCTAssertTrue(waitUntil({ !panel.exists && salad.isHittable && placeholder.exists }, timeout: 10),
                      "Back returns to the bubble and keeps its placeholder.")
        salad.click()
        XCTAssertTrue(waitUntil({ panelComposer.isHittable }, timeout: 10))
        panelComposer.click()
        panelComposer.typeText(Self.parallelDressingPrompt)
        let panelSend = parallelPanelElement("send-message-button")
        XCTAssertTrue(waitUntil({ panelSend.isHittable }, timeout: 10), "The expanded page's Send button fits on the display.")
        panelSend.click()
        XCTAssertTrue(waitUntil({
            self.parallelHistoryTexts(saladID) == [Self.parallelSaladPrompt, Self.parallelSaladAnswer, Self.parallelDressingPrompt, Self.parallelDressingAnswer]
        }, timeout: 30), "The follow-up continues the bubble's conversation.")
        XCTAssertTrue(waitUntil({ panelShows(Self.parallelDressingAnswer) }, timeout: 15), "The larger view shows the follow-up's answer.")
        let followUp = try XCTUnwrap(fixtureTurns(endingWith: Self.parallelDressingPrompt).last)
        XCTAssertEqual(followUp["resumed"] as? Bool, true)
        XCTAssertEqual(followUp["sessionID"] as? String, fresh["sessionID"] as? String)
        attachScreenshot(named: "parallel-bubble-3-follow-up")
        XCTAssertTrue(waitUntil({ back.isHittable }, timeout: 10))
        back.click()
        XCTAssertTrue(waitUntil({
            !panel.exists && saladClose.isHittable && saladClose.isEnabled
        }, timeout: 15), "The answered page returns to a bubble with an available close action.")
        XCTAssertTrue(waitForStableFrame(saladClose))

        // Closing the bubble returns the page above the page the chat kept adding to.
        saladClose.click()
        XCTAssertTrue(waitUntil({ !salad.exists && !placeholder.exists && !panel.exists }, timeout: 20),
                      "The bubble, its larger view and its placeholder go away.")
        let saladTexts = [Self.parallelSaladPrompt, Self.parallelSaladAnswer, Self.parallelDressingPrompt, Self.parallelDressingAnswer]
        XCTAssertTrue(waitUntil({
            self.parallelHistoryTexts(chatID) == saladTexts + [Self.parallelJupiterPrompt, Self.parallelJupiterAnswer, Self.parallelJupiterPrompt, Self.parallelJupiterAnswer]
        }, timeout: 20), "The bubble's page returns above the chat's page: \(parallelHistoryTexts(chatID))")
        XCTAssertTrue(parallelBubbles().isEmpty)
        let pages = parallelChatPages()
        let saladPage = try XCTUnwrap(pages.first { $0["title"] as? String == "Salad lunch" })
        let saladPageID = try XCTUnwrap(saladPage["id"] as? String)
        XCTAssertEqual(saladPage["chatID"] as? String, "default")
        XCTAssertEqual(pages.compactMap { $0["id"] as? String }, [jupiterPageID, saladPageID])

        // The page labels list it above the chat's page, and jumping to it shows its window.
        let handle = element("chat-page-anchors-handle")
        XCTAssertTrue(handle.waitToExist(timeout: 5))
        handle.hover()
        XCTAssertTrue(waitUntil({ handle.value as? String == "open" }, timeout: 5))
        // Keep the labels open while clicking the bubble stack. Hover-only labels change the
        // sidebar width as the pointer leaves them, moving the stack during a synthesized click.
        handle.click()
        XCTAssertTrue(waitUntil({ handle.value as? String == "locked" }, timeout: 5))
        let saladLabel = element("chat-page-anchor-\(saladPageID)")
        let jupiterLabel = element("chat-page-anchor-\(jupiterPageID)")
        XCTAssertTrue(saladLabel.waitToExist(timeout: 10), "The page labels show the returned page.")
        XCTAssertTrue(jupiterLabel.waitToExist(timeout: 5))
        XCTAssertLessThan(saladLabel.frame.midY, jupiterLabel.frame.midY, "The returned page's label sits above the chat's page.")
        XCTAssertNotEqual(saladLabel.value as? String, "current", "The chat opens on its newest page.")
        attachScreenshot(named: "parallel-bubble-4-returned-with-labels")
        attachRegionScreenshot([saladLabel, jupiterLabel], named: "parallel-bubble-4-labels-close-up")
        attachElementScreenshot(saladLabel, named: "parallel-bubble-4-returned-label-element")
        saladLabel.click()
        XCTAssertTrue(waitUntil({
            guard let saladPrompt = chatMessages(Self.parallelSaladPrompt).first else { return false }
            return saladLabel.value as? String == "current" && self.chatPageSeparatorIsVisible("Salad lunch")
                && scrollView.frame.intersects(saladPrompt.frame)
        }, timeout: 15), "Jumping to the returned page shows it from its first message.")
        XCTAssertTrue(waitUntil({
            guard let prompt = chatMessages(Self.parallelSaladPrompt).first,
                  let reply = chatMessages(Self.parallelSaladAnswer).first else { return false }
            return prompt.frame.maxY < reply.frame.minY && scrollView.frame.intersects(reply.frame)
        }, timeout: 10), "The returned page displays its question and answer in order.")
        attachScreenshot(named: "parallel-bubble-4-jumped-to-returned-page")

        // A bubble whose page the chat goes on with and then leaves returns above that page; a
        // bubble sent at the end of a page the chat then leaves returns between the two pages.
        if !jupiterLabel.isHittable { handle.hover() }
        XCTAssertTrue(waitUntil({ jupiterLabel.isHittable }, timeout: 5))
        jupiterLabel.click()
        XCTAssertTrue(waitUntil({ jupiterLabel.value as? String == "current" }, timeout: 10))
        sendInParallelFromChat(Self.parallelSoupPrompt)
        let soup = parallelBubbleButton(Self.parallelSoupPrompt)
        XCTAssertTrue(soup.waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ self.parallelBubbles().first?["isRunning"] as? Bool == false }, timeout: 30), "The soup bubble answers.")
        let jupiterTexts = Array(repeating: [Self.parallelJupiterPrompt, Self.parallelJupiterAnswer], count: 3).flatMap { $0 }
        sendInChat(Self.parallelJupiterPrompt, expecting: saladTexts + jupiterTexts)
        sendInParallelFromChat(Self.parallelTacoPrompt)
        let taco = parallelBubbleButton(Self.parallelTacoPrompt)
        XCTAssertTrue(taco.waitToExist(timeout: 10))
        XCTAssertTrue(waitUntil({ self.parallelBubbles().count == 2 && self.parallelBubbles().allSatisfy { $0["isRunning"] as? Bool == false } }, timeout: 30),
                      "The taco bubble answers.")
        let newPage = chatSidebarElement("new-chat-page-button")
        XCTAssertTrue(newPage.waitToExist(timeout: 10))
        newPage.click()
        sendInChat(Self.parallelPastaPrompt, expecting: saladTexts + jupiterTexts + [Self.parallelPastaPrompt, Self.parallelPastaAnswer])
        let soupPlaceholder = parallelPlaceholder(Self.parallelSoupPrompt)
        let tacoPlaceholder = parallelPlaceholder(Self.parallelTacoPrompt)
        // At the bottom, the taco placeholder sits between the page it was sent at the end of
        // and the new page.
        XCTAssertTrue(scrollTranscriptUntilExists(tacoPlaceholder))
        XCTAssertTrue(waitUntil({
            guard tacoPlaceholder.exists, let lastJupiterAnswer = chatMessages(Self.parallelJupiterAnswer).last,
                  let pasta = chatMessages(Self.parallelPastaPrompt).first else { return false }
            return tacoPlaceholder.frame.minY > lastJupiterAnswer.frame.maxY && tacoPlaceholder.frame.maxY < pasta.frame.minY
        }, timeout: 15), "The taco placeholder sits between the two pages.")
        attachRegionScreenshot([tacoPlaceholder, try XCTUnwrap(chatMessages(Self.parallelPastaPrompt).first)], named: "parallel-bubble-5-taco-placeholder-close-up")
        // Jumping to the page the chat went on with shows the soup placeholder above it.
        if handle.waitToExist(timeout: 5) { handle.hover() }
        XCTAssertTrue(jupiterLabel.waitToExist(timeout: 10))
        jupiterLabel.click()
        XCTAssertTrue(waitUntil({
            guard soupPlaceholder.exists, let firstJupiter = chatMessages(Self.parallelJupiterPrompt).first else { return false }
            return jupiterLabel.value as? String == "current" && soupPlaceholder.frame.maxY < firstJupiter.frame.minY
        }, timeout: 15), "The soup placeholder sits above the page the chat went on with.")
        attachScreenshot(named: "parallel-bubble-5-soup-placeholder-above-page")
        // The chat opens beside the 217-point main sidebar, so on the VM's 1024-point screen the locked
        // labels' extra width would push the bubbles' close buttons off screen: unlock and fold them first.
        XCTAssertEqual(handle.value as? String, "locked", "The labels are still locked open from the jump above.")
        handle.click()
        XCTAssertTrue(waitUntil({ handle.value as? String != "locked" }, timeout: 5), "Clicking the locked handle unlocks the labels.")
        composer.hover()
        XCTAssertTrue(waitUntil({ handle.value as? String == "folded" }, timeout: 5), "Moving off the unlocked labels folds them.")
        for prompt in [Self.parallelSoupPrompt, Self.parallelTacoPrompt] {
            let close = closeOf(prompt)
            XCTAssertTrue(waitUntil({ close.isEnabled && close.isHittable }, timeout: 10))
            XCTAssertTrue(waitForStableFrame(close))
            close.click()
            XCTAssertTrue(waitUntil({ !self.parallelBubbleButton(prompt).exists }, timeout: 20), "Closing \(prompt) returns its page.")
        }
        XCTAssertTrue(waitUntil({ self.parallelBubbles().isEmpty && !soupPlaceholder.exists && !tacoPlaceholder.exists }, timeout: 20))
        XCTAssertTrue(waitUntil({
            self.parallelHistoryTexts(chatID) == saladTexts + [Self.parallelSoupPrompt, Self.parallelSoupAnswer] + jupiterTexts
                + [Self.parallelTacoPrompt, Self.parallelTacoAnswer, Self.parallelPastaPrompt, Self.parallelPastaAnswer]
        }, timeout: 20), "Both pages return to their spots: \(parallelHistoryTexts(chatID))")
        let finalPages = parallelChatPages()
        let titles = finalPages.compactMap { $0["title"] as? String }
        XCTAssertEqual(titles.count, 5)
        XCTAssertEqual(titles[0], "Pasta dinner")
        XCTAssertEqual(titles[1], "Taco breakfast")
        XCTAssertEqual(finalPages[2]["id"] as? String, jupiterPageID)
        XCTAssertEqual(Array(titles[3...]), ["Soup supper", "Salad lunch"])
        let tacoPageID = try XCTUnwrap(finalPages[1]["id"] as? String)
        openReturnedParallelPage(tacoPageID, title: "Taco breakfast")
        attachScreenshot(named: "parallel-bubble-6-returned-in-order")
    }

    // case-contract: test_parallel_chat_bubble_close_refused_while_generating | A parallel bubble cannot close while it is still answering: chat bubble close is invalid_transition, and in the app the bubble's close button is disabled while its spinner shows, so the bubble, its placeholder and its unfinished page stay where they are, and the chat lists no new page; once the answer arrives the same close succeeds. An unknown bubble is not_found, and a parallel send without a message is invalid_argument and opens no bubble. The close check reads Playhouse's own turn reservation, so one representative provider (Claude) covers the case.
    func test_parallel_chat_bubble_close_refused_while_generating() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-parallel-refused")
        let executable = try XCTUnwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"])
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        launchApp(defaultParent: nil)
        element("chat-sidebar-button").click()
        XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
        let chatID = try XCTUnwrap((try runCLI(["chat", "open"])["result"] as? [String: Any])?["id"] as? String)

        // An empty composer offers no parallel send, and the CLI refuses an empty one.
        let parallel = chatSidebarElement("composer-send-in-parallel-button")
        XCTAssertTrue(parallel.waitToExist(timeout: 10))
        XCTAssertFalse(parallel.isEnabled, "Send in parallel needs a message.")
        let empty = try runCLI(["chat", "bubble", "send", "--message", "   "], expectedStatus: 2)
        XCTAssertEqual((empty["error"] as? [String: Any])?["code"] as? String, "invalid_argument")
        let unknown = try runCLI(["chat", "bubble", "close", UUID().uuidString], expectedStatus: 3)
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? String, "not_found")
        XCTAssertTrue(parallelBubbles().isEmpty)
        XCTAssertFalse(element("parallel-chat-bubble").exists, "No bubble opens.")

        try Data("Hold the salad bubble.\n".utf8).write(to: URL(fileURLWithPath: executable + ".hold-parallel-salad-lunch"))
        sendInParallelFromChat(Self.parallelSaladPrompt)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".parallel-salad-lunch-active") }, timeout: 30))
        let salad = parallelBubbleButton(Self.parallelSaladPrompt)
        XCTAssertTrue(salad.waitToExist(timeout: 10))
        // The real bubble, with its close button, replaces the one shown while the send starts.
        XCTAssertTrue(waitUntil({ self.parallelBubbleClose(Self.parallelSaladPrompt).exists }, timeout: 15))
        let close = parallelBubbleClose(Self.parallelSaladPrompt)
        XCTAssertTrue(element("parallel-chat-bubble-progress").exists)
        XCTAssertEqual(salad.value as? String, "Answering")
        XCTAssertFalse(close.isEnabled, "The close button is disabled while the bubble answers.")
        XCTAssertFalse(salad.isEnabled, "A bubble that is still answering doesn't open yet.")
        close.click()
        let bubbleID = try XCTUnwrap(parallelBubbles().first?["id"] as? String)
        let refused = try runCLI(["chat", "bubble", "close", bubbleID], expectedStatus: 1)
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "invalid_transition")
        XCTAssertTrue(salad.exists, "The bubble stays.")
        XCTAssertTrue(parallelPlaceholder(Self.parallelSaladPrompt).exists, "Its placeholder stays.")
        XCTAssertEqual(parallelBubbles().compactMap { $0["id"] as? String }, [bubbleID])
        XCTAssertTrue(parallelChatPages().isEmpty, "The chat lists no new page.")
        attachScreenshot(named: "parallel-bubble-close-disabled-while-answering")
        attachRegionScreenshot([salad, close], named: "parallel-bubble-close-disabled-close-up")

        touch(executable + ".parallel-salad-lunch-release")
        XCTAssertTrue(waitUntil({ close.isEnabled }, timeout: 30), "The close button turns on once the bubble answers.")
        close.click()
        XCTAssertTrue(waitUntil({ !salad.exists && self.parallelBubbles().isEmpty }, timeout: 20), "The answered bubble closes.")
        XCTAssertTrue(waitUntil({ self.parallelHistoryTexts(chatID) == [Self.parallelSaladPrompt, Self.parallelSaladAnswer] }, timeout: 20))
        let returnedPages = parallelChatPages()
        XCTAssertEqual(returnedPages.count, 1)
        let returnedPageID = try XCTUnwrap(returnedPages.first?["id"] as? String)
        XCTAssertEqual(restartChatPageTexts(returnedPageID, environment: environment), [Self.parallelSaladPrompt, Self.parallelSaladAnswer])
    }

    // case-contract: test_parallel_chat_bubbles_persist_across_restart | Open parallel bubbles survive a restart: after the bridge daemon is killed while one bubble is still answering and another has answered (in the app, after a relaunch), chat bubble list still reports both with their questions and the chat turn each returns after, and the app shows both bubbles again with their placeholders. The new daemon follows the bubble turn that was running and files it on the bubble's own page, named by its close-turn, never on a page of the chat, which keeps its own messages. Both bubbles then close into place above the chat's current page, oldest first, with all their messages. The bubble is a standalone chat conversation of its own, so it recovers through the chat's provider-neutral restart path; one representative provider (Claude) covers the case.
    func test_parallel_chat_bubbles_persist_across_restart() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat()
        let mainQuestion = "Name a moon of Mars."
        _ = sendFiledRestartChatTurn(executable, mainQuestion, environment: environment)
        let mainPageID = try XCTUnwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String)
        let mainTexts = [mainQuestion, "Before restart.", "After restart."]

        // One bubble answers before the restart.
        let hikeQuestion = "Plan a weekend hike."
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        sendInParallelFromChat(hikeQuestion)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".reattach-ready") }, timeout: 20), "The first bubble's turn runs.")
        closeHeldChatTurn(executable, newTitle: "Weekend hike")
        touch(executable + ".reattach-release-quiet")
        XCTAssertTrue(waitUntil({
            let bubbles = self.parallelBubbles(environment: environment)
            return bubbles.count == 1 && bubbles[0]["isRunning"] as? Bool == false
                && self.agentManifest(kind: "claude", service: environment) == nil
        }, timeout: 30), "The first bubble answers.")

        // The other is still answering when the app closes and its daemon dies.
        let packingQuestion = "Write a packing list for the hike."
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        sendInParallelFromChat(packingQuestion)
        XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: executable + ".reattach-ready") }, timeout: 20),
                      "The second bubble's turn runs before the daemon dies.")
        XCTAssertTrue(parallelBubbleButton(packingQuestion).waitToExist(timeout: 10))
        attachScreenshot(named: "parallel-bubbles-restart-1-before")
        XCTAssertTrue(terminateAppAndWait(app))
        try killDaemon(environment: environment)

        launchApp(defaultParent: nil, environmentOverrides: environment)
        element("chat-sidebar-button").click()
        XCTAssertTrue(element("chat-sidebar").waitToExist(timeout: 10))
        let bubbles = parallelBubbles(environment: environment)
        XCTAssertEqual(bubbles.compactMap { $0["prompt"] as? String }, [hikeQuestion, packingQuestion])
        XCTAssertTrue(bubbles.allSatisfy { $0["anchorTurnID"] as? String != nil })
        XCTAssertTrue(parallelBubbleButton(hikeQuestion).waitToExist(timeout: 15), "The answered bubble is back after the relaunch.")
        XCTAssertTrue(parallelBubbleButton(packingQuestion).waitToExist(timeout: 15), "The running bubble is back after the relaunch.")
        XCTAssertTrue(waitUntil({ self.parallelBubbleButton(hikeQuestion).value as? String == "Answered" }, timeout: 10), "The answered bubble shows it is done.")
        XCTAssertEqual(parallelBubbleButton(packingQuestion).value as? String, "Answering", "The followed bubble still shows its spinner.")
        XCTAssertTrue(parallelPlaceholder(hikeQuestion).waitToExist(timeout: 10))
        XCTAssertTrue(parallelPlaceholder(packingQuestion).exists)
        let restoredPlaceholder = parallelPlaceholder(hikeQuestion)
        let transcript = chatSidebarElement("conversation-scroll-view")
        bringIntoTranscriptViewport(restoredPlaceholder, scrollView: transcript)
        XCTAssertTrue(transcript.frame.contains(restoredPlaceholder.frame))
        XCTAssertTrue(transcript.frame.contains(parallelPlaceholder(packingQuestion).frame))
        attachScreenshot(named: "parallel-bubbles-restart-2-restored")

        let packingID = try XCTUnwrap(bubbles[1]["id"] as? String)
        closeHeldChatTurn(executable, newTitle: "Packing list")
        touch(executable + ".reattach-release-quiet")
        XCTAssertTrue(waitUntil({ self.parallelHistoryTexts(packingID, environment: environment).contains("After restart.") }, timeout: 40),
                      "The followed bubble turn finishes.")
        XCTAssertTrue(waitUntil({ self.parallelBubbles(environment: environment).last?["isRunning"] as? Bool == false }, timeout: 40))
        XCTAssertEqual(parallelChatPages(environment: environment).compactMap { $0["id"] as? String }, [mainPageID],
                       "The followed bubble turn is never filed on a page of the chat.")
        XCTAssertEqual(restartChatPageTexts(mainPageID, environment: environment), mainTexts)

        for question in [hikeQuestion, packingQuestion] {
            let close = parallelBubbleClose(question)
            XCTAssertTrue(waitUntil({ close.isEnabled }, timeout: 15))
            close.click()
            XCTAssertTrue(waitUntil({ !self.parallelBubbleButton(question).exists }, timeout: 20))
        }
        XCTAssertTrue(waitUntil({
            self.parallelHistoryTexts(chatID, environment: environment) == [
                hikeQuestion, "Before restart.", "After restart.",
                packingQuestion, "Before restart.", "After restart.",
            ] + mainTexts
        }, timeout: 20), "Both bubbles return above the chat's page, oldest first.")
        let pages = parallelChatPages(environment: environment)
        XCTAssertEqual(pages.compactMap { $0["title"] as? String }.dropFirst(), ["Packing list", "Weekend hike"])
        let packingPageID = try XCTUnwrap(pages.first { $0["title"] as? String == "Packing list" }?["id"] as? String)
        XCTAssertEqual(restartChatPageTexts(packingPageID, environment: environment), [packingQuestion, "Before restart.", "After restart."])
        XCTAssertTrue(parallelBubbles(environment: environment).isEmpty)
        openReturnedParallelPage(packingPageID, title: "Packing list")
        attachScreenshot(named: "parallel-bubbles-restart-3-returned")
    }

    // case-contract: test_claude_goal_runs_native_goal_command | A Claude task runs goals through Claude Code's own /goal command: Claude reports goal support and its composer shows the Goal button. Without a session a Claude task has no goal, a blank objective is rejected, and pausing or resuming with no such goal is rejected, none of them reaching Claude. Setting a goal, from the CLI or by submitting goal entry in the composer, sends exactly /goal followed by the objective as the turn's whole prompt and returns when that turn ends; the task title is generated from the objective without the command, and the transcript shows the command and the turn's answer. The goal is read back from Claude Code's session transcript: once a check finds it met it reads as complete, with the check's duration and tokens, across fresh reads, and the window shows a Goal achieved row after the completing turn. While a held goal turn runs the goal reads as active and the window shows it as a pursued goal that is working; pausing stops that turn and clears the goal in the session with /goal clear, keeping the objective as a paused goal across fresh reads, and pausing again is rejected; resuming sends only the objective's /goal command again, leaving an unsent comment pending in the composer, and the goal completes. Clearing an active goal stops its turn and sends /goal clear, clearing a paused goal sends nothing, and either way the goal then reads as none and the window hides it. While the /goal clear that finishes a pause or a clear of an active goal runs, the session lists no running turn and the window offers neither Stop nor Continue. A message sent while that /goal clear runs waits for it and then runs as the next turn. A goal set in a fresh session, such as an optimized-context follow-up's, carries the turn's handoff context in the instructions Claude launches with, never ahead of the command. Clearing a met goal also makes it read as none, and an objective over 4,000 characters is rejected. While a goal is active, Stop leaves it set and an optimized-context follow-up keeps the goal's session instead of starting a fresh one. A goal whose resumed session Claude Code no longer has starts a new session with the recovered conversation in its launch instructions and the bare command as its prompt. The fresh optimized goal sends the bare command even when the task has a todo.
    func test_claude_goal_runs_native_goal_command() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-goal")
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        // The CLI's requests read Claude Code's sessions from the same configuration folder.
        func cli(_ arguments: [String], expectedStatus: Int32? = 0) throws -> [String: Any] {
            try runCLI(arguments, expectedStatus: expectedStatus, extraEnvironment: environment)
        }
        let executable = try XCTUnwrap(claudeFixtureExecutable)
        let historyURL = URL(fileURLWithPath: executable + ".history")
        let hold = URL(fileURLWithPath: executable + ".goal-hold")
        let working = URL(fileURLWithPath: executable + ".goal-working")
        addTeardownBlock { try? FileManager.default.removeItem(at: hold) }
        func fixtureTurns() -> [[String: Any]] {
            ((try? JSONSerialization.jsonObject(with: Data(contentsOf: historyURL))) as? [String: Any])?["turns"] as? [[String: Any]] ?? []
        }
        func goalCommands() -> [String] { fixtureTurns().compactMap { $0["goalCommand"] as? String } }
        func goal(_ id: String) throws -> [String: Any]? {
            try cli(["conversation", "goal", id, "get"])["result"] as? [String: Any]
        }
        func holdGoal() {
            try? FileManager.default.removeItem(at: working)
            FileManager.default.createFile(atPath: hold.path, contents: Data())
        }
        func releaseGoal() { try? FileManager.default.removeItem(at: hold) }
        func waitForWorkingGoal(_ objective: String) {
            XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: working.path) }, timeout: 30),
                          "The goal turn for \(objective) should be working.")
        }
        func submitGoal(_ objective: String) {
            enterGoalMode()
            let composer = element("message-composer")
            XCTAssertTrue(waitUntil({ composer.exists && composer.isHittable }, timeout: 15), "The composer should accept the goal.")
            composer.click()
            composer.typeKey("a", modifierFlags: .command)
            composer.typeKey(.delete, modifierFlags: [])
            composer.typeText(objective)
            element("send-message-button").click()
        }
        let row = element("active-goal-progress-row")
        /// A goal pause or clear stops the goal's turn on purpose: no error, and no stopped
        /// response to continue (a paused goal resumes from its row).
        func assertStoppedQuietly(_ action: String) {
            XCTAssertFalse(waitUntil({ self.element("codex-chat-error").exists || self.element("continue-response-button").exists }, timeout: 2),
                           "\(action) a goal ends its turn without an error or a Continue response.")
        }
        // `/goal clear` runs after the goal's turn is stopped; holding it keeps the window in the
        // gap where the stopped turn is already reported but the pause or clear is not done.
        let clearHold = URL(fileURLWithPath: executable + ".goal-clear-hold")
        let clearing = URL(fileURLWithPath: executable + ".goal-clearing")
        addTeardownBlock { try? FileManager.default.removeItem(at: clearHold) }
        func holdGoalClear() {
            try? FileManager.default.removeItem(at: clearing)
            FileManager.default.createFile(atPath: clearHold.path, contents: Data())
        }
        func assertQuietWhileClearing(_ action: String, whileHeld: () -> Void = {}) {
            XCTAssertTrue(waitUntil({ FileManager.default.fileExists(atPath: clearing.path) }, timeout: 20),
                          "\(action) stops the goal turn and starts /goal clear.")
            XCTAssertTrue(waitUntil({ !self.element("pause-response-button").exists }, timeout: 10),
                          "\(action) stops the goal's turn before /goal clear finishes.")
            assertStoppedQuietly("\(action) (while /goal clear runs)")
            XCTAssertFalse(element("pause-response-button").exists, "The /goal clear that finishes \(action.lowercased()) is no turn to stop.")
            attachScreenshot(named: "\(action) a Claude goal while /goal clear runs")
            attachScreenshot(named: "\(action) a Claude goal while /goal clear runs: composer close up",
                             around: [element("message-composer"), element("send-message-button")])
            whileHeld()
            try? FileManager.default.removeItem(at: clearHold)
        }
        func goalTitle() -> String { accessibleLabelOrValue(of: element("active-goal-title")) }
        let achievements = app.descendants(matching: .any).matching(identifier: "goal-achieved-banner")
        func transcriptMessages(_ role: String, _ text: String) -> XCUIElementQuery {
            app.groups.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "\(role)-message-", text))
        }

        try createTaskFixture(title: "Untitled task", roots: [fixture.primary.path])
        let goalTaskID = try taskID(named: "Untitled task")
        _ = try cli(["conversation", "provider", goalTaskID, "set", "claude"])
        XCTAssertEqual((try cli(["conversation", "provider", goalTaskID])["result"] as? [String: Any])?["supportsGoals"] as? Bool, true)
        XCTAssertNil(try goal(goalTaskID), "A Claude task with no session has no goal.")
        XCTAssertEqual((try cli(["conversation", "goal", goalTaskID, "pause"], expectedStatus: 1)["error"] as? [String: Any])?["code"] as? String, "invalid_transition")
        XCTAssertEqual((try cli(["conversation", "goal", goalTaskID, "resume"], expectedStatus: 1)["error"] as? [String: Any])?["code"] as? String, "invalid_transition")
        openTask(named: "Untitled task")
        enterGoalMode()
        element("send-message-button").click()
        XCTAssertTrue(element("codex-chat-error").waitToExist(timeout: 5), "A blank goal is rejected.")
        XCTAssertTrue(element("codex-chat-error").label.contains("4,000 characters"))
        XCTAssertEqual(goalCommands(), [], "Rejected goal changes reach no Claude turn.")

        // The composer's goal entry sends Claude Code's own /goal command as the turn's prompt.
        let objective = "Write done.txt containing ok"
        submitGoal(objective)
        XCTAssertTrue(waitUntil({ goalCommands().contains(objective) && self.noTurnIsRunning() }, timeout: 30), "The goal turn should run and end.")
        let goalTurn = try XCTUnwrap(fixtureTurns().first { $0["goalCommand"] as? String == objective })
        XCTAssertEqual(goalTurn["userText"] as? String, "/goal \(objective)", "The prompt is exactly the /goal command.")
        let titleTurn = try XCTUnwrap(fixtureTurns().last { ($0["userText"] as? String ?? "").hasPrefix("Write a concise task title") })
        XCTAssertTrue((titleTurn["userText"] as? String ?? "").contains(objective), "The title is generated from the objective.")
        XCTAssertFalse((titleTurn["userText"] as? String ?? "").contains("/goal"), "The title request leaves out the command.")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: self.element("task-view-title")) == "Generated Claude title" }, timeout: 10))
        XCTAssertTrue(transcriptMessages("user", "/goal \(objective)").firstMatch.waitToExist(timeout: 10), "The transcript shows the goal command.")
        XCTAssertTrue(transcriptMessages("assistant", "The goal is met: \(objective)").firstMatch.waitToExist(timeout: 10), "The transcript shows the turn's answer.")
        XCTAssertTrue(achievements.firstMatch.waitToExist(timeout: 10), "A met Claude goal shows its achievement.")
        XCTAssertTrue(accessibleLabelOrValue(of: achievements.firstMatch).contains("Goal achieved"))
        let firstAnswer = transcriptMessages("assistant", "The goal is met: \(objective)").firstMatch
        XCTAssertTrue(waitUntil({ achievements.firstMatch.frame.minY > firstAnswer.frame.maxY }, timeout: 10),
                      "The achievement follows the turn that met the goal.")
        XCTAssertFalse(row.exists, "A met goal is no longer pursued.")
        let met = try XCTUnwrap(try goal(goalTaskID))
        XCTAssertEqual(met["status"] as? String, "complete")
        XCTAssertEqual(met["tokensUsed"] as? Int, 1234)
        XCTAssertEqual(met["timeUsedSeconds"] as? Double, 4)
        attachScreenshot(named: "Claude goal met: the /goal turn and its achievement")
        attachElementScreenshot(achievements.firstMatch, named: "Claude goal achievement close up")

        // A held goal turn is a pursued goal that is working; pausing stops it and clears the goal.
        let second = "Keep the build green"
        holdGoal()
        submitGoal(second)
        waitForWorkingGoal(second)
        XCTAssertTrue(row.waitToExist(timeout: 10), "A pursued Claude goal shows its row.")
        XCTAssertTrue(waitUntil({ goalTitle().contains("Pursuing goal") && goalTitle().contains(second) }, timeout: 10), "Unexpected goal title: \(goalTitle())")
        XCTAssertTrue(waitUntil({ self.element("pause-response-button").exists }, timeout: 10), "The window follows the goal's working turn with its stop control.")
        XCTAssertEqual(try goal(goalTaskID)?["status"] as? String, "active")
        attachScreenshot(named: "Pursuing a Claude goal while its turn works")
        attachElementScreenshot(row, named: "Pursued Claude goal row close up")
        holdGoalClear()
        element("goal-pause-resume-button").click()
        assertQuietWhileClearing("Pausing")
        XCTAssertTrue(waitUntil({ goalTitle().contains("Paused goal") }, timeout: 20), "Pausing shows the paused goal.")
        XCTAssertTrue(waitUntil({ goalCommands().suffix(2) == [second, "clear"] && self.noTurnIsRunning() }, timeout: 20),
                      "Pausing stops the goal turn and sends /goal clear.")
        releaseGoal()
        XCTAssertTrue(waitUntil({ !self.element("pause-response-button").exists }, timeout: 10), "A paused goal has no turn working.")
        assertStoppedQuietly("Pausing")
        XCTAssertEqual(try goal(goalTaskID)?["status"] as? String, "paused", "The paused goal persists.")
        attachScreenshot(named: "Paused Claude goal")
        XCTAssertEqual((try cli(["conversation", "goal", goalTaskID, "pause"], expectedStatus: 1)["error"] as? [String: Any])?["code"] as? String, "invalid_transition")
        attachElementScreenshot(row, named: "Paused Claude goal row close up")
        element("back-to-board-button").click()
        openTask(named: "Generated Claude title")
        XCTAssertTrue(row.waitToExist(timeout: 10), "Reopening the task restores the paused goal.")
        XCTAssertTrue(waitUntil({ goalTitle().contains("Paused goal") && goalTitle().contains(second) }, timeout: 10))
        XCTAssertFalse(element("continue-response-button").exists, "A reopened paused goal resumes from its row, not as a stopped response.")

        // Resuming sends only the objective's /goal command again, never an unsent comment, and the goal completes.
        // The latest answer is the one the reopened transcript shows.
        let answers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant-message-"))
        XCTAssertTrue(answers.firstMatch.waitToExist(timeout: 10), "The goal's answer can be commented on.")
        let latestAnswer = try XCTUnwrap(answers.allElementsBoundByIndex.max { $0.frame.minY < $1.frame.minY })
        let commented = latestAnswer.descendants(matching: .staticText).firstMatch
        XCTAssertTrue(commented.waitToExist(timeout: 10), "The goal's answer exposes its text.")
        commented.click()
        commented.typeKey("a", modifierFlags: .command)
        addCommentFromSelection("Unsent note before resuming")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: goalTaskID)?["pendingCommentCount"] as? Int) == 1 }, timeout: 10))
        element("goal-pause-resume-button").click()
        XCTAssertTrue(waitUntil({ goalCommands().filter { $0 == second }.count == 2 && self.noTurnIsRunning() }, timeout: 30),
                      "Resuming sends the goal's command again, without the unsent comment.")
        XCTAssertEqual(try taskRecord(id: goalTaskID)?["pendingCommentCount"] as? Int, 1, "The comment stays unsent after resuming.")
        XCTAssertTrue(element("pending-comment-count").exists, "The composer still shows the unsent comment.")
        attachScreenshot(named: "Resumed Claude goal with the comment still unsent")
        // The met goal's row closes and its prompt suggestion opens above the composer a moment
        // after the turn ends, moving the comment chip; a click before that lands on empty space.
        XCTAssertTrue(waitUntil({ !row.exists && self.element("prompt-suggestion-chip").exists }, timeout: 20),
                      "The resumed goal settles: its row closes and its suggestion shows.")
        let discardComments = element("discard-pending-comments-button")
        XCTAssertTrue(waitForStableFrame(discardComments), "The comment chip stops moving before it is discarded.")
        discardComments.click()
        XCTAssertTrue(element("pending-comment-count").waitForNonExistence(timeout: 5), "Discarding removes the comment chip.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: goalTaskID)?["pendingCommentCount"] as? Int) == 0 }, timeout: 10))
        // The first achievement may have scrolled out of the lazy transcript; both stay recorded.
        let secondAnswers = transcriptMessages("assistant", "The goal is met: \(second)")
        XCTAssertTrue(waitUntil({
            guard secondAnswers.count > 0 else { return false }
            let answerBottom = secondAnswers.element(boundBy: secondAnswers.count - 1).frame.maxY
            return achievements.allElementsBoundByIndex.contains { $0.frame.minY > answerBottom }
        }, timeout: 15), "The resumed goal's achievement follows its own answer.")
        let timeline = try XCTUnwrap(UserDefaults(suiteName: preferencesSuiteName)?
            .data(forKey: "playhouse.codex.goal-achievement-timeline.\(goalTaskID.uppercased())"))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: timeline) as? [Any])?.count, 2, "Both met goals keep their achievement.")
        XCTAssertTrue(waitUntil({ !row.exists }, timeout: 10))
        XCTAssertEqual(try goal(goalTaskID)?["status"] as? String, "complete")
        attachScreenshot(named: "Resumed Claude goal met")

        // Clearing an active goal stops its turn and clears it in the session.
        let third = "Document the release"
        holdGoal()
        submitGoal(third)
        waitForWorkingGoal(third)
        XCTAssertTrue(waitUntil({ goalTitle().contains(third) }, timeout: 10))
        holdGoalClear()
        element("goal-clear-button").click()
        // A message sent while /goal clear runs waits for it and then runs as the next turn.
        let note = "Note the release date."
        assertQuietWhileClearing("Clearing") {
            // A plain message, not a new goal.
            if isModeOn("conversation-goal-button") { element("conversation-goal-button").click() }
            XCTAssertTrue(waitUntil({ !self.isModeOn("conversation-goal-button") }, timeout: 5))
            let composer = element("message-composer")
            composer.click()
            composer.typeText(note)
            element("send-message-button").click()
            XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: goalTaskID)?["pendingSubmittedPrompt"] as? String) == note }, timeout: 10),
                          "The message sent during /goal clear is accepted.")
        }
        XCTAssertTrue(waitUntil({ !row.exists }, timeout: 20), "Clearing hides the goal.")
        func ranAfterLastClear(_ text: String) -> Bool {
            let turns = fixtureTurns()
            guard let clear = turns.lastIndex(where: { $0["goalCommand"] as? String == "clear" }) else { return false }
            return turns[(clear + 1)...].contains { $0["userText"] as? String == text }
        }
        XCTAssertTrue(waitUntil({ goalCommands().suffix(2) == [third, "clear"] && ranAfterLastClear(note)
            && self.noTurnIsRunning() }, timeout: 20), "The message runs after /goal clear.")
        XCTAssertTrue(transcriptMessages("user", note).firstMatch.waitToExist(timeout: 10), "The transcript shows the message sent during /goal clear.")
        releaseGoal()
        assertStoppedQuietly("Clearing")
        XCTAssertNil(try goal(goalTaskID), "A cleared goal reads as none.")

        // Clearing a paused goal sends nothing to Claude Code.
        let fourth = "Tidy the changelog"
        holdGoal()
        submitGoal(fourth)
        waitForWorkingGoal(fourth)
        XCTAssertTrue(waitUntil({ goalTitle().contains(fourth) }, timeout: 10))
        element("goal-pause-resume-button").click()
        XCTAssertTrue(waitUntil({ goalTitle().contains("Paused goal") && self.noTurnIsRunning() }, timeout: 20))
        releaseGoal()
        let sent = goalCommands().count
        element("goal-clear-button").click()
        XCTAssertTrue(waitUntil({ !row.exists }, timeout: 10))
        XCTAssertNil(try goal(goalTaskID))
        XCTAssertEqual(goalCommands().count, sent, "Clearing a paused goal sends no command.")

        // A goal set in a fresh optimized-context session carries its context in the launch instructions.
        try createTaskFixture(title: "Seeded goal task", roots: [fixture.primary.path])
        let seededID = try taskID(named: "Seeded goal task")
        _ = try cli(["conversation", "provider", seededID, "set", "claude"])
        _ = try cli(["conversation", "context-mode", seededID, "set", "optimized"])
        _ = try cli(["conversation", "send", seededID, "--message", "Survey the repository."])
        _ = try cli(["task", "todo", "add", seededID, "--title", "Review survey"])
        openTask(named: "Seeded goal task")
        submitGoal("Summarize the survey")
        XCTAssertTrue(waitUntil({ goalCommands().contains("Summarize the survey") && self.noTurnIsRunning() }, timeout: 30))
        let seededGoal = try XCTUnwrap(try goal(seededID))
        XCTAssertTrue(transcriptMessages("user", "/goal Summarize the survey").firstMatch.waitToExist(timeout: 10))
        XCTAssertEqual(seededGoal["status"] as? String, "complete")
        let seededTurn = try XCTUnwrap(fixtureTurns().first { $0["goalCommand"] as? String == "Summarize the survey" })
        XCTAssertEqual(seededTurn["userText"] as? String, "/goal Summarize the survey", "No context goes ahead of the command.")
        let arguments = try XCTUnwrap(seededTurn["arguments"] as? [String])
        let instructions = arguments[try XCTUnwrap(arguments.firstIndex(of: "--append-system-prompt")) + 1]
        XCTAssertTrue(instructions.contains("<playhouse-handoff-context>"))
        XCTAssertTrue(instructions.contains("Survey the repository."), "The seed reaches Claude in its launch instructions.")

        // Clearing a met goal makes it read as none, and an over-long goal is rejected.
        _ = try cli(["conversation", "goal", seededID, "clear"])
        XCTAssertNil(try goal(seededID), "A cleared met goal reads as none.")
        let tooLong = try cli(["conversation", "goal", seededID, "set", "--text", String(repeating: "x", count: 4001)], expectedStatus: 2)
        XCTAssertEqual((tooLong["error"] as? [String: Any])?["code"] as? String, "invalid_argument")

        // While a goal is active, an optimized follow-up keeps the goal's session.
        holdGoal()
        let heldSet = try startCLIProcess(["conversation", "goal", seededID, "set", "--text", "Hold the survey goal"], extraEnvironment: environment)
        waitForWorkingGoal("Hold the survey goal")
        let heldSession = try XCTUnwrap(try taskRecord(id: seededID)?["claudeSessionID"] as? String)
        _ = try cli(["conversation", "stop", seededID])
        releaseGoal()
        let stopped = try XCTUnwrap(try finishCLIProcess(heldSet)["result"] as? [String: Any])
        XCTAssertEqual(stopped["status"] as? String, "active", "Stop leaves the goal set.")
        _ = try cli(["conversation", "send", seededID, "--message", "Status update?"])
        let followUp = try XCTUnwrap(fixtureTurns().last { ($0["userText"] as? String ?? "").hasSuffix("Status update?") })
        XCTAssertEqual(followUp["sessionID"] as? String, heldSession, "The goal's session is kept.")
        XCTAssertEqual(followUp["resumed"] as? Bool, true)
        _ = try cli(["conversation", "goal", seededID, "clear"])

        // A goal whose resumed session is missing gets the recovered conversation in its launch instructions.
        _ = try cli(["conversation", "context-mode", seededID, "set", "full"])
        try Data("Playhouse test owns this missing-session trigger.\n".utf8).write(to: URL(fileURLWithPath: executable + ".missing-resume"))
        let recoveredGoal = try XCTUnwrap(try cli(["conversation", "goal", seededID, "set", "--text", "Recheck the survey"])["result"] as? [String: Any])
        XCTAssertEqual(recoveredGoal["status"] as? String, "complete")
        let recovered = try XCTUnwrap(fixtureTurns().first { $0["goalCommand"] as? String == "Recheck the survey" })
        XCTAssertEqual(recovered["userText"] as? String, "/goal Recheck the survey", "No recovered context goes ahead of the command.")
        let recoveredArguments = try XCTUnwrap(recovered["arguments"] as? [String])
        let recoveredInstructions = recoveredArguments[try XCTUnwrap(recoveredArguments.firstIndex(of: "--append-system-prompt")) + 1]
        XCTAssertTrue(recoveredInstructions.contains("Survey the repository."), "The recovered conversation reaches Claude in its launch instructions.")
    }
    /// A repository whose `node_modules` is ignored, as a JavaScript project's is.
    func makeIgnoredDependenciesRepository(_ name: String) throws -> URL {
        let repository = dataDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try runGit(repository, "init", "--initial-branch=main")
        try runGit(repository, "config", "user.name", "Playhouse Test")
        try runGit(repository, "config", "user.email", "playhouse-test@example.invalid")
        try "node_modules/\n".write(to: repository.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "background removal fixture\n".write(to: repository.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(repository, "add", ".gitignore", "README.md")
        try runGit(repository, "commit", "-m", "Baseline")
        return repository
    }

    /// A large ignored folder like the `node_modules` an agent installs.
    func fillDependencies(_ worktree: URL, count: Int) throws {
        for index in 0..<count {
            let package = worktree.appendingPathComponent("node_modules/package-\(index / 100)", isDirectory: true)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try "module.exports = 1;\n".write(to: package.appendingPathComponent("file-\(index).js"), atomically: false, encoding: .utf8)
        }
    }

    var pendingDeletionDirectory: URL {
        dataDirectory.appendingPathComponent("task-worktrees/.pending-deletion", isDirectory: true)
    }

    func pendingDeletions() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: pendingDeletionDirectory, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.path < $1.path }
    }

    /// Done tasks leave the board for the Done archive, so the screenshot shows the archive.
    func assertTaskArchivedWithScreenshot(_ title: String, named name: String) throws {
        let taskID = try taskID(named: title)
        element("done-archive-button").click()
        let row = element("done-archive-task-\(taskID)")
        XCTAssertTrue(row.waitToExist(timeout: 10), "\(title) should appear in the completed task archive.")
        // The archive slides in from the window's edge; capture it once it has.
        let panel = element("done-archive-panel")
        _ = waitUntil({ panel.exists && panel.frame.maxX <= self.app.windows.firstMatch.frame.maxX + 1 }, timeout: 5)
        attachScreenshot(named: name)
        if panel.exists { attachElementScreenshot(panel, named: "\(name) (Done archive)") }
        element("close-done-archive-button").click()
    }

    /// Whether a diagnostic event names this pending-deletion folder, which /tmp and
    /// /private/tmp spell differently.
    func isPendingFolder(_ event: [String: Any], _ folder: URL) -> Bool {
        (event["pendingDeletionPath"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } == folder.lastPathComponent
    }

    func listedWorktrees(_ repository: URL) throws -> [String] {
        try runGitOutput(repository, "worktree", "list", "--porcelain").split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("worktree ") }.map { String($0.dropFirst("worktree ".count)) }
    }

    /// A branch Git still thinks is checked out can't be checked out again.
    func assertBranchFree(_ repository: URL, _ branch: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let checkout = dataDirectory.appendingPathComponent("branch-check-\(UUID().uuidString.prefix(8))")
        try runGit(repository, "worktree", "add", checkout.path, branch)
        try runGit(repository, "worktree", "remove", checkout.path)
    }

    /// Deletes the worktree's admin entry under its repository's `.git/worktrees`, as a removal
    /// Git half finished leaves it, so Git can no longer read the worktree.
    func orphanWorktree(_ worktree: URL) throws {
        let admin = try runGitOutput(worktree, "rev-parse", "--git-dir")
        try FileManager.default.removeItem(atPath: admin)
        // The worktree's .git file still points at the deleted entry, so Git can no longer read it.
        let gitFile = try String(contentsOf: worktree.appendingPathComponent(".git"), encoding: .utf8)
        XCTAssertTrue(gitFile.contains("worktrees/\(URL(fileURLWithPath: admin).lastPathComponent)"),"The worktree still points at its admin entry.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: admin), "Git can no longer read the orphaned worktree.")
    }

    // case-contract: test_task_done_and_delete_remove_worktrees_in_background | Moving a reviewed task whose worktree holds a large ignored node_modules folder to Done answers without waiting for its files: before the move returns, the worktree folder is renamed aside into the worktree root's pending-deletion folder and pruned from Git, so its path is gone, `git worktree list` no longer lists it and its branch can be checked out again, while reading the task, its conversation history and its pull request status answer at once. Its files are deleted in the background, which is recorded with its duration, and the renamed folder is gone once that finishes. Deleting a task removes its worktree the same way. A background deletion that fails is recorded with its error and duration and neither fails nor undoes the move; its renamed folder stays in the pending-deletion folder, and a later daemon deletes it in the background, recording a recovery sweep. In the window the task shows in Done as soon as it is dropped there.
    func test_task_done_and_delete_remove_worktrees_in_background() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // A folder a daemon that quit before deleting it left behind; the app's daemon deletes it.
        let leftover = pendingDeletionDirectory.appendingPathComponent("leftover-\(UUID().uuidString)", isDirectory: true)
        try fillDependencies(leftover, count: 50)
        let repository = try makeIgnoredDependenciesRepository("background-removal-ui")
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: ["PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS": "15"])
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: leftover.path) }, timeout: 40), "The daemon's sweep deletes the leftover folder.")
        XCTAssertTrue(waitUntil({
            ((try? self.diagnosticEvents()) ?? []).contains { $0["event"] as? String == "worktree.removal.delete_succeeded" && $0["reason"] as? String == "recovery" }
        }, timeout: 10), "The recovery sweep's deletion is recorded.")

        _ = try runCLI(["task", "create", "--title", "Background Done UI", "--prompt", "Fixture task description.", "--repo", repository.path])
        openTask(named: "Background Done UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Background Done UI")
        element("back-to-board-button").click()
        let record = try XCTUnwrap((taskRecord(named: "Background Done UI")?["repositoryWorktrees"] as? [[String: Any]])?.first)
        let worktree = URL(fileURLWithPath: try XCTUnwrap(record["worktreePath"] as? String))
        let branch = try XCTUnwrap(record["branch"] as? String)
        try fillDependencies(worktree, count: 1000)
        let card = app.buttons["Background Done UI"].firstMatch
        XCTAssertTrue(card.waitToExist(timeout: 5))
        dragTaskToDone(card)
        let dropped = Date()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(named: "Background Done UI")?["status"] as? String) == "Done" }, timeout: 5),
                      "The task is Done as soon as it is dropped there.")
        XCTAssertLessThan(Date().timeIntervalSince(dropped), 6, "Done must not wait for the worktree's files to be deleted.")
        XCTAssertFalse(app.staticTexts["Couldn't move task to Done"].exists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path), "The worktree folder is renamed aside before the move answers.")
        let pending = pendingDeletions()
        XCTAssertEqual(pending.count, 1, "The renamed worktree waits in the pending-deletion folder.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending[0].appendingPathComponent("node_modules").path), "Its files are still being deleted.")
        XCTAssertFalse(try listedWorktrees(repository).contains(worktree.path), "Git no longer lists the removed worktree.")
        try assertBranchFree(repository, branch)
        try runGit(repository, "show-ref", "--verify", "--quiet", "refs/heads/\(branch)")
        let doneTaskID = try taskID(named: "Background Done UI")
        let readStarted = Date()
        _ = try runCLI(["conversation", "history", doneTaskID])
        _ = try runCLI(["task", "pr", "status", doneTaskID], extraEnvironment: try makeGitHubStateFixture(expectedNumbers: []))
        XCTAssertLessThan(Date().timeIntervalSince(readStarted), 6, "Reading the history and pull requests doesn't wait for the deletion.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending[0].path), "The deletion is still held back while the task is read.")
        try assertTaskArchivedWithScreenshot("Background Done UI", named: "Done answers while the worktree's files are still being deleted")
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: pending[0].path) }, timeout: 40), "The background deletion removes the renamed worktree.")
        // The deletion is recorded just after the folder goes.
        XCTAssertTrue(waitUntil({
            ((try? self.diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "worktree.removal.delete_succeeded" && self.isPendingFolder($0, pending[0]) && $0["durationMilliseconds"] != nil
            }
        }, timeout: 10), "The deletion is recorded with its duration.")

        // Deleting a task removes its worktree the same way.
        _ = try runCLI(["task", "create", "--title", "Background delete UI", "--prompt", "Fixture task description.", "--repo", repository.path])
        openTask(named: "Background delete UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Background delete UI")
        element("back-to-board-button").click()
        let deletedRecord = try XCTUnwrap((taskRecord(named: "Background delete UI")?["repositoryWorktrees"] as? [[String: Any]])?.first)
        let deletedWorktree = URL(fileURLWithPath: try XCTUnwrap(deletedRecord["worktreePath"] as? String))
        try fillDependencies(deletedWorktree, count: 300)
        deleteTaskFromContextMenu("Background delete UI")
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5))
        element("confirm-delete-task-button").click()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(named: "Background delete UI")) == nil }, timeout: 6), "The delete doesn't wait for the worktree's files.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: deletedWorktree.path))
        XCTAssertFalse(try listedWorktrees(repository).contains(deletedWorktree.path))
        let pendingDelete = pendingDeletions()
        XCTAssertEqual(pendingDelete.count, 1)
        // A folder that can't leave the pending-deletion folder can't be deleted: the failure is
        // recorded, the delete stands and the folder waits for a later sweep.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: pendingDeletionDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pendingDeletionDirectory.path) }
        XCTAssertTrue(waitUntil({
            ((try? self.diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "worktree.removal.delete_failed" && self.isPendingFolder($0, pendingDelete[0])
                    && $0["errorDescription"] != nil && $0["durationMilliseconds"] != nil
            }
        }, timeout: 40), "The failed deletion is recorded with its error and duration.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingDelete[0].path), "A failed deletion leaves the renamed folder for the sweep.")
        XCTAssertFalse(app.buttons["Background delete UI"].exists, "A failed background deletion doesn't bring the task back.")
        XCTAssertFalse(app.staticTexts["Couldn't delete task"].exists)
    }

    // case-contract: test_task_done_removes_orphaned_worktree | A task whose worktree Git no longer knows (its admin entry under the repository's .git/worktrees is gone, as a removal Git half finished leaves it, so every Git command in the folder fails) still moves to Done without confirmation: the move records the worktree as orphaned instead of failing on git status, renames it aside and deletes it in the background, so its folder is gone afterwards and Git doesn't list it. Deleting a task whose worktree is orphaned the same way succeeds and removes the folder. In the window, dropping the orphaned task on Done moves it to Done with no error alert.
    func test_task_done_removes_orphaned_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["task", "create", "--title", "Orphaned Done UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        openTask(named: "Orphaned Done UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Orphaned Done UI")
        element("back-to-board-button").click()
        let worktree = URL(fileURLWithPath: try XCTUnwrap((taskRecord(named: "Orphaned Done UI")?["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        try orphanWorktree(worktree)
        let card = app.buttons["Orphaned Done UI"].firstMatch
        XCTAssertTrue(card.waitToExist(timeout: 5))
        dragTaskToDone(card)
        XCTAssertFalse(app.sheets.buttons["Discard Changes and Mark Done"].waitToExist(timeout: 2), "An orphaned worktree has no changes to confirm discarding.")
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(named: "Orphaned Done UI")?["status"] as? String) == "Done" }, timeout: 15),
                      "The orphaned task moves to Done.")
        XCTAssertFalse(app.staticTexts["Couldn't move task to Done"].exists, "No error alert appears.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path), "The orphaned worktree's folder is taken away.")
        XCTAssertFalse(try listedWorktrees(fixture.primary).contains(worktree.path))
        XCTAssertTrue(try diagnosticEvents().contains { $0["event"] as? String == "worktree.check_changes.orphaned" && $0["worktreePath"] as? String == worktree.path },
                      "The change check records the orphaned worktree instead of failing.")
        try assertTaskArchivedWithScreenshot("Orphaned Done UI", named: "An orphaned worktree's task moves to Done without an error")
        XCTAssertTrue(waitUntil({ self.pendingDeletions().isEmpty }, timeout: 40), "The orphaned folder is deleted in the background.")

        _ = try runCLI(["task", "create", "--title", "Orphaned delete UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        openTask(named: "Orphaned delete UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Orphaned delete UI")
        element("back-to-board-button").click()
        let deletedWorktree = URL(fileURLWithPath: try XCTUnwrap((taskRecord(named: "Orphaned delete UI")?["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        try orphanWorktree(deletedWorktree)
        deleteTaskFromContextMenu("Orphaned delete UI")
        XCTAssertTrue(element("confirm-delete-task-button").waitToExist(timeout: 5), "A task with a conversation still asks before it is deleted.")
        element("confirm-delete-task-button").click()
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(named: "Orphaned delete UI")) == nil }, timeout: 10))
        XCTAssertFalse(app.staticTexts["Couldn't delete task"].exists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: deletedWorktree.path))
        XCTAssertTrue(waitUntil({ self.pendingDeletions().isEmpty }, timeout: 40))
    }

    // case-contract: test_task_pr_status_survives_missing_worktree | A task in Review whose linked pull request's worktree folder vanishes while a probe reads from it, whose worktree Git later lost track of, and whose worktree folder was then deleted by hand, still reads its pull request: a probe that loses its folder midway is retried once from the repository, `task pr status` runs GitHub CLI from the repository instead of the broken or missing folder and returns the pull request with the worktree's path, and once the pull request merged the task moves to Done. In the window the card keeps its pull request link and no pull request alert appears when the folder vanishes during a probe or is missing; when every probe fails the same way, the alert shows once and a later probe that fails the same way doesn't show it again.
    func test_task_pr_status_survives_missing_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let callsURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_CALL_LOG"]))
        func callCount() -> Int { ((try? String(contentsOf: callsURL, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).count }
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment.merging(Self.prCheckCooldownEnvironment) { $1 })
        let created = try XCTUnwrap(try runCLI(["task", "create", "--title", "Missing worktree PR UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        try setPullRequestMode("manual", taskID: taskID)
        openTask(named: "Missing worktree PR UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Missing worktree PR UI")
        element("back-to-board-button").click()
        let record = try XCTUnwrap((taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first)
        let worktree = URL(fileURLWithPath: try XCTUnwrap(record["worktreePath"] as? String))
        let branch = try XCTUnwrap(record["branch"] as? String)
        let url = "https://github.com/playhouse-test/fixture/pull/641"
        try "head.\(branch)=641\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "link", taskID, "--worktree", worktree.path, "--url", url], extraEnvironment: ghEnvironment)
        let link = app.links["task-pr-link-\(taskID)-641"]
        XCTAssertTrue(link.waitToExist(timeout: 20), app.debugDescription)
        let alert = app.sheets.matching(NSPredicate(format: "label == %@", "alert")).firstMatch
        func probeAgain(_ message: String) {
            let before = callCount()
            Thread.sleep(forTimeInterval: Self.prCheckCooldown + 0.2)
            activateOtherAppThenReturn()
            XCTAssertTrue(waitUntil({ callCount() > before }, timeout: 15), message)
        }

        // The folder vanishes while a probe reads from it.
        try "head.\(branch)=641\n641.hide-folder=\(worktree.path)\n".write(to: stateURL, atomically: true, encoding: .utf8)
        probeAgain("Regaining focus probes the pull request while its folder vanishes.")
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: worktree.path) }, timeout: 10), "The folder vanished during the probe.")
        XCTAssertFalse(alert.waitToExist(timeout: 3), "A worktree folder that vanishes during the probe doesn't fail it.")
        XCTAssertTrue(link.exists, "The card keeps its pull request link.")
        try FileManager.default.moveItem(at: URL(fileURLWithPath: worktree.path + ".hidden"), to: worktree)
        try "head.\(branch)=641\n".write(to: stateURL, atomically: true, encoding: .utf8)

        // Git loses track of the worktree, then its folder is deleted by hand.
        try orphanWorktree(worktree)
        try FileManager.default.removeItem(at: worktree)
        probeAgain("Regaining focus probes the pull request of the missing worktree.")
        XCTAssertFalse(alert.waitToExist(timeout: 3), "A missing worktree folder doesn't fail the pull request probe.")
        XCTAssertTrue(link.exists, "The card keeps its pull request link.")
        XCTAssertTrue(waitUntil({ link.value as? String == "green" }, timeout: 10), "The probe still reads the pull request's checks: \(String(describing: link.value))")
        revealOnBoard(link)
        attachScreenshot(named: "The card keeps its pull request after the worktree folder was deleted")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "The card's pull request link with its worktree folder gone")
        let status = try XCTUnwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])
        XCTAssertEqual(status.map { [$0["number"] as? Int ?? 0] }, [[641]])
        XCTAssertEqual(status.first?["worktreePath"] as? String, worktree.path)

        // A probe that keeps failing the same way alerts once.
        try "head.\(branch)=641\n641.checks=unknown-state\n".write(to: stateURL, atomically: true, encoding: .utf8)
        probeAgain("Regaining focus probes again.")
        XCTAssertTrue(alert.waitToExist(timeout: 10), "A failing probe raises the alert.")
        XCTAssertTrue(alert.staticTexts["Pull request operation failed"].exists)
        attachScreenshot(named: "A failing probe raises the alert once")
        alert.buttons["OK"].click()
        XCTAssertTrue(waitForDisappearance(alert))
        probeAgain("Regaining focus probes once more.")
        XCTAssertFalse(alert.waitToExist(timeout: 3), "The same failure on a later probe doesn't raise the alert again.")

        try "head.\(branch)=641\n641=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        probeAgain("Regaining focus reads the merged pull request.")
        let card = element("task-card-\(taskID)")
        dragTaskToDone(card)
        XCTAssertTrue(waitUntil({ (try? self.taskRecord(id: taskID)?["status"] as? String) == "Done" }, timeout: 15),
                      "The merge is confirmed without the worktree folder and the task moves to Done.")
        XCTAssertFalse(app.staticTexts["Couldn't move task to Done"].exists)
        XCTAssertFalse(alert.exists)
    }
}
