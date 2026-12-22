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
    // case-contract: test_settings_cpu_usage_color_max_round_trip | The CPU usage color maximum defaults to one fully busy core per logical CPU, round-trips through the CLI/XPC settings commands, and rejects a non-positive value as invalid_argument without changing the stored setting.
    func test_settings_cpu_usage_color_max_round_trip() throws {
        launchApp(defaultParent: fixture.parent.path)
        let expectedDefault = ProcessInfo.processInfo.activeProcessorCount * 100
        XCTAssertEqual(
            (try runCLI(["settings", "get"])["result"] as? [String: Any])?["cpuUsageColorMax"] as? Int, expectedDefault,
            "The bar's scale tops out at one busy core per logical CPU by default."
        )

        app.typeKey(",", modifierFlags: .command)
        let preferences = settingsWindow
        XCTAssertTrue(preferences.waitToExist(timeout: 10), "Workspace Settings did not open.")
        let maxField = preferences.descendants(matching: .any)
            .matching(identifier: "cpu-usage-color-max-field").firstMatch
        XCTAssertTrue(maxField.waitToExist(timeout: 5), "Settings should expose the CPU usage maximum.")
        XCTAssertEqual(maxField.value as? String, expectedDefault.formatted(), "The field should show the stored maximum.")
        attachScreenshot(named: "Workspace Settings exposes the CPU usage color maximum")
        maxField.click()
        maxField.typeKey("a", modifierFlags: .command)
        maxField.typeText("250\r")
        XCTAssertTrue(waitUntil({
            ((try? self.runCLI(["settings", "get"])["result"] as? [String: Any])?["cpuUsageColorMax"] as? Int) == 250
        }, timeout: 10), "An edited maximum should save through the same settings manager the CLI reads.")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitUntil({ !preferences.exists }, timeout: 5))

        assertCLIError(
            try runCLI(["settings", "set-cpu-usage-color-max", "0"], expectedStatus: 2),
            code: "invalid_argument"
        )
        XCTAssertEqual(
            (try runCLI(["settings", "get"])["result"] as? [String: Any])?["cpuUsageColorMax"] as? Int, 250,
            "A rejected maximum should leave the stored one alone."
        )
    }
    // case-contract: test_settings_status_sounds_toggle_mutes_task_sounds | Task status sounds are on by default and turn off and back on through the CLI/XPC settings commands, persisting across a fresh read; an unknown value is rejected as invalid_argument without changing the stored setting. With sounds off, a task that waits for a response and then settles in Review after its turn plays no sound and records the Ping and Glass it would have played as muted; once sounds are back on, the next such task plays Ping then Glass, and because the test runner sets PLAYHOUSE_MUTE_SOUNDS=1 each played sound is recorded as muted by the environment (played at volume 0). In the visible UI, the Workspace Settings Sounds toggle shows the stored setting and turning it off or on changes the setting the bridge reads.
    func test_settings_status_sounds_toggle_mutes_task_sounds() throws {
        launchApp(defaultParent: fixture.parent.path)
        func storedSounds() -> Bool? {
            (try? runCLI(["settings", "get"])["result"] as? [String: Any])?["statusSounds"] as? Bool
        }
        func sounds(_ taskID: String, _ event: String) throws -> [String] {
            try diagnosticEvents().filter { $0["event"] as? String == event && $0["taskID"] as? String == taskID }
                .compactMap { $0["sound"] as? String }
        }
        func soundsToggle() -> XCUIElement {
            app.typeKey(",", modifierFlags: .command)
            XCTAssertTrue(settingsWindow.waitToExist(timeout: 10), "Workspace Settings did not open.")
            let toggle = settingsWindow.descendants(matching: .any).matching(identifier: "status-sounds-toggle").firstMatch
            XCTAssertTrue(toggle.waitToExist(timeout: 5), "Settings should expose the status sounds toggle.")
            return toggle
        }
        func closeSettings() {
            let preferences = settingsWindow
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(waitUntil({ !preferences.exists }, timeout: 5))
        }
        XCTAssertEqual(storedSounds(), true, "Status sounds are on by default.")

        var toggle = soundsToggle()
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 1, "The toggle should show sounds on by default.")
        toggle.click()
        XCTAssertTrue(waitUntil({ storedSounds() == false }, timeout: 10), "The visible toggle should turn sounds off in the settings the CLI reads.")
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 0)
        closeSettings()

        assertCLIError(try runCLI(["settings", "set-status-sounds", "maybe"], expectedStatus: 2), code: "invalid_argument")
        XCTAssertEqual(storedSounds(), false, "A rejected value should leave the stored setting alone.")

        try createTaskFixture(title: "Muted status sound", roots: [fixture.primary.path])
        let mutedID = try taskID(named: "Muted status sound")
        openTask(named: "Muted status sound")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Muted status sound")
        XCTAssertEqual(try sounds(mutedID, "task.status_sound.played"), [], "A muted task reaching Review plays no sound.")
        // The fixture turn asks a question first, so the task waits for a response (Ping) before settling in Review (Glass).
        XCTAssertEqual(try sounds(mutedID, "task.status_sound.muted"), ["Ping", "Glass"])
        element("back-to-board-button").click()
        XCTAssertTrue(element("board-title").waitToExist(timeout: 10))

        toggle = soundsToggle()
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 0, "The toggle should reopen showing sounds off.")
        // Captured on reopen, not right after the click, so the switch has finished animating to off.
        attachScreenshot(named: "Workspace Settings with task sounds turned off")
        attachElementScreenshot(toggle, named: "Task sounds toggle turned off")
        toggle.click()
        XCTAssertTrue(waitUntil({ storedSounds() == true }, timeout: 10), "The visible toggle should turn sounds back on.")
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 1)
        _ = try runCLI(["settings", "set-status-sounds", "off"])
        XCTAssertTrue(waitUntil({ (toggle.value as? NSNumber)?.intValue == 0 }, timeout: 5), "The open toggle should follow a change made through the CLI.")
        _ = try runCLI(["settings", "set-status-sounds", "on"])
        XCTAssertTrue(waitUntil({ (toggle.value as? NSNumber)?.intValue == 1 }, timeout: 5))
        closeSettings()

        try createTaskFixture(title: "Audible status sound", roots: [fixture.primary.path])
        let audibleID = try taskID(named: "Audible status sound")
        openTask(named: "Audible status sound")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Audible status sound")
        XCTAssertEqual(try sounds(audibleID, "task.status_sound.played"), ["Ping", "Glass"], "Turning sounds back on restores them.")
        XCTAssertEqual(try sounds(audibleID, "task.status_sound.muted"), [])
        XCTAssertEqual(
            try diagnosticEvents().filter { $0["event"] as? String == "task.status_sound.played" && $0["taskID"] as? String == audibleID }
                .compactMap { $0["environmentMuted"] as? String },
            ["true", "true"],
            "PLAYHOUSE_MUTE_SOUNDS=1 should reach the process that plays the sounds, so they play at volume 0."
        )
    }
    // case-contract: test_settings_system_prompts_customize_and_reset | `settings prompts` lists the five prompts Playhouse sends on its own, in order pr-description, green, merge-conflicts, task-title and prompt-suggestion, each with its title, when it is used, its default text and its current text, all at their defaults. `settings set-prompt` saves a changed prompt from --text or from a --file (trimmed), which is reported as custom and persists across fresh reads; text equal to the default is stored as no change; blank text, text over 8,000 characters and an unknown prompt are invalid_argument and leave the stored prompt alone, and resetting an unknown prompt is invalid_argument too. A changed task title prompt is what the next title generation sends to the task's provider, followed by the task's request, and `settings reset-prompt` returns a prompt to its default, which the next title generation sends again. In the visible UI, Workspace Settings opens on General, whose grouped rows put a row's label at its leading inset and its control at its trailing one (the Theme label before the appearance picker, a toggle's label on one line before its switch), with a System Prompts tab beside General in one row of tabs; each tab's form scrolls inside the height its host gives it, the 420-point Settings window on macOS and the whole page below the tab row on Linux; choosing System Prompts shows, in place of General's form, each prompt in an editor with a Default status; editing the task title prompt and clicking Save stores it where the bridge reads it and shows Custom, a prompt changed through the CLI shows in the open tab, and Reset to Default returns a prompt to its default.
    func test_settings_system_prompts_customize_and_reset() throws {
        let executable = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = executable.path
        launchApp(defaultParent: fixture.parent.path)
        func prompts() throws -> [[String: Any]] {
            try XCTUnwrap((try runCLI(["settings", "prompts"])["result"] as? [String: Any])?["prompts"] as? [[String: Any]])
        }
        func prompt(_ id: String) throws -> [String: Any] {
            try XCTUnwrap(try prompts().first { $0["id"] as? String == id })
        }
        let ids = try prompts().compactMap { $0["id"] as? String }
        XCTAssertEqual(ids, ["pr-description", "green", "merge-conflicts", "task-title", "prompt-suggestion"])
        let defaults = Dictionary(uniqueKeysWithValues: try prompts().compactMap { item in
            (item["id"] as? String).flatMap { id in (item["defaultText"] as? String).map { (id, $0) } }
        })
        let defaultTitle = try XCTUnwrap(defaults["task-title"])

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settingsWindow.waitToExist(timeout: 10), "Workspace Settings did not open.")
        let promptsTab = settingsWindow.toolbars.buttons["System Prompts"]
        XCTAssertTrue(promptsTab.waitToExist(timeout: 5), "Settings should have a System Prompts tab.")
        let generalTab = settingsWindow.toolbars.buttons["General"]
        XCTAssertTrue(generalTab.exists, "The System Prompts tab sits beside General.")
        XCTAssertEqual(promptsTab.frame.midY, generalTab.frame.midY, accuracy: 2, "The tabs share one row.")
        XCTAssertGreaterThanOrEqual(promptsTab.frame.minX, generalTab.frame.maxX, "System Prompts comes after General in the row.")
        func control(_ identifier: String) -> XCUIElement {
            settingsWindow.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        XCTAssertTrue(control("workspace-settings-general-form").waitToExist(timeout: 5), "Settings opens on General.")
        // General's rows are grouped form rows: a row's label at its leading inset and its control
        // at its trailing one, so the Theme label leads the appearance picker's row and a toggle's
        // label runs on one line to its switch.
        let generalForm = control("workspace-settings-general-form").frame
        // Each tab's form scrolls inside the 420-point Settings window, which keeps its height.
        XCTAssertEqual(generalForm.height, 420, accuracy: 2, "General's form fills the 420-point Settings window: \(generalForm)")
        let picker = control("appearance-picker").frame
        let themeLabel = settingsWindow.staticTexts["Theme"].frame
        XCTAssertEqual(themeLabel.midY, picker.midY, accuracy: 4, "The Theme label shares the picker's row.")
        XCTAssertLessThanOrEqual(themeLabel.maxX, picker.minX, "The Theme label leads the picker.")
        XCTAssertLessThanOrEqual(themeLabel.minX - generalForm.minX, 40, "The Theme label sits at the row's leading inset.")
        XCTAssertLessThanOrEqual(generalForm.maxX - picker.maxX, 40, "The picker sits at the row's trailing edge.")
        let soundsToggle = control("status-sounds-toggle").frame
        let soundsLabel = settingsWindow.staticTexts["Play a sound when a task needs attention"].frame
        XCTAssertLessThanOrEqual(generalForm.maxX - soundsToggle.maxX, 40, "The switch sits at the row's trailing edge.")
        XCTAssertLessThanOrEqual(soundsLabel.minX - generalForm.minX, 40, "The toggle's label starts at the row's leading inset.")
        XCTAssertEqual(soundsLabel.midY, soundsToggle.midY, accuracy: 4, "The toggle's label shares its switch's row.")
        XCTAssertLessThanOrEqual(soundsLabel.height, 24, "The toggle's label runs on one line.")
        attachScreenshot(named: "General tab with grouped rows")
        promptsTab.click()
        XCTAssertTrue(control("workspace-settings-system-prompts-form").waitToExist(timeout: 5), "The System Prompts tab shows its form.")
        XCTAssertTrue(control("workspace-settings-general-form").waitForNonExistence(timeout: 5), "The System Prompts form takes General's place.")
        let promptsForm = control("workspace-settings-system-prompts-form").frame
        XCTAssertEqual(promptsForm.height, 420, accuracy: 2, "The System Prompts form fills the 420-point Settings window: \(promptsForm)")
        func editorText(_ id: String) -> String { control("system-prompt-editor-\(id)").value as? String ?? "" }
        /// Scrolls the tab's form until `element` is on screen. The wheel turns at the form's
        /// left margin, outside the prompt editors, which scroll on their own.
        @discardableResult func reveal(_ element: XCUIElement) -> XCUIElement {
            XCTAssertTrue(element.waitToExist(timeout: 5), "\(element) should exist before scrolling to it.")
            let margin = settingsWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.6))
            for _ in 0..<20 {
                guard !element.isHittable else { break }
                margin.scroll(byDeltaX: 0, deltaY: element.frame.midY > settingsWindow.frame.midY ? -200 : 200)
            }
            XCTAssertTrue(element.isHittable, "\(element) should be on screen after scrolling the System Prompts tab.")
            return element
        }
        func status(_ id: String) -> String { accessibleLabelOrValue(of: control("system-prompt-status-\(id)")) }
        for id in ids {
            XCTAssertTrue(control("system-prompt-editor-\(id)").waitToExist(timeout: 5), "The tab shows the \(id) prompt.")
            XCTAssertEqual(editorText(id), defaults[id], "The \(id) editor shows its default.")
            XCTAssertEqual(status(id), "Default")
        }
        attachScreenshot(named: "System Prompts tab with every prompt at its default")

        // Editing the task title prompt and saving it stores it where the bridge reads it.
        let customTitle = "Write a concise task title of at most 8 words, in the imperative mood, for this request. Return only the title:"
        let titleEditor = control("system-prompt-editor-task-title")
        reveal(titleEditor).click()
        titleEditor.typeKey("a", modifierFlags: .command)
        titleEditor.typeText(customTitle)
        let saveTitle = control("system-prompt-save-task-title")
        XCTAssertTrue(saveTitle.isEnabled, "An edited prompt can be saved.")
        reveal(saveTitle).click()
        XCTAssertTrue(waitUntil({ (try? prompt("task-title"))?["text"] as? String == customTitle }, timeout: 10),
                      "Saving should store the prompt through the settings the CLI reads.")
        XCTAssertEqual(try prompt("task-title")["custom"] as? Bool, true)
        XCTAssertTrue(waitUntil({ status("task-title") == "Custom" }, timeout: 5), "A saved change shows Custom.")
        XCTAssertFalse(saveTitle.isEnabled, "Nothing is left to save.")
        attachElementScreenshot(titleEditor, named: "Task title prompt edited in the System Prompts tab")

        // A blank prompt is refused, and the saved one stays.
        reveal(titleEditor).click()
        titleEditor.typeKey("a", modifierFlags: .command)
        titleEditor.typeKey(.delete, modifierFlags: [])
        reveal(saveTitle).click()
        let saveError = app.sheets.firstMatch
        XCTAssertTrue(saveError.waitToExist(timeout: 5), "A blank prompt should be refused with an alert.")
        XCTAssertTrue(saveError.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Couldn't save system prompt")).firstMatch.exists)
        attachElementScreenshot(saveError, named: "A blank system prompt is refused")
        saveError.buttons["OK"].click()
        XCTAssertEqual(try prompt("task-title")["text"] as? String, customTitle, "A refused prompt leaves the saved one alone.")
        reveal(titleEditor).click()
        titleEditor.typeText(customTitle)

        // The saved prompt is what title generation sends, followed by the request.
        try createTaskFixture(title: "System prompt title", roots: [fixture.primary.path])
        let taskID = try taskID(named: "System prompt title")
        func generatedTitlePrompt(_ request: String) throws -> String {
            let generated = try XCTUnwrap(try runCLI(["task", "title", taskID, "--prompt", request])["result"] as? [String: Any])
            XCTAssertEqual(generated["title"] as? String, "Generated fixture title")
            // The fixture logs every turn/start, helper turns such as title generation included.
            let texts = ((try? String(contentsOf: URL(fileURLWithPath: executable.path + ".turn-starts"), encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["text"] as? String }
            return try XCTUnwrap(texts.last { $0.hasPrefix("Write a concise task title") })
        }
        XCTAssertEqual(try generatedTitlePrompt("Fix the flaky login test"), "\(customTitle)\n\nFix the flaky login test",
                       "Title generation sends the changed prompt, then the task's request.")

        // A prompt changed through the CLI shows in the open tab.
        let changelog = "Write the pull request description as a short changelog."
        _ = try runCLI(["settings", "set-prompt", "pr-description", "--text", changelog])
        XCTAssertTrue(waitUntil({ editorText("pr-description") == changelog && status("pr-description") == "Custom" }, timeout: 5),
                      "The open tab follows a change made through the CLI.")
        reveal(control("system-prompt-status-pr-description"))
        attachScreenshot(named: "System Prompts tab showing two changed prompts")

        // Reset to Default returns each prompt to its default.
        for id in ["pr-description", "task-title"] {
            reveal(control("system-prompt-reset-\(id)")).click()
            XCTAssertTrue(waitUntil({ (try? prompt(id))?["custom"] as? Bool == false }, timeout: 5), "Reset to Default clears the \(id) change.")
            XCTAssertTrue(waitUntil({ editorText(id) == defaults[id] && status(id) == "Default" }, timeout: 5))
        }
        XCTAssertEqual(try generatedTitlePrompt("Add dark mode"), "\(defaultTitle)\n\nAdd dark mode", "A reset prompt sends the default again.")
        assertCLIError(try runCLI(["settings", "set-prompt", "unknown", "--text", "Anything"], expectedStatus: 2), code: "invalid_argument")
        attachScreenshot(named: "System Prompts tab after Reset to Default")
        app.typeKey("w", modifierFlags: .command)
    }
    // case-contract: test_plugin_renderer_commits_minimal_ops_and_runs_handlers | The Plugins menu opens the Plugin Catalog, whose sidebar lists every atom (Stack, Text, Markdown, Icon, Image, Label, Button, Link, Spinner, Spacer, PillPicker, Card, Disclosure, Panel, Meter, Scroll, Divider, ChoiceBar, Toggle, TextField, Segmented, Menu, PressArea, Overlay, Editor, Popover, StepSlider, Modal, Page, SidePanel, ResizeHandle, DatePicker) and the Task Item, Agents Info, Token Stats, Skills Page, Repository Chips, Composer and Done Archive examples; each atom page renders its JavaScript page through the React renderer into native SwiftUI with no plugin error and lists the atom's props. Clicking a Button atom runs its JavaScript onPress handler, whose state change commits a single text op on that Text's string node, and clicking a Disclosure's title runs its onToggle handler, which collapses it (its children hide while staying in the tree: one commit updating only the Disclosure's props and the state readout) and expands it again, and clicking a ChoiceBar's option runs its onChange handler with that option's value, which selects it (one commit updating only the ChoiceBar's props and the readout), while clicking the option already selected commits nothing, and the Scroll page's scroll view shrinks to its four rows, then, once added rows pass its 120-point maxHeight, stays 120 points tall and scrolls to reach the last row. On the Skills page's controls' pages, clicking the Toggle runs its onToggle handler, which flips it (one commit updating only the Toggle's props and the readout), typing in the TextField runs onChange with the new text, Return in it runs onSubmit and an arrow key runs onArrow with its direction, choosing a Segmented segment runs onChange with its value, choosing a Menu item runs onMenu with that item's id, and the PressArea tells a click (onPress) from a press and hold (onLongPress). On the Overlay page, the badge drawn over the chip's top trailing corner leaves the chip its own size and runs its own onPress. `plugin render` runs a plugin headlessly through the same runtime and node tree: the first render is one commit, each event sent by testID runs its handler and commits only the ops for the nodes that changed (a toggled label is one text op on one node), an interval advanced with --advance updates only its own node, and every bundled catalog page renders without errors. An unknown atom, an unknown or mistyped prop, a missing required prop, an event the atom doesn't raise, a child the atom can't hold, a string outside a Text or Markdown, or a handler that throws is reported in errors with exit 1 (a mistyped or missing prop, decoded straight from the plugin's values, names its path and what is wrong, such as size: expected a number, found a string or options.0.label: missing), and an event for a missing testID, an event the atom has no handler for, or an unknown catalog page is refused as invalid_argument. Commits, the plugin's props and event values cross between JavaScript and Swift as JavaScript values with JSON.stringify's rules: props keep their types and nesting, NaN becomes null, a Date becomes its ISO string, undefined, function and inherited fields are left out of nested values, toJSON is called once per value (one that returns itself gives an empty object), an event value arrives as a string, and a circular prop or an op whose node id is out of range is reported in errors. The Button page also shows a link-style Button and a large one (taller than a regular Button), each running onPress, the Menu page's disabled Run Now item is shown but can't be chosen and its Edit… item shows its pencil icon before its title, and its text pull-down (Codex, with its chevron, as the composer's provider picker) opens its items and runs onMenu with the chosen id (Chosen: claude); its chevron follows the title, which, with no tint set, is drawn in the label color; the prominent Button's bezel (in the system accent, as the Catalog sets no tint), the on Toggle's track, the chosen Segmented segment and the chosen radio button draw in the accent color, while a bordered Button, the switched-off Toggle and a segment not chosen don't, and the Icon page draws the app logo asset in its own colors (original) in a 50-point frame with its accessibility label, and its gallery shows every Playhouse icon once, in order and labelled with its SF Symbol name, each at that symbol's frame and ink box (archivebox at 15 points takes an 18 by 16 frame and draws 15 by 14 points of ink, an outline in the text color rather than a filled silhouette) and drawn by a glyph the app bundles for Linux, whose shapes paint only in GTK's symbolic foreground, among them the built-in plugins' plusminus, arrow.triangle.pull and gauge.with.dots.needle.33percent, and an SF Symbol outside that set (textformat.123) reaches the Icon atom by its name, which macOS draws and Linux draws as the puzzlepiece.extension glyph at that symbol's frame rather than nothing; a mistyped original or Menu item disabled is reported with its path. The Scroll page's lazy paged list raises onEndReached each time its end scrolls into view: it starts at 1 pages loaded, and scrolling to its end appends a page and then, scrolled to the new end, another (2, then 3 pages loaded); in `plugin render` each onEndReached is one commit that adds the page's rows and changes the readout. The TextField page's plain field (style plain) draws no border on its rounded Stack, so it is shorter than the rounded field, and typing in it runs its onChange. On the Editor page, Return in the editor runs onSubmit with the typed text (Last: submit hi) and Command-Return runs onSteerSubmit (Last: steer), and on the PillPicker page choosing the PR option runs onChange with its value (Selected: pr).
    func test_plugin_renderer_commits_minimal_ops_and_runs_handlers() throws {
        executionTimeAllowance = 1200 // It opens every Catalog page before exercising the individual controls.
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        XCTAssertTrue(element("plugin-catalog-atom-Stack").waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog opens the catalog.")
        XCTAssertTrue(element("plugin-catalog-task-item").exists, "The sidebar lists the Task Item example.")
        XCTAssertTrue(element("plugin-catalog-agents-info").exists, "The sidebar lists the Agents Info example.")
        XCTAssertTrue(element("plugin-catalog-token-stats").exists, "The sidebar lists the Token Stats example.")
        XCTAssertTrue(element("plugin-catalog-skills-page").exists, "The sidebar lists the Skills Page example.")
        XCTAssertTrue(element("plugin-catalog-repository-chips").exists, "The sidebar lists the Repository Chips example.")
        XCTAssertTrue(element("plugin-catalog-composer").exists, "The sidebar lists the Composer example.")
        XCTAssertTrue(element("plugin-catalog-done-archive").exists, "The sidebar lists the Done Archive example.")

        let rendered = try XCTUnwrap(try runCLI(["plugin", "render", "--page", "Stack"])["result"] as? [String: Any])
        let atoms = try XCTUnwrap(rendered["atoms"] as? [String])
        XCTAssertEqual(atoms, ["Stack", "Text", "Markdown", "Icon", "Image", "Label", "Button", "Link", "Spinner", "Spacer", "PillPicker", "Card", "Disclosure", "Panel", "Meter",
                               "Scroll", "Divider", "ChoiceBar", "Toggle", "TextField", "Segmented", "Menu", "PressArea", "Overlay", "Editor", "Popover", "StepSlider",
                               "Modal", "Page", "SidePanel", "ResizeHandle", "DatePicker"])
        try assertPluginValuesCrossWithJSONRules()
        for atom in atoms {
            let row = catalogSidebarRow("plugin-catalog-atom-\(atom)")
            XCTAssertTrue(row.waitToExist(timeout: 10), "The sidebar lists the \(atom) atom.")
            row.click()
            let title = element("plugin-catalog-title")
            XCTAssertTrue(waitUntil({ title.exists && self.pluginText(title) == atom }, timeout: 10), "Selecting \(atom) shows its page.")
            let surface = element("plugin-catalog-surface")
            XCTAssertTrue(surface.waitToExist(timeout: 10), "The \(atom) page renders its JavaScript page.")
            let commit = element("plugin-last-commit")
            XCTAssertTrue(commit.waitToExist(timeout: 10), "The \(atom) page committed its first render.")
            XCTAssertTrue(pluginText(commit).hasPrefix("Commit 1: initial render"), pluginText(commit))
            XCTAssertFalse(element("plugin-error").exists, "The \(atom) page renders without a plugin error.")
            XCTAssertFalse(element("plugin-node-error").exists, "Every node on the \(atom) page has a registered atom.")
            XCTAssertFalse(pluginText(element("plugin-catalog-props")).isEmpty, "The \(atom) page lists its props.")
            attachScreenshot(named: "Plugin Catalog — \(atom)")
        }

        catalogSidebarRow("plugin-catalog-atom-Text").click()
        XCTAssertTrue(element("text-title").waitToExist(timeout: 10), "Text atoms render natively from the JavaScript page.")
        XCTAssertEqual(pluginText(element("text-title")), "Title: 13 semibold, tracking 0.35")

        catalogSidebarRow("plugin-catalog-atom-Button").click()
        let pressCount = element("button-press-count")
        XCTAssertTrue(pressCount.waitToExist(timeout: 10))
        XCTAssertEqual(pluginText(pressCount), "Pressed 0 times")
        element("button-plain").click()
        XCTAssertTrue(waitUntil({ self.pluginText(pressCount) == "Pressed 1 times" }, timeout: 5), "The tap ran the JavaScript onPress handler.")
        let commit = element("plugin-last-commit")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: text → node ") }, timeout: 5),
                      "The press committed one text op on one node: \(pluginText(commit))")
        attachScreenshot(named: "Button atom after one press")
        element("button-disabled").click()
        XCTAssertFalse(waitUntil({ self.pluginText(pressCount) != "Pressed 1 times" }, timeout: 2), "A disabled Button doesn't call its handler.")
        XCTAssertTrue(pluginText(commit).hasPrefix("Commit 2: "), "No commit followed the disabled tap: \(pluginText(commit))")
        let linkStyled = element("button-link")
        let large = element("button-large")
        XCTAssertTrue(linkStyled.exists && large.exists, "The Button page shows a link-style and a large button.")
        XCTAssertGreaterThan(large.frame.height, element("button-automatic").frame.height, "A large Button is taller than a regular one.")
        // The prominent bezel takes the window's accent color; a bordered one stays gray.
        XCTAssertGreaterThan(accentShare(of: element("button-prominent")), 0.4, "The prominent Button's bezel is the accent color.")
        XCTAssertGreaterThanOrEqual(accentMean(of: element("button-prominent"))?[2] ?? 0, 235, "With no tint, the Catalog draws it in the system accent.")
        XCTAssertLessThan(accentShare(of: element("button-bordered")), 0.05, "A bordered Button's bezel isn't tinted.")
        large.hover()
        attachScreenshot(named: "Button atom hovered bordered control")
        linkStyled.click()
        XCTAssertTrue(waitUntil({ self.pluginText(pressCount) == "Pressed 2 times" }, timeout: 5), "The link-style Button runs its onPress.")
        large.click()
        XCTAssertTrue(waitUntil({ self.pluginText(pressCount) == "Pressed 3 times" }, timeout: 5), "The large Button runs its onPress.")
        attachScreenshot(named: "Button atom link style and large control size")

        catalogSidebarRow("plugin-catalog-atom-Icon").click()
        let logo = element("icon-asset-original")
        XCTAssertTrue(logo.waitToExist(timeout: 10), "The Icon page draws the app logo in its own colors.")
        // The logo keeps its aspect ratio inside its 50-point frame, the board header's size.
        XCTAssertEqual(max(logo.frame.width, logo.frame.height), 50, accuracy: 1)
        XCTAssertEqual(logo.label, "Playhouse logo")
        // The logo's own teal, purple and orange, which a template (single-tint) image can't show. Only its opaque
        // spots are sampled: the catalog is light, and the board header's check assumes the dark board behind it.
        let logoImage = logo.screenshot().image
        assertPixel(logoImage, normalizedX: 0.20, normalizedY: 0.44, rgb: (0, 153, 187), accuracy: 30)
        assertPixel(logoImage, normalizedX: 0.78, normalizedY: 0.44, rgb: (103, 60, 237), accuracy: 30)
        assertPixel(logoImage, normalizedX: 0.50, normalizedY: 0.64, rgb: (248, 157, 33), accuracy: 30)
        assertPixel(logoImage, normalizedX: 0.20, normalizedY: 0.80, rgb: (0, 153, 187), accuracy: 30)
        assertPixel(logoImage, normalizedX: 0.78, normalizedY: 0.82, rgb: (103, 60, 237), accuracy: 30)
        attachScreenshot(named: "Icon atom with an original-color asset")
        // The gallery shows every PHIcon once, each labelled with its SF Symbol name, at the symbol's frame.
        let gallery = element("icon-gallery")
        XCTAssertTrue(gallery.waitToExist(timeout: 10), "The Icon page shows its gallery of every Playhouse icon.")
        // One accessibility snapshot and one screenshot of the gallery: querying 103 elements one by one
        // takes most of a minute.
        func images(_ node: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
            (node.elementType == .image ? [node] : []) + node.children.flatMap(images)
        }
        let galleryIcons = images(try gallery.snapshot()).map { (label: $0.label, frame: $0.frame) }
        let galleryLabels = galleryIcons.map(\.label)
        XCTAssertEqual(galleryIcons.count, 103, "The gallery shows each of PHIcon's 103 icons.")
        XCTAssertEqual(Set(galleryLabels).count, 103, "The gallery shows each icon once.")
        for name in ["archivebox", "tray", "bubble.left.and.bubble.right", "arrow.up", "arrow.triangle.branch", "sparkle", "lightbulb.max", "person.2", "pause"] {
            XCTAssertTrue(galleryLabels.contains(name), "The gallery labels the \(name) icon with its name.")
        }
        attachScreenshot(named: "Icon gallery with every Playhouse icon", around: [gallery])
        let galleryImage = try XCTUnwrap(elementBitmap(gallery), "The gallery has a screenshot.")
        // The ink, which both platforms draw at the SF Symbol's size (the accessibility frame of an
        // SF Symbol is its alignment rect, not its layout frame, so the frame itself is checked by the CLI).
        let archivebox = try XCTUnwrap(galleryIcons.first { $0.label == "archivebox" })
        let archiveboxInk = inkSize(of: archivebox.frame, in: galleryImage, at: gallery.frame.origin)
        XCTAssertEqual(archiveboxInk.width, 15, accuracy: 1.5, "archivebox at 15 points draws 15 points of ink across.")
        XCTAssertEqual(archiveboxInk.height, 14, accuracy: 1.5, "archivebox at 15 points draws 14 points of ink down.")
        let archiveboxCoverage = inkCoverage(of: archivebox.frame, in: galleryImage, at: gallery.frame.origin)
        XCTAssertLessThan(archiveboxCoverage, 0.6, "archivebox draws its outline in the text color, not a filled silhouette: \(archiveboxCoverage) of its ink box is inked.")
        let blank = galleryIcons.filter { inkSize(of: $0.frame, in: galleryImage, at: gallery.frame.origin, margin: 0).width < 1 }.map(\.label)
        XCTAssertEqual(blank, [], "Every gallery icon draws its glyph.")
        for name in ["plusminus", "arrow.triangle.pull", "gauge.with.dots.needle.33percent"] {
            XCTAssertTrue(galleryLabels.contains(name), "The gallery shows the built-in plugins' \(name) icon.")
        }
        // A plugin's SF Symbol outside the Playhouse set: macOS draws the symbol itself.
        let substituteExample = element("icon-substitute-example")
        XCTAssertTrue(substituteExample.waitToExist(timeout: 5), "The Icon page shows an icon outside the set.")
        let substitute = element("icon-substitute")
        let substituteImage = try XCTUnwrap(elementBitmap(substituteExample), "The example has a screenshot.")
        let substituteInk = inkSize(of: substitute.frame, in: substituteImage, at: substituteExample.frame.origin, margin: 0)
        XCTAssertGreaterThanOrEqual(substituteInk.width, 8, "macOS draws textformat.123 by its name: \(substituteInk)")
        attachScreenshot(named: "Icon outside the Playhouse set", around: [substituteExample])

        catalogSidebarRow("plugin-catalog-atom-Disclosure").click()
        let disclosureToggle = element("disclosure-toggle")
        XCTAssertTrue(disclosureToggle.waitToExist(timeout: 10))
        XCTAssertEqual(disclosureToggle.value as? String, "Expanded")
        XCTAssertTrue(element("disclosure-first").exists, "An expanded Disclosure shows its children.")
        disclosureToggle.click()
        XCTAssertTrue(waitUntil({ !self.element("disclosure-first").exists }, timeout: 5), "Clicking the title ran onToggle, which collapsed it.")
        XCTAssertEqual(disclosureToggle.value as? String, "Collapsed")
        XCTAssertEqual(pluginText(element("disclosure-state")), "Collapsed")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: update, text → nodes ") }, timeout: 5),
                      "Collapsing changed only the Disclosure's props and the readout: \(pluginText(commit))")
        attachScreenshot(named: "Disclosure atom collapsed")
        disclosureToggle.click()
        XCTAssertTrue(element("disclosure-first").waitToExist(timeout: 5), "Expanding brings the children back.")
        XCTAssertEqual(disclosureToggle.value as? String, "Expanded")

        catalogSidebarRow("plugin-catalog-atom-ChoiceBar").click()
        let overviewChoice = element("choice-overview"), wastersChoice = element("choice-wasters")
        XCTAssertTrue(wastersChoice.waitToExist(timeout: 10))
        XCTAssertTrue(overviewChoice.isSelected, "The selected option carries the selected trait.")
        XCTAssertFalse(wastersChoice.isSelected)
        wastersChoice.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("choice-selected")) == "Selected: wasters" }, timeout: 5), "Clicking an option ran onChange with its value.")
        XCTAssertTrue(waitUntil({ wastersChoice.isSelected && !overviewChoice.isSelected }, timeout: 5), "The chosen option is now the selected one.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: update, text → nodes ") }, timeout: 5),
                      "Choosing changed only the ChoiceBar's props and the readout: \(pluginText(commit))")
        attachScreenshot(named: "ChoiceBar atom after choosing Wasters")
        wastersChoice.click()
        XCTAssertFalse(waitUntil({ !self.pluginText(commit).hasPrefix("Commit 2: ") }, timeout: 2), "Clicking the selected option commits nothing: \(pluginText(commit))")

        catalogSidebarRow("plugin-catalog-atom-Scroll").click()
        let scroll = element("scroll-demo")
        XCTAssertTrue(scroll.waitToExist(timeout: 10))
        XCTAssertTrue(element("scroll-row-4").waitToExist(timeout: 5))
        XCTAssertLessThan(scroll.frame.height, 119, "Four rows fit, so the Scroll shrinks to them.")
        element("scroll-add").click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("scroll-count")) == "8 rows" }, timeout: 5))
        let lastRow = element("scroll-row-8")
        XCTAssertTrue(lastRow.waitToExist(timeout: 5))
        XCTAssertTrue(waitUntil({ abs(scroll.frame.height - 120) <= 1 }, timeout: 5), "Past its maxHeight the Scroll stays 120 points tall: \(scroll.frame.height)")
        // A row clipped by a scroll view still reports itself hittable, so its frame says where it is.
        XCTAssertGreaterThan(lastRow.frame.maxY, scroll.frame.maxY + 1, "The last row starts below the Scroll's visible area.")
        for _ in 0..<10 {
            guard lastRow.frame.maxY > scroll.frame.maxY + 1 else { break }
            scroll.scroll(byDeltaX: 0, deltaY: -60)
        }
        XCTAssertLessThanOrEqual(lastRow.frame.maxY, scroll.frame.maxY + 1, "Scrolling inside the Scroll brings its last row into view.")
        attachScreenshot(named: "Scroll atom capped at 120 points and scrolled to its last row")
        // A lazy Scroll raises onEndReached each time its end scrolls into view.
        let paged = element("scroll-paged")
        let pages = element("scroll-pages")
        XCTAssertTrue(paged.waitToExist(timeout: 5))
        XCTAssertEqual(pluginText(pages), "1 pages loaded", "The paged list's end starts out of view.")
        for expected in ["2 pages loaded", "3 pages loaded"] {
            for _ in 0..<40 {
                guard pluginText(pages) != expected else { break }
                paged.scroll(byDeltaX: 0, deltaY: -200)
            }
            XCTAssertTrue(waitUntil({ self.pluginText(pages) == expected }, timeout: 5), "Scrolling to the end loads the next page: \(pluginText(pages))")
        }
        // The list is lazy, so the third page's last row is built only once it scrolls near.
        let pagedLastRow = element("scroll-paged-row-60")
        for _ in 0..<20 {
            guard !pagedLastRow.exists else { break }
            paged.scroll(byDeltaX: 0, deltaY: -200)
        }
        XCTAssertTrue(pagedLastRow.exists, "The third page's rows are in the list.")
        attachScreenshot(named: "Lazy Scroll appended two pages as its end scrolled into view")

        // The Skills page's controls.
        catalogSidebarRow("plugin-catalog-atom-Toggle").click()
        let toggle = element("toggle-demo")
        XCTAssertTrue(toggle.waitToExist(timeout: 10))
        XCTAssertTrue(isOn(toggle), "The Toggle page's switch starts on.")
        XCTAssertGreaterThan(accentShare(of: toggle), 0.25, "An on switch's track is the accent color.")
        toggle.click()
        XCTAssertTrue(waitUntil({ !self.isOn(toggle) && self.pluginText(self.element("toggle-state")) == "Off" }, timeout: 5), "onToggle flipped the switch off.")
        XCTAssertTrue(waitUntil({ self.accentShare(of: toggle) < 0.05 }, timeout: 5), "An off switch's track is gray.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: update, text → nodes ") }, timeout: 5),
                      "Toggling updated only the Toggle's props and the readout: \(pluginText(commit))")
        attachScreenshot(named: "Toggle atom switched off")

        catalogSidebarRow("plugin-catalog-atom-TextField").click()
        let field = element("text-field-demo")
        XCTAssertTrue(field.waitToExist(timeout: 10))
        field.click()
        field.typeText("release")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-value")) == "Text: release" }, timeout: 5), "onChange received the typed text.")
        let plainField = element("text-field-plain")
        XCTAssertTrue(plainField.waitToExist(timeout: 5))
        XCTAssertLessThan(plainField.frame.height, field.frame.height - 1, "The plain field draws no border, so it is shorter than the rounded one.")
        XCTAssertTrue(element("text-field-plain-box").frame.contains(plainField.frame), "The plain field sits inside its rounded Stack.")
        plainField.click()
        plainField.typeText("quiet")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-plain-value")) == "Plain: quiet" }, timeout: 5), "Typing in the plain field runs its onChange.")
        field.click()
        field.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-key")) == "Key: down" }, timeout: 5), "Down ran onArrow with its direction.")
        field.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-key")) == "Key: up" }, timeout: 5), "Up ran onArrow with its direction.")
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-key")) == "Key: return" }, timeout: 5), "Return ran onSubmit.")
        XCTAssertEqual(field.value as? String, "release", "The handled keys leave the text alone.")
        attachScreenshot(named: "TextField atom after typing")
        element("text-field-clear").click()
        XCTAssertTrue(waitUntil({ (field.value as? String ?? "") == "" && self.pluginText(self.element("text-field-value")) == "Text: " }, timeout: 5),
                      "The field shows the text its owner sets.")

        catalogSidebarRow("plugin-catalog-atom-Segmented").click()
        let segmented = element("segmented-demo")
        XCTAssertTrue(segmented.waitToExist(timeout: 10))
        segmented.radioButtons["Global"].click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("segmented-selected")) == "Selected: global" }, timeout: 5), "onChange received the segment's value.")
        XCTAssertTrue(waitUntil({ self.isOn(segmented.radioButtons["Global"]) }, timeout: 5))
        XCTAssertTrue(waitUntil({ self.accentShare(of: segmented.radioButtons["Global"]) > 0.4 }, timeout: 5), "The chosen segment is the accent color.")
        XCTAssertLessThan(accentShare(of: segmented.radioButtons["Repo"]), 0.05, "A segment not chosen isn't tinted.")
        // The page's radio buttons show the same choice.
        let radioGlobal = element("segmented-radio").radioButtons["Global"]
        XCTAssertTrue(waitUntil({ self.accentShare(of: radioGlobal) > 0.05 }, timeout: 5), "The chosen radio button is the accent color.")
        attachScreenshot(named: "Segmented atom on Global")

        catalogSidebarRow("plugin-catalog-atom-Menu").click()
        let menu = element("menu-demo")
        XCTAssertTrue(menu.waitToExist(timeout: 10))
        menu.click()
        let delete = app.menuItems.matching(identifier: "menu-delete").firstMatch
        XCTAssertTrue(delete.waitToExist(timeout: 5), "The Menu opens its items.")
        XCTAssertTrue(app.menuItems["Reveal in Finder"].exists)
        let disabledItem = app.menuItems.matching(identifier: "menu-disabled").firstMatch
        XCTAssertTrue(disabledItem.exists, "The Menu shows its disabled item.")
        XCTAssertFalse(disabledItem.isEnabled, "A disabled Menu item can't be chosen.")
        attachScreenshot(named: "Menu atom open with its groups")
        // The Edit… item draws its pencil in the image column before the titles, where the Reveal item,
        // which has no icon, draws nothing.
        let editItem = app.menuItems.matching(identifier: "menu-edit").firstMatch
        let revealItem = app.menuItems["Reveal in Finder"]
        let titleStart = firstInkedColumn(in: revealItem)
        XCTAssertNotNil(titleStart, "The Reveal item draws its title.")
        XCTAssertGreaterThan(inkedPixels(in: editItem, before: titleStart ?? 0), 4, "The Edit… item shows its pencil icon before its title.")
        delete.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("menu-chosen")) == "Chosen: delete" }, timeout: 5), "onMenu received the item's id.")
        // A text pull-down with its chevron, as the composer's provider picker.
        let textMenu = element("menu-text")
        XCTAssertTrue(textMenu.waitToExist(timeout: 5))
        XCTAssertNotNil(firstInkedColumn(in: textMenu), "The text pull-down draws its title.")
        XCTAssertGreaterThan(trailingInk(of: textMenu), 4, "A chevron follows the title.")
        XCTAssertLessThan(accentShare(of: textMenu), 0.05, "With no tint, the pull-down draws its title in the label color.")
        textMenu.click()
        let claude = app.menuItems.matching(identifier: "menu-text-claude").firstMatch
        XCTAssertTrue(claude.waitToExist(timeout: 5), "The text pull-down opens its items.")
        claude.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("menu-chosen")) == "Chosen: claude" }, timeout: 5), "The text pull-down's onMenu received the item's id.")
        attachScreenshot(named: "Menu atom text pull-down after choosing Claude")

        catalogSidebarRow("plugin-catalog-atom-Editor").click()
        let editorInput = app.descendants(matching: .textView).matching(identifier: "editor-input").firstMatch
        XCTAssertTrue(editorInput.waitToExist(timeout: 10), "The Editor page shows its text view.")
        editorInput.click()
        editorInput.typeText("hi")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("editor-text")) == "Text: hi" }, timeout: 5), "Typing ran onChange.")
        editorInput.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("editor-last")) == "Last: submit hi" }, timeout: 5), "Return ran onSubmit with the typed text.")
        editorInput.typeKey(.return, modifierFlags: .command)
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("editor-last")) == "Last: steer" }, timeout: 5), "Command-Return ran onSteerSubmit.")
        attachScreenshot(named: "Editor atom after Return and Command-Return")

        catalogSidebarRow("plugin-catalog-atom-PillPicker").click()
        let pill = element("pill-picker")
        XCTAssertTrue(pill.waitToExist(timeout: 10))
        XCTAssertEqual(pill.value as? String, "autopilot", "The PillPicker starts on its selected option.")
        pill.click()
        let prOption = settledPillOption(identifier: "pill-option-pr", mode: "pr")
        XCTAssertTrue(element("pill-option-merge").exists, "Clicking the PillPicker opens every option.")
        attachRegionScreenshot(["manual", "pr", "autopilot", "merge"].map { element("pill-option-\($0)") } + [element("pill-selected")],
                               named: "PillPicker atom open with every option")
        prOption.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("pill-selected")) == "Selected: pr" }, timeout: 5), "onChange received the option's value.")
        XCTAssertTrue(waitUntil({ pill.exists && pill.value as? String == "pr" && !self.element("pill-option-merge").exists }, timeout: 5),
                      "The PillPicker folds back onto PR.")
        attachRegionScreenshot([pill, element("pill-selected")], named: "PillPicker atom folded back on PR")

        catalogSidebarRow("plugin-catalog-atom-PressArea").click()
        let area = element("press-area-demo")
        XCTAssertTrue(area.waitToExist(timeout: 10))
        area.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("press-area-count")) == "Clicked 1 · held 0" }, timeout: 5), "A click runs onPress.")
        area.press(forDuration: 1.0)
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("press-area-count")) == "Clicked 1 · held 1" }, timeout: 5), "A press and hold runs onLongPress, not onPress.")
        attachScreenshot(named: "PressArea atom after a click and a press and hold")

        catalogSidebarRow("plugin-catalog-atom-Overlay").click()
        let overlaid = element("overlay-base")
        let overlayBadge = element("overlay-badge")
        XCTAssertTrue(overlaid.waitToExist(timeout: 10) && overlayBadge.waitToExist(timeout: 10))
        // The overlay's accessibility frame spans the badge too; its layout is the chip's, so the next row sits 12 points below the chip.
        XCTAssertEqual(element("overlay-count").frame.minY, overlaid.frame.maxY + 12, accuracy: 1.5, "The badge drawn over the chip leaves it its own size.")
        XCTAssertEqual(overlayBadge.frame.width, 20, accuracy: 1)
        XCTAssertEqual(overlayBadge.frame.midX, overlaid.frame.maxX + 6 - 10, accuracy: 1.5, "The badge sits on the chip's trailing edge, moved 6 points out.")
        XCTAssertEqual(overlayBadge.frame.midY, overlaid.frame.minY - 6 + 10, accuracy: 1.5, "The badge sits on the chip's top edge, moved 6 points up.")
        overlayBadge.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("overlay-count")) == "Pressed the badge 1 times" }, timeout: 5), "The badge runs its own onPress.")
        attachScreenshot(named: "Overlay atom: a badge on a chip's top trailing corner")
    }
    // case-contract: test_plugin_stack_surface_composes_panel_and_choice_bar | The Plugin Catalog's Stack page draws a surface on a Stack in both axes, while its Stacks without surface props draw nothing: a column filled accent at 0.18 with an accent border and an 8-point radius keeps its children at its top leading corner, inside its padding, when its 220-point minWidth and 90-point minHeight are larger than they are; a capsule row filled #2E7D32 with a dashed border lays its icon and text out side by side on that green; and a border-only Stack with align unset (a Stack's default, center) and fillWidth stretches across the page, draws its border and no fill with rounded corners, and keeps its text centered both ways in its 60-point minHeight. The Panel page shows each Panel beside the Stack it is shorthand for (a column Stack with group, fill primary at 0.05, radius 8 and padding 12 unless set), and each pair is the same size, including a Panel with no padding prop beside a Stack padded 12, including the accent Log in Panel and the single decorated row Stack that replaces its nested row. `plugin render` reports the surface props on those nodes with no errors and none on the plain Stacks, and a mistyped surface prop on a Stack (fill, fillOpacity, cornerRadius, capsule, strokeWidth, dash or shadow) or an unknown one (axis on a Panel) is reported in errors with exit 1, naming the prop and what is wrong. The ChoiceBar page also composes the bar from atoms, a decorated row Stack of Buttons each marked selected (the Button's selected prop) around a decorated Stack with a Text: it is the same size as the ChoiceBar atom beside it, its Overview button carries the selected trait, and clicking Wasters runs its onPress, which moves the selected trait to it (Composed: wasters) while the ChoiceBar atom stays on Overview; a mistyped selected on a Button is reported with its path.
    func test_plugin_stack_surface_composes_panel_and_choice_bar() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        let stackPage = catalogSidebarRow("plugin-catalog-atom-Stack")
        XCTAssertTrue(stackPage.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Stack atom.")
        stackPage.click()
        func rgb(_ element: XCUIElement, x: CGFloat, y: CGFloat) throws -> (Int, Int, Int) {
            let image = try XCTUnwrap(element.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: image)
            let color = try XCTUnwrap(bitmap.colorAt(x: min(image.width - 1, Int(CGFloat(image.width) * x)),
                                                     y: min(image.height - 1, Int(CGFloat(image.height) * y)))?.usingColorSpace(.deviceRGB))
            return (Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
        }
        func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int { max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) }

        let column = element("stack-surface-column"), first = element("stack-surface-column-first")
        XCTAssertTrue(column.waitToExist(timeout: 10), "The Stack page shows a column Stack with a surface.")
        XCTAssertFalse(element("plugin-error").exists, "The Stack page renders without a plugin error.")
        XCTAssertFalse(element("plugin-node-error").exists, "Every surface prop decodes.")
        XCTAssertEqual(column.frame.height, 90, accuracy: 1, "The column is its 90-point minHeight: \(column.frame)")
        XCTAssertEqual(column.frame.width, 220, accuracy: 1, "The column is its 220-point minWidth: \(column.frame)")
        XCTAssertEqual(first.frame.minY - column.frame.minY, 8, accuracy: 2, "The children stay at the top, inside the padding: \(first.frame) in \(column.frame)")
        XCTAssertEqual(first.frame.minX - column.frame.minX, 8, accuracy: 2, "The children stay at the leading edge, inside the padding: \(first.frame) in \(column.frame)")

        // A Stack without surface props draws nothing: its empty part shows the page behind it. A plain Stack's
        // accessibility frame is only its children's, so both points are read from the screen on its row: inside
        // the full-width Stack well past its text, and in the page's padding 6 points in from its straight edge.
        let plain = element("stack-fill"), page = element("plugin-catalog-surface")
        XCTAssertTrue(plain.exists && page.exists)
        let screenFrame = try XCTUnwrap(NSScreen.main?.frame)
        let screen = NSBitmapImageRep(cgImage: try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        func screenRGB(x: CGFloat, y: CGFloat) throws -> (Int, Int, Int) {
            let color = try XCTUnwrap(screen.colorAt(x: Int(x * CGFloat(screen.pixelsWide) / screenFrame.width),
                                                     y: Int(y * CGFloat(screen.pixelsHigh) / screenFrame.height))?.usingColorSpace(.deviceRGB))
            return (Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
        }
        XCTAssertLessThan(plain.frame.maxX, page.frame.maxX - 60, "The plain Stack's text ends well before the page's edge: \(plain.frame) in \(page.frame)")
        let background = try screenRGB(x: page.frame.maxX - 6, y: plain.frame.midY)
        XCTAssertLessThanOrEqual(distance(try screenRGB(x: page.frame.maxX - 30, y: plain.frame.midY), background), 4, "A plain Stack draws no background.")
        XCTAssertGreaterThan(distance(try rgb(column, x: 0.9, y: 0.85), background), 8, "The decorated column is filled.")
        XCTAssertGreaterThan(distance(try rgb(column, x: 0.5, y: 0.003), try rgb(column, x: 0.9, y: 0.85)), 20, "The column's accent border is drawn along its edge, over its fill.")
        XCTAssertLessThanOrEqual(distance(try rgb(column, x: 0, y: 0), background), 6, "The column's corner is rounded: its outermost corner pixel is the page.")

        attachScreenshot(named: "Stack atom: plain Stacks and a decorated column")
        // The last two examples can sit below the catalog's visible area; their pixels are sampled only once they are in view.
        let row = element("stack-surface-row"), rowText = element("stack-surface-row-text")
        let center = element("stack-surface-center"), centerText = element("stack-surface-center-text")
        XCTAssertTrue(row.exists && rowText.exists, "The Stack page shows a row Stack with a surface.")
        XCTAssertTrue(center.exists && centerText.exists)
        let pageScroll = app.scrollViews.containing(.any, identifier: "plugin-catalog-surface").firstMatch
        for _ in 0..<10 {
            guard center.frame.maxY > pageScroll.frame.maxY - 2 else { break }
            pageScroll.scroll(byDeltaX: 0, deltaY: -60)
        }
        XCTAssertLessThanOrEqual(center.frame.maxY, pageScroll.frame.maxY - 2, "The border-only Stack is in view: \(center.frame) in \(pageScroll.frame)")
        XCTAssertGreaterThanOrEqual(row.frame.minY, pageScroll.frame.minY + 2, "The decorated row is in view too: \(row.frame) in \(pageScroll.frame)")
        XCTAssertEqual(rowText.frame.midY, row.frame.midY, accuracy: 2, "The row lays its text out beside its icon, centered vertically.")
        XCTAssertGreaterThan(rowText.frame.minX - row.frame.minX, 20, "The icon sits before the text in the row: \(rowText.frame) in \(row.frame)")
        assertPixel(row.screenshot().image, normalizedX: 0.5, normalizedY: 0.14, rgb: (46, 125, 50), accuracy: 25)
        XCTAssertLessThanOrEqual(distance(try rgb(row, x: 0, y: 0), background), 6, "The row is a capsule: its corner is the page behind it.")
        assertPixel(row.screenshot().image, normalizedX: 0.5, normalizedY: 0.86, rgb: (46, 125, 50), accuracy: 25)

        XCTAssertEqual(center.frame.height, 60, accuracy: 1, "The border-only Stack is its 60-point minHeight.")
        XCTAssertGreaterThan(center.frame.width, column.frame.width + 40, "fillWidth stretches it across the page: \(center.frame)")
        XCTAssertEqual(centerText.frame.midX, center.frame.midX, accuracy: 2, "An unset align (center) keeps the text centered across the stretched width.")
        XCTAssertEqual(centerText.frame.midY, center.frame.midY, accuracy: 2, "An unset align (center) keeps the text centered in the minHeight.")
        XCTAssertGreaterThan(distance(try rgb(center, x: 0.5, y: 0.01), background), 40, "strokeWidth alone draws a primary border along the edge.")
        XCTAssertLessThanOrEqual(distance(try rgb(center, x: 0.1, y: 0.5), background), 4, "A border alone draws no fill.")
        XCTAssertLessThanOrEqual(distance(try rgb(center, x: 0, y: 0), background), 6, "The border-only Stack's corners are rounded.")
        attachScreenshot(named: "Stack atom: decorated column, capsule row and border-only Stack")
        attachElementScreenshot(row, named: "Stack atom: dashed capsule")
        attachElementScreenshot(center, named: "Stack atom: inset solid border")

        catalogSidebarRow("plugin-catalog-atom-Panel").click()
        let panelDefault = element("panel-default")
        XCTAssertTrue(panelDefault.waitToExist(timeout: 10), "The Panel page shows its Panels.")
        XCTAssertFalse(element("plugin-error").exists, "The Panel page renders without a plugin error.")
        for name in ["panel-padded", "panel-default", "panel-accent", "panel-capsule"] {
            let panel = element(name), stack = element("\(name)-stack")
            XCTAssertTrue(panel.waitToExist(timeout: 5) && stack.waitToExist(timeout: 5), "\(name) sits beside the Stack it stands for.")
            XCTAssertEqual(panel.frame.width, stack.frame.width, accuracy: 0.5, "\(name) is as wide as its Stack.")
            XCTAssertEqual(panel.frame.height, stack.frame.height, accuracy: 0.5, "\(name) is as tall as its Stack.")
            XCTAssertLessThanOrEqual(distance(try rgb(panel, x: 0.97, y: 0.5), try rgb(stack, x: 0.97, y: 0.5)), 3, "\(name) draws the same surface as its Stack.")
        }
        attachScreenshot(named: "Panel atom beside the Stacks it is shorthand for")

        catalogSidebarRow("plugin-catalog-atom-ChoiceBar").click()
        let atomBar = element("choice-bar"), composedBar = element("choice-bar-composed")
        XCTAssertTrue(atomBar.waitToExist(timeout: 10) && composedBar.waitToExist(timeout: 10), "The ChoiceBar page shows the atom and the bar composed from atoms.")
        XCTAssertEqual(composedBar.frame.width, atomBar.frame.width, accuracy: 1, "The composed bar is as wide as the ChoiceBar atom.")
        XCTAssertEqual(composedBar.frame.height, atomBar.frame.height, accuracy: 1, "The composed bar is as tall as the ChoiceBar atom.")
        let composedOverview = element("choice-composed-overview"), composedWasters = element("choice-composed-wasters")
        XCTAssertTrue(composedOverview.isSelected, "A Button marked selected carries the selected trait.")
        XCTAssertFalse(composedWasters.isSelected)
        composedWasters.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("choice-composed-selected")) == "Composed: wasters" }, timeout: 5), "Clicking Wasters ran its onPress.")
        XCTAssertTrue(waitUntil({ composedWasters.isSelected && !composedOverview.isSelected }, timeout: 5), "The selected trait moved to Wasters.")
        XCTAssertTrue(element("choice-overview").isSelected, "The ChoiceBar atom stays on Overview.")
        attachScreenshot(named: "ChoiceBar atom beside the bar composed from Stack and Button atoms")

        for (source, message) in [
            (#"Playhouse.render(h(Stack, { fill: 3 }));"#, "<Stack> has an invalid prop: fill: expected a string, found 3"),
            (#"Playhouse.render(h(Stack, { axis: "h", fillOpacity: "high" }));"#, "<Stack> has an invalid prop: fillOpacity: expected a number, found a string"),
            (#"Playhouse.render(h(Stack, { cornerRadius: true }));"#, "<Stack> has an invalid prop: cornerRadius: expected a number, found a boolean"),
            (#"Playhouse.render(h(Stack, { capsule: "yes" }));"#, "<Stack> has an invalid prop: capsule: expected a boolean, found a string"),
            (#"Playhouse.render(h(Stack, { strokeWidth: "2" }));"#, "<Stack> has an invalid prop: strokeWidth: expected a number, found a string"),
            (#"Playhouse.render(h(Stack, { dash: "4" }));"#, "<Stack> has an invalid prop: dash: expected an array, found a string"),
            (#"Playhouse.render(h(Stack, { dash: [4, "3"] }));"#, "<Stack> has an invalid prop: dash.1: expected a number, found a string"),
            (#"Playhouse.render(h(Stack, { shadow: "big" }));"#, #"<Stack> has an invalid prop: shadow: expected a number, found a string"#),
            (#"Playhouse.render(h(Panel, { axis: "h" }));"#, #"<Panel> has no prop "axis""#),
            (#"Playhouse.render(h(Button, { selected: "yes" }));"#, "<Button> has an invalid prop: selected: expected a boolean, found a string"),
        ] {
            let file = dataDirectory.appendingPathComponent("plugin-surface-\(UUID().uuidString.prefix(8)).js")
            try source.write(to: file, atomically: true, encoding: .utf8)
            let failed = try runCLI(["plugin", "render", "--file", file.path], expectedStatus: 1)
            let errors = (failed["result"] as? [String: Any])?["errors"] as? [String] ?? []
            XCTAssertTrue(errors.contains { $0.contains(message) }, "\(source) reports \(message): \(errors)")
        }
    }
    // case-contract: test_plugin_task_item_renders_from_atoms_like_native | The Plugin Catalog's Task Item page shows the task item composed in JavaScript from atoms beside the native SwiftUI task item built from the same atoms and sample data: both show the same title, progress report, status message and token counter with the same sizes, and the JavaScript tree uses only atoms with the native card's identifiers and context menu; neither shows a pull-request mode pill, pull-request link, create button or conflicts button, which are task card plugins and not part of the task item. Blocking the JavaScript item changes only its status message and the toggle's label (one commit: text, update, text on three nodes) while the native item keeps its own state, clicking the JavaScript card runs its onPress handler (Opened 1 times, one text op) without re-rendering the title or the card, and right-clicking the JavaScript card offers the native card's menu, whose Move to Done runs onMenu with its id (Last: menu done). The time row is one flat row: the clock, the created time and the token counter are siblings in one stack, so the time shows in full (Nov 8, 2026), as wide in the JavaScript item as in the native one and left of the counter. The sample task is not working and has run 2h 5m, so its time row reads its date followed by that total running time (Nov 8, 2026 · 2h 5m total) in both items, whatever its status.
    func test_plugin_task_item_renders_from_atoms_like_native() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        let example = catalogSidebarRow("plugin-catalog-task-item")
        XCTAssertTrue(example.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Task Item example.")
        example.click()
        let jsSide = element("plugin-catalog-js-task-item")
        let nativeSide = element("plugin-catalog-native-task-item")
        XCTAssertTrue(jsSide.waitToExist(timeout: 10), "The page shows the JavaScript task item.")
        XCTAssertTrue(nativeSide.waitToExist(timeout: 10), "The page shows the native task item.")
        XCTAssertFalse(element("plugin-error").exists, "The JavaScript task item renders without errors.")

        let id = "C0FFEE00-0000-4000-8000-000000000001"
        func pair(_ prefix: String, _ suffix: String = "") -> (js: XCUIElement, native: XCUIElement) {
            (element("\(prefix)\(id)\(suffix)"), element("\(prefix)native-\(id)\(suffix)"))
        }
        let shared = [("task-card-", ""), ("task-title-", ""), ("task-progress-report-", ""), ("task-progress-label-", ""),
                      ("task-status-message-", ""), ("task-token-usage-counter-", "")]
        for (prefix, suffix) in shared {
            let (js, native) = pair(prefix, suffix)
            XCTAssertTrue(js.waitToExist(timeout: 10), "The JavaScript item has \(prefix)…")
            XCTAssertTrue(native.waitToExist(timeout: 10), "The native item has \(prefix)…")
            XCTAssertEqual(js.frame.width, native.frame.width, accuracy: 1, "\(prefix) has the same width in both.")
            XCTAssertEqual(js.frame.height, native.frame.height, accuracy: 1, "\(prefix) has the same height in both.")
        }
        XCTAssertEqual(pluginText(pair("task-title-").js), "Add a React renderer for plugins")
        XCTAssertEqual(pluginText(pair("task-title-").js), pluginText(pair("task-title-").native), "Both show the same title.")
        XCTAssertEqual(pluginText(pair("task-progress-label-").js), "Building")
        for prefix in ["task-pr-mode-", "task-create-pr-"] {
            XCTAssertFalse(pair(prefix).js.exists || pair(prefix).native.exists,
                           "The pull request controls (\(prefix)…) are task card plugins, not part of the task item.")
        }
        XCTAssertFalse(pair("task-pr-link-", "-193").js.exists || pair("task-pr-link-", "-193").native.exists,
                       "The pull request link is the pull-requests plugin's, not part of the task item.")
        let jsStatus = pair("task-status-message-").js, nativeStatus = pair("task-status-message-").native
        XCTAssertEqual(pluginText(jsStatus), "Waiting on CI checks")
        XCTAssertEqual(pluginText(nativeStatus), "Waiting on CI checks")
        // Squeezed by the atoms' empty frames, the time wrapped or showed "…"; it must show in full.
        let createdWidth = ceil("Nov 8, 2026 · 2h 5m total".size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width)
        for (time, counter) in [(pair("task-created-time-").js, pair("task-token-usage-counter-").js),
                                (pair("task-created-time-").native, pair("task-token-usage-counter-").native)] {
            XCTAssertTrue(time.waitForExistence(timeout: 5), "The item shows its created time.")
            XCTAssertEqual(pluginText(time), "Nov 8, 2026 · 2h 5m total")
            XCTAssertGreaterThanOrEqual(time.frame.width, createdWidth - 1, "The created time shows in full, not truncated.")
            XCTAssertLessThanOrEqual(time.frame.maxX, counter.frame.midX, "The time sits left of the token counter.")
        }
        XCTAssertEqual(pair("task-created-time-").js.frame.width, pair("task-created-time-").native.frame.width, accuracy: 1,
                       "The time is as wide in the JavaScript item as in the native one.")
        attachScreenshot(named: "Task item: JavaScript beside native")

        let commit = jsSide.descendants(matching: .any).matching(identifier: "plugin-last-commit").firstMatch
        element("js-toggle-blocked").click()
        XCTAssertTrue(waitUntil({ self.pluginText(jsStatus) == "Blocked: 2 checks failing" }, timeout: 5), "Block ran the JavaScript handler.")
        XCTAssertEqual(pluginText(nativeStatus), "Waiting on CI checks", "The native item keeps its own state.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: text, update, text → nodes ") }, timeout: 5),
                      "Blocking changed only the status message and the toggle's label: \(pluginText(commit))")
        XCTAssertEqual(pluginText(element("js-toggle-blocked")), "Unblock")
        attachScreenshot(named: "Task item: JavaScript item blocked")

        element("native-toggle-blocked").click()
        XCTAssertTrue(waitUntil({ self.pluginText(nativeStatus) == "Blocked: 2 checks failing" }, timeout: 5))
        XCTAssertEqual(jsStatus.frame.height, nativeStatus.frame.height, accuracy: 1, "Both blocked messages lay out the same.")

        let jsCard = pair("task-card-").js
        jsCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("js-opened-count")) == "Opened 1 times" }, timeout: 5), "Clicking the card ran its onPress handler.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 3: text → node ") }, timeout: 5), pluginText(commit))

        attachScreenshot(named: "Task item: both blocked")

        jsCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).rightClick()
        let moveToDone = element("move-task-to-done-menu-item")
        XCTAssertTrue(moveToDone.waitToExist(timeout: 5), "The JavaScript card's context menu lists Move to Done.")
        XCTAssertTrue(element("rename-task-menu-item").exists && element("delete-task-menu-item").exists,
                      "It has the native card's menu items.")
        moveToDone.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("js-last-action")) == "Last: menu done" }, timeout: 5), "The menu item ran onMenu with its id.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 4: text → node ") }, timeout: 5), pluginText(commit))
    }
    // case-contract: test_plugin_agents_info_renders_from_atoms_like_native | The Plugin Catalog's Agents Info page shows the Agents info section composed in JavaScript from atoms beside the native SwiftUI section the board uses, built from the same atoms and sample data: both show the Agents info title button (Expanded), a Claude block above a Codex block with the same account and plan rows, window rows (label, percent, usage bar and reset time), Codex's credits, its Near limit status and the updated hints, each at the same size in both, and the JavaScript tree uses only atoms (Disclosure, Panel, Meter, Stack, Text, Icon, Button, Spacer) with the board section's identifiers. Collapsing is the Disclosure atom's own: clicking the JavaScript title runs onToggle, whose state change is one commit that updates only the Disclosure's props and the readout (Last: collapse) while the blocks stay in the tree, the JavaScript blocks go away and its title reads Collapsed while the native section stays open, the native title collapses its own section to the same size, and expanding brings the blocks back (Last: expand). Signing Claude out in the JavaScript example replaces its window rows with a Log in button the same size as the native one, whose onPress runs in JavaScript (Last: login claude) and brings the rows back, and Codex's switch-account button runs its JavaScript handler with its provider (Last: switch codex) without re-rendering any block.
    func test_plugin_agents_info_renders_from_atoms_like_native() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        let example = catalogSidebarRow("plugin-catalog-agents-info")
        XCTAssertTrue(example.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Agents Info example.")
        example.click()
        let jsSide = element("plugin-catalog-js-agents-info")
        let nativeSide = element("plugin-catalog-native-agents-info")
        XCTAssertTrue(jsSide.waitToExist(timeout: 10), "The page shows the JavaScript Agents info section.")
        XCTAssertTrue(nativeSide.waitToExist(timeout: 10), "The page shows the native Agents info section.")
        XCTAssertFalse(element("plugin-error").exists, "The JavaScript section renders without errors.")

        // The board window behind the catalog shows the real Agents info section
        // (the Codex fixture is installed) with the same identifiers as the
        // JavaScript copy, so every lookup is scoped to its catalog column.
        func js(_ identifier: String) -> XCUIElement {
            jsSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func native(_ identifier: String) -> XCUIElement {
            nativeSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func pair(_ suffix: String) -> (js: XCUIElement, native: XCUIElement) {
            (js("agents-info\(suffix)"), native("native-agents-info\(suffix)"))
        }
        func assertSameSize(_ suffix: String) {
            let (js, native) = pair(suffix)
            XCTAssertTrue(js.waitToExist(timeout: 10), "The JavaScript section has agents-info\(suffix).")
            XCTAssertTrue(native.waitToExist(timeout: 10), "The native section has agents-info\(suffix).")
            XCTAssertEqual(js.frame.width, native.frame.width, accuracy: 1, "agents-info\(suffix) has the same width in both.")
            XCTAssertEqual(js.frame.height, native.frame.height, accuracy: 1, "agents-info\(suffix) has the same height in both.")
        }
        for suffix in ["", "-toggle", "-claude", "-codex", "-claude-account", "-codex-account", "-switch-claude", "-switch-codex",
                       "-claude-window-five_hour", "-claude-window-seven_day", "-codex-window-overage",
                       "-codex-credits", "-codex-status", "-claude-updated", "-codex-updated"] {
            assertSameSize(suffix)
        }
        let jsToggle = pair("-toggle").js, nativeToggle = pair("-toggle").native
        XCTAssertEqual(jsToggle.value as? String, "Expanded", "The section is open by default.")
        XCTAssertEqual(nativeToggle.value as? String, "Expanded")
        XCTAssertLessThanOrEqual(pair("-claude").js.frame.maxY, pair("-codex").js.frame.minY, "Claude's block sits above Codex's.")
        for side in [pair("").js, pair("").native] {
            XCTAssertTrue(side.descendants(matching: .any).matching(NSPredicate(format: "label =[c] %@", "Agents info")).firstMatch.exists, "The title reads Agents info.")
        }
        for (js, native) in [pair("-claude-account"), pair("-codex-status"), pair("-codex-credits"), pair("-claude-updated")] {
            XCTAssertEqual(pluginText(js), pluginText(native), "Both show the same text.")
        }
        XCTAssertEqual(pluginText(pair("-claude-account").js), "claude@example.com Team", "The account and plan share the row below the name.")
        XCTAssertEqual(pluginText(pair("-codex-status").js), "Near limit")
        XCTAssertEqual(pluginText(pair("-codex-credits").js), "Credits available")
        let fiveHour = accessibleLabelOrValue(of: pair("-claude-window-five_hour").js)
        XCTAssertTrue(fiveHour.contains("5h") && fiveHour.contains("5%") && fiveHour.contains("Resets in 3h 24m"), "A window row reads as one element: \(fiveHour)")
        XCTAssertEqual(fiveHour, accessibleLabelOrValue(of: pair("-claude-window-five_hour").native), "Both window rows read the same.")
        attachScreenshot(named: "Agents info: JavaScript beside native")

        // Collapsing is the Disclosure atom's own; each side keeps its own state.
        let commit = jsSide.descendants(matching: .any).matching(identifier: "plugin-last-commit").firstMatch
        let expandedHeight = pair("").js.frame.height
        jsToggle.click()
        XCTAssertTrue(waitUntil({ !js("agents-info-claude").exists && !js("agents-info-codex").exists }, timeout: 5),
                      "Collapsing hides the JavaScript blocks.")
        XCTAssertEqual(jsToggle.value as? String, "Collapsed")
        XCTAssertLessThan(pair("").js.frame.height, expandedHeight, "The collapsed section is only its title.")
        XCTAssertTrue(pair("-claude").native.exists, "The native section stays open.")
        XCTAssertEqual(nativeToggle.value as? String, "Expanded")
        XCTAssertTrue(waitUntil({ self.pluginText(js("js-last-action")) == "Last: collapse" }, timeout: 5), "The title ran onToggle.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: update, text → nodes ") }, timeout: 5),
                      "Collapsing changed only the Disclosure's props and the readout: \(pluginText(commit))")
        attachScreenshot(named: "Agents info: JavaScript section collapsed, native open")
        nativeToggle.click()
        XCTAssertTrue(waitUntil({ !native("native-agents-info-claude").exists }, timeout: 5), "The native title collapses its own section.")
        XCTAssertEqual(nativeToggle.value as? String, "Collapsed")
        assertSameSize("")
        attachScreenshot(named: "Agents info: both sections collapsed")
        jsToggle.click()
        nativeToggle.click()
        XCTAssertTrue(js("agents-info-claude").waitToExist(timeout: 5), "Expanding brings the JavaScript blocks back.")
        XCTAssertTrue(native("native-agents-info-claude").waitToExist(timeout: 5), "Expanding brings the native blocks back.")
        XCTAssertEqual(jsToggle.value as? String, "Expanded")
        XCTAssertTrue(waitUntil({ self.pluginText(js("js-last-action")) == "Last: expand" }, timeout: 5))
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 3: update, text → nodes ") }, timeout: 5), pluginText(commit))
        XCTAssertEqual(pair("").js.frame.height, expandedHeight, accuracy: 1, "Expanded again, the section is its full height.")

        // A signed-out agent shows Log in instead of its usage.
        js("js-toggle-signed-out").click()
        native("native-toggle-signed-out").click()
        XCTAssertTrue(js("agents-info-login-claude").waitToExist(timeout: 5), "A signed-out Claude shows Log in.")
        XCTAssertTrue(native("native-agents-info-login-claude").waitToExist(timeout: 5))
        XCTAssertFalse(js("agents-info-claude-window-five_hour").exists, "A signed-out agent shows no usage.")
        assertSameSize("-login-claude")
        assertSameSize("-claude")
        attachScreenshot(named: "Agents info: Claude signed out in both")
        js("agents-info-login-claude").click()
        XCTAssertTrue(waitUntil({ self.pluginText(js("js-last-action")) == "Last: login claude" }, timeout: 5), "Log in ran its JavaScript handler.")
        XCTAssertTrue(js("agents-info-claude-window-five_hour").waitToExist(timeout: 5), "Logged in again, Claude's usage is back.")
        XCTAssertFalse(js("agents-info-login-claude").exists)
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 5: ") }, timeout: 5), "Log in is one commit: \(pluginText(commit))")
        attachScreenshot(named: "Agents info: Claude logged in again in JavaScript")

        pair("-switch-codex").js.click()
        XCTAssertTrue(waitUntil({ self.pluginText(js("js-last-action")) == "Last: switch codex" }, timeout: 5),
                      "The switch-account button ran its JavaScript handler with its provider.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 6: text → node ") }, timeout: 5),
                      "Switching changed only the readout: \(pluginText(commit))")
        XCTAssertEqual(pluginText(native("native-last-action")), "Last: expand", "The native section keeps its own state.")
    }
    // case-contract: test_plugin_kanban_column_renders_from_atoms_like_native | The Plugin Catalog's Kanban Column page shows the board's columns composed in JavaScript from atoms beside the native SwiftUI columns the board uses, built from the same atoms and sample models (a column's cards are native and not part of the page): each side shows an empty Backlog column whose empty state holds its Add button (a prominent New Task button, without a pulsing ring, beside the No tasks yet message, the empty state one container labeled by that message) and whose header has none, an In Progress column with a count of 2 and no empty state, a Blocked column with the Waiting for user intervention notice and its empty state, a Waiting Response column washed in its purple accent (a tint Panel filling the column with a soft fill and hairline border in the accent, its pixels visibly purple beside the other columns, and its count in the accent) and its empty state, and a Done column with its empty state, with the board's identifiers (column-heading, column-count, add-backlog-task-button, empty-state, blocked-waiting-indicator), and every one is the same size in both and reads the same text (the uppercased title, the count, No tasks yet with Create a task to get started or Drop a task here). The JavaScript tree uses only atoms (Panel, Stack, Text, Icon, Label, Button, Spacer): each column is a Panel holding the header (a status dot Panel, the title, a Spacer, the count Panel, and for a Backlog with tasks the Add button), then the notice and the empty state, which is a dashed Panel with centered content (for the empty Backlog its message Stack and the prominent Add Button, which has no pulse prop); only the tinted column nests that content in its tint Panel. Pressing the JavaScript Add button runs its onPress in JavaScript (Last: add) as one commit that changes only the readout, and the native Add button runs its own handler without touching the JavaScript side. Rendered with a Backlog that has tasks, the JavaScript Backlog has no empty state and its header ends with the plain bordered small Add button, whose onPress still runs. On the board itself, every column keeps its column-<status>, column-heading-<status> and empty-state-<status> identifiers, the Backlog its Add button and the Blocked column its notice, now built from the same atoms.
    func test_plugin_kanban_column_renders_from_atoms_like_native() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        let example = catalogSidebarRow("plugin-catalog-kanban-column")
        XCTAssertTrue(example.waitToExist(timeout: 15), "Plugins ▸ Plugin Catalog lists the Kanban Column example.")
        example.click()
        let jsSide = element("plugin-catalog-js-kanban-column")
        let nativeSide = element("plugin-catalog-native-kanban-column")
        XCTAssertTrue(jsSide.waitToExist(timeout: 10), "The page shows the JavaScript columns.")
        XCTAssertTrue(nativeSide.waitToExist(timeout: 10), "The page shows the native columns.")
        XCTAssertFalse(element("plugin-error").exists, "The JavaScript columns render without errors.")

        // The board window behind the catalog has the same identifiers, so every
        // lookup is scoped to its catalog column.
        func js(_ identifier: String) -> XCUIElement {
            jsSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func native(_ identifier: String) -> XCUIElement {
            nativeSide.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func assertSameSize(_ identifier: String) {
            let jsElement = js(identifier), nativeElement = native("native-\(identifier)")
            XCTAssertTrue(jsElement.waitToExist(timeout: 10), "The JavaScript column has \(identifier).")
            XCTAssertTrue(nativeElement.waitToExist(timeout: 10), "The native column has \(identifier).")
            XCTAssertEqual(jsElement.frame.width, nativeElement.frame.width, accuracy: 1, "\(identifier) has the same width in both.")
            XCTAssertEqual(jsElement.frame.height, nativeElement.frame.height, accuracy: 1, "\(identifier) has the same height in both.")
        }
        for key in ["backlog", "in-progress", "blocked", "waiting-response", "done"] {
            for identifier in ["column-\(key)", "column-heading-\(key)", "column-count-\(key)"] {
                assertSameSize(identifier)
            }
        }
        for identifier in ["add-backlog-task-button", "empty-state-backlog", "blocked-waiting-indicator", "empty-state-blocked",
                           "empty-state-waiting-response", "empty-state-done"] {
            assertSameSize(identifier)
        }
        // Only the Waiting Response column is washed purple, on both sides. It is
        // second in the sample, so its top and its neighbours' sit in the window.
        let catalogPage = app.scrollViews.containing(.any, identifier: "plugin-catalog-js-kanban-column").firstMatch
        for (side, prefix) in [(js, ""), (native, "native-")] {
            let waitingTint = try columnPurpleness(side("\(prefix)column-waiting-response"), visibleIn: catalogPage)
            for key in ["backlog", "in-progress"] {
                let neutral = try columnPurpleness(side("\(prefix)column-\(key)"), visibleIn: catalogPage)
                XCTAssertGreaterThan(waitingTint, neutral + 0.012, "\(prefix)column-waiting-response reads purple beside \(key) (\(waitingTint) vs \(neutral)).")
            }
        }
        XCTAssertFalse(js("empty-state-in-progress").exists, "A column with tasks has no empty state.")
        XCTAssertFalse(native("native-empty-state-in-progress").exists)
        XCTAssertEqual(pluginText(js("column-heading-in-progress")), "IN PROGRESS")
        XCTAssertEqual(pluginText(js("column-heading-in-progress")), pluginText(native("native-column-heading-in-progress")), "Both show the same title.")
        for key in ["backlog", "in-progress", "blocked", "waiting-response", "done"] {
            XCTAssertEqual(pluginText(js("column-count-\(key)")), pluginText(native("native-column-count-\(key)")), "Both show the same count for \(key).")
        }
        XCTAssertEqual(pluginText(js("column-count-in-progress")), "2")
        for key in ["backlog", "blocked", "waiting-response", "done"] {
            let jsLabel = accessibleLabelOrValue(of: js("empty-state-\(key)"))
            XCTAssertTrue(jsLabel.contains("No tasks yet"), "The \(key) empty state reads No tasks yet: \(jsLabel)")
        }
        XCTAssertTrue(accessibleLabelOrValue(of: js("empty-state-backlog")).contains("Create a task to get started"))
        XCTAssertTrue(accessibleLabelOrValue(of: js("empty-state-done")).contains("Drop a task here"))
        // The empty Backlog's Add button sits in its empty state, below its header, on both sides.
        for (side, prefix) in [(js, ""), (native, "native-")] {
            let add = side("\(prefix)add-backlog-task-button"), empty = side("\(prefix)empty-state-backlog")
            XCTAssertTrue(empty.frame.contains(add.frame), "\(prefix)add-backlog-task-button \(add.frame) sits inside the empty state \(empty.frame).")
            XCTAssertGreaterThan(add.frame.minY, side("\(prefix)column-heading-backlog").frame.maxY, "\(prefix)add-backlog-task-button is below the header.")
            XCTAssertTrue(accessibleLabelOrValue(of: empty).contains("Create a task to get started"), "\(prefix)empty-state-backlog reads its message.")
        }
        XCTAssertTrue(jsSide.staticTexts["Waiting for user intervention"].exists, "The JavaScript Blocked column shows its notice.")
        XCTAssertTrue(nativeSide.staticTexts["Waiting for user intervention"].exists, "The native Blocked column shows its notice.")
        XCTAssertLessThanOrEqual(js("column-backlog").frame.maxY, js("column-in-progress").frame.minY, "The columns stack in the order of the sample.")
        attachScreenshot(named: "Kanban columns: JavaScript beside native")

        // Pressing Add runs the pressed side's own handler.
        let commit = jsSide.descendants(matching: .any).matching(identifier: "plugin-last-commit").firstMatch
        js("add-backlog-task-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(js("js-last-action")) == "Last: add" }, timeout: 5), "Add ran its JavaScript handler.")
        XCTAssertTrue(waitUntil({ self.pluginText(commit).hasPrefix("Commit 2: text → node ") }, timeout: 5),
                      "Pressing Add changed only the readout: \(pluginText(commit))")
        XCTAssertEqual(pluginText(native("native-last-action")), "Last: none", "The native columns keep their own state.")
        native("native-add-backlog-task-button").click()
        XCTAssertTrue(waitUntil({ self.pluginText(native("native-last-action")) == "Last: add" }, timeout: 5), "The native Add button ran its handler.")
        attachScreenshot(named: "Kanban columns: Add pressed in both")
    }
    // case-contract: test_plugin_card_uses_default_content_padding | The Plugin Catalog's Card page gives a Card with no padding prop its 14-point default, while `padding: 0` removes it. `plugin render --page Card` omits the default common padding but keeps the explicit zero override on the second Card, and in the UI two otherwise identical cards have the same width while the default-padded card is 28 points taller; each card keeps its own content inside the surface. The Card raises onHover without taking the clicks that press it: `plugin render` lists onPress, onMenu and onHover on the first Card, whose readout starts at Hover: idle; an onHover true event turns it to Hover: hovering and false back to Hover: idle, each one commit, and a press between them still runs onPress (Pressed 1 times). In the UI the pointer in the Card's padding shows Hover: hovering, a click on its content while hovered runs onPress (Pressed 1 times), and moving the pointer away shows Hover: idle.
    func test_plugin_card_uses_default_content_padding() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        XCTAssertTrue(element("plugin-catalog-atom-Card").waitToExist(timeout: 15))
        catalogSidebarRow("plugin-catalog-atom-Card").click()
        let defaultCard = element("card-demo"), zeroCard = element("card-zero-padding")
        XCTAssertTrue(defaultCard.waitToExist(timeout: 10), "The catalog Card omits padding and uses the default.")
        XCTAssertTrue(zeroCard.waitToExist(timeout: 10), "The comparison Card explicitly sets padding to zero.")
        XCTAssertEqual(defaultCard.frame.width, zeroCard.frame.width, accuracy: 1, "Both Cards have the same width and one-line content.")
        XCTAssertEqual(defaultCard.frame.height - zeroCard.frame.height, 28, accuracy: 2, "With identical one-line content, the default Card adds 14 points on each vertical edge.")
        attachElementScreenshot(defaultCard, named: "Card atom: default 14-point content padding")
        attachElementScreenshot(zeroCard, named: "Card atom: explicit zero padding")

        // The pointer over the Card, its padding included, runs onHover, and a click on its content
        // still runs onPress.
        let hover = element("card-hover"), pressed = element("card-pressed")
        XCTAssertTrue(hover.waitToExist(timeout: 5))
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)).hover()
        XCTAssertTrue(waitUntil({ self.pluginText(hover) == "Hover: idle" }, timeout: 5))
        defaultCard.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).hover()
        XCTAssertTrue(waitUntil({ self.pluginText(hover) == "Hover: hovering" }, timeout: 5), "The pointer in the Card's padding runs onHover.")
        defaultCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(waitUntil({ self.pluginText(pressed) == "Pressed 1 times" }, timeout: 5), "A click on the hovered Card's content runs onPress.")
        attachElementScreenshot(defaultCard, named: "Card atom: hovered and pressed")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)).hover()
        XCTAssertTrue(waitUntil({ self.pluginText(hover) == "Hover: idle" }, timeout: 5), "Leaving the Card runs onHover again.")
    }
    // case-contract: test_plugin_presentation_atoms_open_modal_page_and_side_panel | Plugins present UI the three ways the board does, each a controlled atom whose first child is what it is presented from and stays laid out as usual. On the Plugin Catalog's Modal page, the Open modal button runs onPress (Last: open) and opens a 320-point sheet over the window that starts with the standard header its title props describe (its icon, the Modal title and its subtitle, and a close button) above content that brings no padding of its own yet sits 24 points in from the sheet's edges (the default inset) and a default spacing below the header, with a Done button; Done closes it (Last: done), the header's close button closes it through onDismiss (Last: dismiss), and Escape closes it again through onDismiss. A Required choice Modal on the same page sets dismissible false (`plugin render` reports it, and omits dismissible on the first Modal): opened (Last: required open), its header has no close button and Escape leaves it open without running onDismiss, and only its own Choose button closes it (Last: required choose). On the Popover page the anchor opens a popover whose content, again with no padding of its own, is inset 14 points by default and spaced apart, and Escape dismisses it; a titled Modal and a second Popover each override inset to 0 and spacing to 4, which the UI geometry and `plugin render` tree both confirm. On the Page page, Open page (Last: open) slides a page over the whole 420 by 220 point view below it, covering that view's frame and showing its title, and its Back button closes it (Last: back), uncovering the view. On the same page, a Page with replace true takes the place of the 420 by 120 point view it replaces: Replace with page (Last: replace) shows the 360 by 100 point page at the same origin, with the replaced view absent from accessible controls and a click at its old opener leaving Last: replace, and the page's Back button closes it (Last: replace back), bringing the view back. On the SidePanel page, Open trailing (Last: open trailing) slides a 200-point panel as tall as the 480 by 240 point view below it in over that view's trailing edge, Open leading (Last: open leading) over its leading edge, and the panel's close button closes it (Last: close). `plugin render` keeps each atom's presented content in the tree after its first child, and opening or closing is one commit that updates only the presentation atom's props and the readout. `plugin render` reports the Modal's title, subtitle and icon with no inset or spacing set and the Popover's content with no Stack of its own, and an explicit inset and spacing override the defaults with no errors. Only a Modal raises onDismiss: a Page or SidePanel given an onDismiss handler, or a Modal, Page or SidePanel without isPresented or with a mistyped width or edge, or a mistyped Modal title or inset, Page replace or Popover spacing, is reported in errors.
    func test_plugin_presentation_atoms_open_modal_page_and_side_panel() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        func open(_ atom: String) {
            let row = catalogSidebarRow("plugin-catalog-atom-\(atom)")
            row.click()
            let title = element("plugin-catalog-title")
            XCTAssertTrue(waitUntil({ title.exists && self.pluginText(title) == atom }, timeout: 10), "Selecting \(atom) shows its page.")
            XCTAssertFalse(element("plugin-error").exists, "The \(atom) page renders without errors.")
        }

        // Modal: a sheet over the window with the standard header and padded
        // content, closed by its Done button, its close button or Escape.
        open("Modal")
        let modalLast = element("modal-last")
        XCTAssertFalse(element("modal-demo-title").exists, "The modal starts closed.")
        XCTAssertLessThan(element("modal-open").frame.width, 200, "The Modal's width sizes its sheet, not the button it is presented from.")
        element("modal-open").click()
        let modalTitle = element("modal-demo-title")
        XCTAssertTrue(modalTitle.waitToExist(timeout: 5), "Open modal presents the sheet with its standard header.")
        XCTAssertEqual(pluginText(modalLast), "Last: open")
        XCTAssertEqual(pluginText(modalTitle), "Modal title", "The header shows the Modal's title.")
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitToExist(timeout: 5), "The modal is a sheet over the catalog window.")
        let modalContent = element("modal-demo"), modalBody = element("modal-body"), modalClose = element("modal-demo-close")
        // The content column is one accessibility container, so its frame is its
        // children's; the sheet window is the modal's 320-point width.
        XCTAssertEqual(sheet.frame.width, 320, accuracy: 1, "The sheet is the modal's 320-point width.")
        XCTAssertTrue(sheet.frame.contains(element("modal-done").frame), "The Done button is in the sheet.")
        let modalSubtitle = sheet.staticTexts["A standard header over padded content"]
        XCTAssertTrue(modalSubtitle.exists, "The header shows the subtitle.")
        XCTAssertEqual(modalBody.frame.minX - sheet.frame.minX, 24, accuracy: 1.5, "The content is inset 24 points by default: \(modalBody.frame) in \(sheet.frame)")
        XCTAssertEqual(modalTitle.frame.minY - sheet.frame.minY, 24, accuracy: 4, "The header is inset from the top too: \(modalTitle.frame) in \(sheet.frame)")
        XCTAssertGreaterThan(modalTitle.frame.minX, modalBody.frame.minX + 20, "The header's icon sits before the title.")
        XCTAssertEqual(modalBody.frame.minY - modalSubtitle.frame.maxY, 16, accuracy: 2, "The content follows the subtitle by the default 16-point spacing.")
        XCTAssertEqual(sheet.frame.maxX - modalClose.frame.maxX, 24, accuracy: 8, "The close button sits at the header's trailing inset: \(modalClose.frame) in \(sheet.frame)")
        attachScreenshot(named: "Modal atom: standard header over padded content")
        attachElementScreenshot(modalContent, named: "Modal atom: sheet content")
        element("modal-done").click()
        XCTAssertTrue(waitUntil({ !modalTitle.exists && self.pluginText(modalLast) == "Last: done" }, timeout: 5), "Done closes the sheet through its handler.")
        element("modal-open").click()
        XCTAssertTrue(modalTitle.waitToExist(timeout: 5), "The modal opens again.")
        modalClose.click()
        XCTAssertTrue(waitUntil({ !modalTitle.exists && self.pluginText(modalLast) == "Last: dismiss" }, timeout: 5), "The header's close button runs onDismiss, which closes the sheet.")
        element("modal-open").click()
        XCTAssertTrue(modalTitle.waitToExist(timeout: 5), "The modal opens again.")
        XCTAssertEqual(pluginText(modalLast), "Last: open")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !modalTitle.exists && self.pluginText(modalLast) == "Last: dismiss" }, timeout: 5), "Escape runs onDismiss, which closes the sheet.")
        element("modal-override-open").click()
        let compactSheet = app.sheets.firstMatch
        let compactTitle = element("modal-override-title"), compactBody = element("modal-override-body")
        XCTAssertTrue(compactTitle.waitToExist(timeout: 5), "The explicit Modal override opens.")
        XCTAssertTrue(compactSheet.waitToExist(timeout: 5))
        let compactHeaderTop = compactTitle.frame.minY - compactSheet.frame.minY
        XCTAssertEqual(compactHeaderTop, 13.5, accuracy: 2, "The zero inset leaves only the sheet's native top margin.")
        let compactContentGap = compactBody.frame.minY - compactTitle.frame.maxY
        XCTAssertEqual(compactContentGap, 15, accuracy: 2, "The 4-point spacing override plus native sheet margin leaves 15 points between header and body.")
        attachElementScreenshot(compactSheet, named: "Modal atom: explicit inset and spacing overrides")
        element("modal-override-close").click()
        XCTAssertTrue(waitForDisappearance(compactTitle, timeout: 5), "The overridden Modal's close button dismisses the sheet.")
        // A Modal with dismissible false: no close button, Escape leaves it open,
        // and only its own Choose button closes it.
        element("modal-required-open").click()
        let requiredTitle = element("modal-required-title")
        XCTAssertTrue(requiredTitle.waitToExist(timeout: 5), "The required Modal opens.")
        XCTAssertEqual(pluginText(modalLast), "Last: required open")
        XCTAssertFalse(element("modal-required-close").exists, "A Modal that isn't dismissible has no close button.")
        attachElementScreenshot(app.sheets.firstMatch, named: "Modal atom: dismissible false, no close button")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(requiredTitle.exists, "Escape leaves a Modal that isn't dismissible open.")
        XCTAssertEqual(pluginText(modalLast), "Last: required open", "Escape doesn't run its onDismiss.")
        element("modal-required-choose").click()
        XCTAssertTrue(waitUntil({ !requiredTitle.exists && self.pluginText(modalLast) == "Last: required choose" }, timeout: 5), "Its own Choose button closes it.")

        // Popover: its content padded and spaced by default.
        open("Popover")
        element("popover-anchor").click()
        let popoverTitle = element("popover-title"), popoverBody = element("popover-body")
        XCTAssertTrue(popoverTitle.waitToExist(timeout: 5), "The anchor opens the popover.")
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitToExist(timeout: 5))
        XCTAssertEqual(popoverBody.frame.minY - popoverTitle.frame.maxY, 10, accuracy: 2, "The popover's children use the 10-point default spacing.")
        let defaultPopoverHeight = popover.frame.height
        attachScreenshot(named: "Popover atom: padded content")
        attachElementScreenshot(popover, named: "Popover atom: content inset 14 points")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !popoverTitle.exists && self.pluginText(self.element("popover-last")) == "Last: dismiss" }, timeout: 5), "Escape dismisses the popover.")
        element("popover-override-anchor").click()
        let overridePopover = app.popovers.firstMatch
        let overrideTitle = element("popover-override-title"), overrideBody = element("popover-override-body")
        XCTAssertTrue(overrideTitle.waitToExist(timeout: 5), "The second Popover opens with explicit inset and spacing overrides.")
        XCTAssertTrue(overridePopover.waitToExist(timeout: 5))
        XCTAssertEqual(defaultPopoverHeight - overridePopover.frame.height, 34, accuracy: 3, "Matching content and arrow edges isolate 28 points of default inset plus the 6-point spacing difference.")
        XCTAssertEqual(overrideBody.frame.minY - overrideTitle.frame.maxY, 4, accuracy: 2, "The explicit spacing override is applied.")
        attachElementScreenshot(overridePopover, named: "Popover atom: explicit inset and spacing overrides")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForDisappearance(overrideTitle, timeout: 5), "Escape dismisses the overridden Popover too.")

        // Page: slides over all of the view below it, closed by its Back button.
        open("Page")
        let pageBase = element("page-base")
        let page = element("page-demo")
        XCTAssertTrue(pageBase.waitToExist(timeout: 5))
        XCTAssertEqual(pageBase.frame.width, 420, accuracy: 1)
        XCTAssertEqual(pageBase.frame.height, 220, accuracy: 1)
        XCTAssertFalse(page.exists, "The page starts closed.")
        element("page-open").click()
        XCTAssertTrue(element("page-title").waitToExist(timeout: 5), "Open page slides the page in.")
        XCTAssertEqual(pluginText(element("page-last")), "Last: open")
        XCTAssertTrue(waitUntil({ abs(page.frame.minX - pageBase.frame.minX) < 1 }, timeout: 5), "The page finishes sliding in over the view.")
        XCTAssertEqual(page.frame.width, pageBase.frame.width, accuracy: 1, "The page covers the view's width.")
        XCTAssertEqual(page.frame.height, pageBase.frame.height, accuracy: 1, "The page covers the view's height.")
        XCTAssertEqual(page.frame.minY, pageBase.frame.minY, accuracy: 1)
        attachScreenshot(named: "Page atom: page over its view")
        element("page-back").click()
        XCTAssertTrue(waitUntil({ !page.exists && self.pluginText(self.element("page-last")) == "Last: back" }, timeout: 5), "Back closes the page.")
        XCTAssertTrue(element("page-open").isHittable, "The view is uncovered again.")

        // A replacing Page takes its view's place at once (an open task over the board), and Back brings the view back.
        let replaceBase = element("page-replace-base")
        let replacing = element("page-replace-surface")
        XCTAssertTrue(replaceBase.waitToExist(timeout: 5))
        let replacedFrame = replaceBase.frame
        XCTAssertFalse(replacing.exists, "The replacing page starts closed.")
        let opener = element("page-replace-open")
        let oldOpenerLocation = opener.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).screenPoint
        opener.click()
        XCTAssertTrue(element("page-replace-title").waitToExist(timeout: 5), "Replace with page shows the page.")
        XCTAssertEqual(pluginText(element("page-last")), "Last: replace")
        XCTAssertTrue(waitForDisappearance(replaceBase, timeout: 5), "The replaced view leaves while the page shows.")
        XCTAssertTrue(replacing.exists)
        let replacementFrame = replacing.frame
        XCTAssertEqual(replacementFrame.minX, replacedFrame.minX, accuracy: 1, "The page sits where the view was.")
        XCTAssertEqual(replacementFrame.minY, replacedFrame.minY, accuracy: 1)
        XCTAssertEqual(replacementFrame.width, 360, accuracy: 1)
        XCTAssertEqual(replacementFrame.height, 100, accuracy: 1)
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: oldOpenerLocation.x - origin.screenPoint.x,
                                   dy: oldOpenerLocation.y - origin.screenPoint.y)).click()
        XCTAssertEqual(pluginText(element("page-last")), "Last: replace")
        attachAppWindowScreenshot(named: "Page atom: page replacing its view")
        let pageDetail = XCTAttachment(screenshot: replacing.screenshot())
        pageDetail.name = "Replacing Page detail"
        pageDetail.lifetime = .keepAlways
        add(pageDetail)
        element("page-replace-back").click()
        XCTAssertTrue(waitUntil({ !replacing.exists && self.pluginText(self.element("page-last")) == "Last: replace back" }, timeout: 5), "Back closes the replacing page.")
        XCTAssertTrue(waitUntil({ self.element("page-replace-open").isHittable }, timeout: 5), "The replaced view is back.")

        // SidePanel: slides in over either edge of the view below it; its controls are reachable.
        func pressPanelClose() {
            let close = element("side-panel-close")
            XCTAssertTrue(close.waitToExist(timeout: 5))
            XCTAssertTrue(waitUntil({ close.isHittable }, timeout: 5), "The panel's close button is hittable, so assistive clients reach it.")
            close.click()
        }
        open("SidePanel")
        let panelBase = element("side-panel-base")
        let panel = element("side-panel-demo")
        XCTAssertTrue(panelBase.waitToExist(timeout: 5))
        XCTAssertFalse(panel.exists, "The panel starts closed.")
        element("side-panel-open-trailing").click()
        XCTAssertTrue(element("side-panel-title").waitToExist(timeout: 5), "Open trailing slides the panel in.")
        XCTAssertEqual(pluginText(element("side-panel-last")), "Last: open trailing")
        XCTAssertTrue(waitUntil({ abs(panel.frame.maxX - panelBase.frame.maxX) < 1 }, timeout: 5), "The panel rests along the view's trailing edge.")
        XCTAssertEqual(panel.frame.width, 200, accuracy: 1, "The panel is its 200-point width.")
        XCTAssertEqual(panel.frame.height, panelBase.frame.height, accuracy: 1, "The panel is as tall as the view.")
        XCTAssertEqual(panel.frame.minY, panelBase.frame.minY, accuracy: 1)
        attachScreenshot(named: "SidePanel atom: trailing panel")
        pressPanelClose()
        XCTAssertTrue(waitUntil({ !panel.exists && self.pluginText(self.element("side-panel-last")) == "Last: close" }, timeout: 5), "The close button closes the panel.")
        element("side-panel-open-leading").click()
        XCTAssertTrue(element("side-panel-title").waitToExist(timeout: 5), "Open leading slides the panel in.")
        XCTAssertEqual(pluginText(element("side-panel-last")), "Last: open leading")
        XCTAssertTrue(waitUntil({ abs(panel.frame.minX - panelBase.frame.minX) < 1 }, timeout: 5), "The panel rests along the view's leading edge.")
        XCTAssertEqual(panel.frame.width, 200, accuracy: 1)
        attachScreenshot(named: "SidePanel atom: leading panel")
        pressPanelClose()
        XCTAssertTrue(waitUntil({ !panel.exists }, timeout: 5), "The close button closes the leading panel too.")
    }

    func worktreeRecords(_ taskID: String) throws -> [[String: Any]] {
        try XCTUnwrap(try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])
    }

    func pastPullRequestNumbers(_ taskID: String) throws -> [Int] {
        ((try taskRecord(id: taskID)?["pastRepositoryWorktrees"] as? [[String: Any]]) ?? []).compactMap { $0["pullRequestNumber"] as? Int }
    }

    func cliErrorMessage(_ response: [String: Any]) -> String {
        (response["error"] as? [String: Any])?["message"] as? String ?? ""
    }

    // case-contract: test_plugin_composite_props_and_new_atoms | The atoms the native composites are built from cover their layout, styling and the two controls composition can't make. On the Plugin Catalog's Stack page, a Stack with axis z layers its children (a badge at the top trailing corner of the base it is drawn over), a Stack with material regular, a 12-point clip and an 8-point shadow draws its translucent surface, a row with an onHover handler reports the pointer entering it (its label turns hovering, and leaving turns it back to idle), and a stretched row capped by maxWidth 160 is 160 points wide and keeps its frameAlign trailing, paddingTop 6 and paddingLeading 12. The Text page's selectable text keeps selectable. The TextField page's secure field hides what is typed while onChange still reports it (Secret length), Escape in it runs onEscape (Key: escape), its multiline monospaced field keeps multiline, size and design, and each Focus the note press raises focusRequest, which moves the keyboard into the note. The Segmented page also shows the same choice as a pop-up menu (style menu) and radio buttons (style radio), each running onChange with the chosen value. The new ResizeHandle page's 9-point invisible handle along a pane's right edge raises onDrag with the drag's translation, which widens the pane (Width: 240 after 40 points, clamped at 320), and onDragEnd once the drag ends (Drags ended: 1); the DatePicker page shows a date and time field, a date field and a time field for the same value, and editing a field runs onChange with the new date in seconds since 1970. `plugin render` reports these props and events, each event one commit; a ResizeHandle given an onPress handler, a Stack given an onPress handler, a DatePicker without a date or with a mistyped one, a mistyped Segmented style or a mistyped Stack shadow is reported in errors.
    func test_plugin_composite_props_and_new_atoms() throws {
        launchApp(defaultParent: fixture.parent.path)
        clickPluginsMenuItem("Plugin Catalog")
        func open(_ atom: String) {
            let row = catalogSidebarRow("plugin-catalog-atom-\(atom)")
            row.click()
            let title = element("plugin-catalog-title")
            XCTAssertTrue(waitUntil({ title.exists && self.pluginText(title) == atom }, timeout: 10), "Selecting \(atom) shows its page.")
            XCTAssertFalse(element("plugin-error").exists, "The \(atom) page renders without errors.")
        }

        func showInCatalog(_ target: XCUIElement) {
            let scroll = app.scrollViews.containing(.any, identifier: target.identifier).firstMatch
            XCTAssertTrue(scroll.exists)
            for _ in 0..<12 {
                let viewport = scroll.frame.insetBy(dx: 0, dy: 4)
                if viewport.minY <= target.frame.minY && target.frame.maxY <= viewport.maxY { return }
                scroll.scroll(byDeltaX: 0, deltaY: target.frame.midY > viewport.midY ? -100 : 100)
            }
            XCTFail("Catalog example \(target.identifier) is outside the scroll viewport.")
        }

        // Stack: layers, a translucent clipped shadowed surface, hover and the new frame props.
        open("Stack")
        let layers = element("stack-layers"), base = element("stack-layers-base")
        XCTAssertTrue(layers.waitToExist(timeout: 10))
        XCTAssertEqual(base.frame.width, 120, accuracy: 1, "The base keeps its own 120-point size under the badge.")
        XCTAssertFalse(element("stack-layers-badge").exists, "The decorative badge is hidden from accessibility.")
        let material = element("stack-material")
        XCTAssertTrue(material.exists)
        showInCatalog(layers)
        attachScreenshot(named: "Stack atom: layers in the catalog")
        attachElementScreenshot(layers, named: "Stack atom: layers with a top trailing badge")
        showInCatalog(material)
        let viewport = app.scrollViews.containing(.any, identifier: material.identifier).firstMatch
        let viewportFrame = viewport.frame
        let capture = viewport.screenshot()
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(
            capture.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        ))
        let y = Int((material.frame.midY - viewportFrame.minY) * CGFloat(bitmap.pixelsHigh) / viewportFrame.height)
        let brightness = try [2.0, 24.0].map { offset in
            let x = Int((material.frame.maxX + offset - viewportFrame.minX) * CGFloat(bitmap.pixelsWide) / viewportFrame.width)
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
            return color.redComponent + color.greenComponent + color.blueComponent
        }
        XCTAssertLessThan(brightness[0], brightness[1], "The Stack shadow darkens the background outside the material bounds.")
        attachScreenshot(named: "Stack atom: translucent surface in the catalog")
        attachElementScreenshot(material, named: "Stack atom: material, clip and shadow")

        let hoverRow = element("stack-hover")
        XCTAssertTrue(hoverRow.waitToExist(timeout: 5))
        showInCatalog(hoverRow)
        let sidebarStack = catalogSidebarRow("plugin-catalog-atom-Stack")
        sidebarStack.hover()
        // The combined row can expose its text as a value. Read the rendered text
        // so this checks the visible idle and hovering states in either AX representation.
        func shows(_ words: String) -> Bool {
            recognizedWords(in: hoverRow.screenshot()).contains(words)
        }
        XCTAssertTrue(waitUntil({ shows("hover this row") }, timeout: 5), "The row starts idle.")
        hoverRow.hover()
        XCTAssertTrue(waitUntil({ shows("pointer over the row") }, timeout: 5), "Entering the row runs its onHover handler.")
        attachScreenshot(named: "Stack atom: hovered row in the catalog")
        attachElementScreenshot(hoverRow, named: "Stack atom: a hovered row")
        sidebarStack.hover()
        XCTAssertTrue(waitUntil({ shows("hover this row") }, timeout: 5), "Leaving the row turns it back to idle.")
        XCTAssertEqual(element("stack-edges").frame.width, 160, accuracy: 1, "maxWidth caps the stretched row at 160 points.")

        // Text: selectable.
        open("Text")
        let selectable = element("text-selectable")
        XCTAssertTrue(selectable.waitToExist(timeout: 10), "The selectable text is on the page.")
        showInCatalog(selectable)
        NSPasteboard.general.clearContents()
        selectable.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5)).doubleClick()
        app.typeKey("c", modifierFlags: .command)
        XCTAssertTrue(waitUntil({
            NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) == "selectable"
        }, timeout: 5), "Copy places the selected text on the pasteboard.")
        attachScreenshot(named: "Text atom: selected text in the catalog")

        // TextField: secure, Escape, multiline, focus requests.
        open("TextField")
        let secure = element("text-field-secure")
        XCTAssertTrue(secure.waitToExist(timeout: 10))
        secure.click()
        secure.typeText("hunter2")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-secure-length")) == "Secret length: 7" }, timeout: 5), "The secure field reports what is typed.")
        XCTAssertNotEqual(secure.value as? String, "hunter2", "The secure field hides what is typed.")
        secure.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("text-field-key")) == "Key: escape" }, timeout: 5), "Escape runs onEscape.")
        let focusNote = element("text-field-focus")
        let note = element("text-field-multiline")
        XCTAssertTrue(note.waitToExist(timeout: 5))
        let singleLineHeight = note.frame.height
        let singleLineSpacing = focusNote.frame.midY - note.frame.midY
        let wrappedNote = "A long note that wraps across several lines in the narrow field."
        focusNote.click()
        app.typeText(wrappedNote)
        XCTAssertTrue(waitUntil({ (note.value as? String) == wrappedNote }, timeout: 5),
                      "The focus request reaches the multiline field. Found: \(String(describing: note.value))")
        XCTAssertGreaterThan(note.frame.height, singleLineHeight, "The control expands to hold the wrapped lines.")
        XCTAssertGreaterThan(focusNote.frame.midY - note.frame.midY, singleLineSpacing,
                             "The following button moves down as the field grows.")
        attachScreenshot(named: "TextField atom: secure field and wrapped note")
        secure.click()
        focusNote.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("focused again")
        XCTAssertTrue(waitUntil({ (note.value as? String) == "focused again" }, timeout: 5), "A second focus request moves the keyboard back from the secure field.")

        // Segmented: the same choice as a pop-up menu and radio buttons.
        open("Segmented")
        let menu = element("segmented-menu")
        XCTAssertTrue(menu.waitToExist(timeout: 10))
        menu.click()
        let global = app.menuItems["Global"]
        XCTAssertTrue(global.waitToExist(timeout: 5), "The menu style is a pop-up menu of the options.")
        global.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("segmented-selected")) == "Selected: global" }, timeout: 5), "Choosing in the pop-up runs onChange.")
        let radio = element("segmented-radio")
        let builtIn = radio.radioButtons["Built-in"]
        XCTAssertTrue(builtIn.waitToExist(timeout: 5), "The radio style shows a radio button per option.")
        builtIn.click()
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("segmented-selected")) == "Selected: builtin" }, timeout: 5), "Choosing a radio button runs onChange.")
        attachScreenshot(named: "Segmented atom: segmented, menu and radio styles")

        // ResizeHandle: dragging the pane's right edge.
        open("ResizeHandle")
        let pane = element("resize-handle-pane"), handle = element("resize-handle-demo")
        XCTAssertTrue(handle.waitToExist(timeout: 10))
        XCTAssertEqual(pane.frame.width, 200, accuracy: 1)
        XCTAssertEqual(handle.frame.width, 9, accuracy: 1, "The handle is a 9-point grab strip.")
        XCTAssertEqual(handle.frame.midX, pane.frame.maxX, accuracy: 2, "The handle sits on the pane's right edge.")
        XCTAssertEqual(pluginText(element("resize-handle-width")), "Width: 200")
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 40, dy: 0)))
        XCTAssertTrue(waitUntil({ abs(pane.frame.width - 240) <= 3 }, timeout: 5), "Dragging the handle 40 points widens the pane: \(pane.frame.width)")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("resize-handle-ended")) == "Drags ended: 1" }, timeout: 5), "The drag's end runs onDragEnd.")
        attachScreenshot(named: "ResizeHandle atom: a pane widened by its edge")
        let widenedEdge = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        widenedEdge.press(forDuration: 0.2, thenDragTo: widenedEdge.withOffset(CGVector(dx: 132, dy: 0)))
        XCTAssertTrue(waitUntil({ abs(pane.frame.width - 320) <= 2 }, timeout: 5), "Dragging farther clamps the pane to 320 points.")
        XCTAssertTrue(waitUntil({ self.pluginText(self.element("resize-handle-ended")) == "Drags ended: 2" }, timeout: 5))
        attachScreenshot(named: "ResizeHandle atom: pane at its maximum width")

        // DatePicker: one value in three fields; editing a field runs onChange.
        open("DatePicker")
        let picker = element("date-picker-demo")
        XCTAssertTrue(picker.waitToExist(timeout: 10))
        let date = element("date-picker-date"), time = element("date-picker-time")
        XCTAssertTrue(date.exists && time.exists, "The date and time components each have a field.")
        func fieldValues(_ field: XCUIElement) -> [String] {
            let accessibilityValues = ([field] + field.descendants(matching: .any).allElementsBoundByIndex)
                .compactMap { $0.value.map { String(describing: $0) } }
                .filter { !$0.isEmpty }
            if !accessibilityValues.isEmpty { return accessibilityValues }
            return [recognizedWords(in: field.screenshot())]
        }
        let dateBefore = fieldValues(date), timeBefore = fieldValues(time)
        let value = element("date-picker-value")
        XCTAssertEqual(pluginText(value), "Value: 1767261600")
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.13, dy: 0.5)).click()
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(value) != "Value: 1767261600" }, timeout: 5), "Editing the date portion raises onChange.")
        XCTAssertTrue(waitUntil({ fieldValues(date) != dateBefore }, timeout: 5), "The date-only field updates to the edited date.")
        let dateValue = pluginText(value)
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.71, dy: 0.5)).click()
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil({ self.pluginText(value) != dateValue }, timeout: 5), "Editing the time portion raises onChange.")
        XCTAssertTrue(waitUntil({ fieldValues(time) != timeBefore }, timeout: 5), "The time-only field updates to the edited time.")
        attachScreenshot(named: "DatePicker atom: date and time, date and time fields")
    }

    // case-contract: test_task_repository_add_worktree_keeps_several_worktrees_per_repository | `task repository add-worktree` gives a task another worktree of a repository it already has, created at once on its own new branch (the given name, or a fresh one from the task title), and adding an already attached repository again does the same, so one repository can hold several worktrees, each listed with its own path and branch and persisted across fresh reads. A second worktree on a branch the task already uses is rejected and leaves the task unchanged. While a repository has several worktrees, `--repo` alone no longer picks one: remove, renew, edit and pr link fail with an error naming each worktree path and asking for `--worktree`, and `--worktree <path>`, like the Remove worktree button in the repository chip's settings, removes just that worktree and its folder, while `--repo <path> --all-worktrees` (taken with --repo alone), like the chip's remove badge, removes every worktree of the repository, pending or started, and their folders as one change that a worktree with uncommitted changes refuses whole, removing nothing. The task header shows one chip per repository, naming no branch however many worktrees it has: the chip opens the settings of the repository's active worktree (the newest whose pull request is neither merged nor closed, else the newest), and while the repository has several worktrees a branch menu in those settings lists each and shows the chosen one's settings, editable only while it is pending. Past three repositories the header shows a +N button whose popover lists the other chips, each opening its settings from the button or removed by its badge. The next agent turn lists every worktree mapping and is told to open pull requests with task pr create or register them with task pr link, never to switch a worktree's branch, and to use add-worktree for another branch. `task create` can list a repository more than once: each entry is its own pending worktree, chosen from its chip's branch menu, the further automatic ones waiting as auto 2, auto 3 and so on, so each can be edited or removed on its own (with `--worktree-branch` naming it on the CLI), and starting the task gives each its own branch; giving two of them the same branch is rejected as invalid_argument and creates no task.
    func test_task_repository_add_worktree_keeps_several_worktrees_per_repository() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // Started worktrees without a pull request are looked up on GitHub by the card's probe.
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: try makeGitHubStateFixture(expectedNumbers: []))
        let created = try XCTUnwrap(try runCLI([
            "task", "create", "--title", "Several worktrees UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        openTask(named: "Several worktrees UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Several worktrees UI")
        let first = try XCTUnwrap(try worktreeRecords(taskID).first)
        let firstBranch = try XCTUnwrap(first["branch"] as? String)
        let firstPath = try XCTUnwrap(first["worktreePath"] as? String)

        // The chip's settings add another worktree of the same repository on a typed branch.
        let badge = element("conversation-repository-badge-primary")
        XCTAssertTrue(badge.waitToExist(timeout: 10), app.debugDescription)
        let worktreeMenu = element("conversation-repository-worktree-menu")
        badge.click()
        let branchField = element("conversation-repository-new-worktree-branch")
        XCTAssertTrue(branchField.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertFalse(worktreeMenu.exists, "A repository with one worktree has no branch menu.")
        replaceText(branchField, with: "second-line")
        attachScreenshot(named: "Repository settings offer another worktree on its own branch")
        attachElementScreenshot(app.popovers.firstMatch, named: "The repository settings' Add worktree section")
        element("conversation-repository-add-worktree-button").click()
        XCTAssertTrue(waitUntil({ (try? self.worktreeRecords(taskID).count) == 2 }, timeout: 20), app.debugDescription)
        let records = try worktreeRecords(taskID)
        let second = try XCTUnwrap(records.last)
        let secondPath = try XCTUnwrap(second["worktreePath"] as? String)
        XCTAssertEqual(second["branch"] as? String, "second-line")
        XCTAssertEqual(second["isPending"] as? Bool, false, "An added worktree is created at once.")
        XCTAssertEqual(second["repositoryPath"] as? String, first["repositoryPath"] as? String)
        XCTAssertNotEqual(secondPath, firstPath)
        XCTAssertEqual(try runGitOutput(URL(fileURLWithPath: secondPath), "branch", "--show-current").trimmingCharacters(in: .whitespacesAndNewlines), "second-line")
        // Both worktrees share the repository's one chip, which names no branch.
        let chipBadges = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-repository-badge-"))
        XCTAssertTrue(badge.waitToExist(timeout: 5))
        XCTAssertEqual(chipBadges.count, 1, "One chip for the repository: \(chipBadges.allElementsBoundByIndex.map(\.identifier))")
        XCTAssertEqual(badge.label, "primary", "The chip names its repository and no branch.")
        XCTAssertFalse(element("conversation-repository-badge-primary-second-line").exists)
        attachElementScreenshot(element("conversation-repository-chip-primary"), named: "Two worktrees of one repository share one chip")

        // The chip opens its active (newest) worktree, and the branch menu shows any other.
        let branchValue = element("conversation-repository-branch-value")
        badge.click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue).contains("second-line") }, timeout: 5),
                      "The chip opens the newest worktree's settings: \(accessibleLabelOrValue(of: branchValue))")
        XCTAssertTrue(worktreeMenu.waitToExist(timeout: 5), "Several worktrees bring the branch menu.")
        XCTAssertTrue(element("conversation-repository-remove-worktree-button").exists)
        attachScreenshot(named: "The repository's settings with its branch menu")
        attachElementScreenshot(app.popovers.firstMatch, named: "Settings of the active worktree, with the branch menu")
        worktreeMenu.click()
        let firstChoice = app.menuItems["conversation-repository-worktree-\(firstBranch)"]
        XCTAssertTrue(firstChoice.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.menuItems["conversation-repository-worktree-second-line"].exists)
        attachScreenshot(named: "The branch menu lists every worktree of the repository")
        attachRegionScreenshot([firstChoice, app.menuItems["conversation-repository-worktree-second-line"]], named: "The open branch menu")
        firstChoice.click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue).contains(firstBranch) }, timeout: 5),
                      "Choosing the first branch shows its settings: \(accessibleLabelOrValue(of: branchValue))")
        XCTAssertTrue(element("conversation-repository-settings-locked").exists, "A started worktree's settings stay read-only.")
        attachElementScreenshot(app.popovers.firstMatch, named: "The first worktree's settings, chosen from the branch menu")

        // The same branch again is rejected in the window and leaves the task unchanged.
        XCTAssertTrue(branchField.waitToExist(timeout: 5), app.debugDescription)
        replaceText(branchField, with: "second-line")
        element("conversation-repository-add-worktree-button").click()
        let error = element("codex-chat-error")
        XCTAssertTrue(error.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertTrue(accessibleLabelOrValue(of: error).contains("already has a worktree on branch 'second-line'"), accessibleLabelOrValue(of: error))
        XCTAssertEqual(try worktreeRecords(taskID).count, 2)
        app.typeKey(.escape, modifierFlags: [])
        let duplicate = try runCLI(["task", "repository", "add-worktree", taskID, "--repo", fixture.primary.path, "--branch", "second-line"], expectedStatus: 2)
        assertCLIError(duplicate, code: "invalid_argument")

        // Adding the attached repository again is one more worktree, on a fresh branch.
        let third = try XCTUnwrap(((try runCLI(["task", "repository", "add", taskID, "--repo", fixture.primary.path])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.last)
        let thirdBranch = try XCTUnwrap(third["branch"] as? String)
        let thirdPath = try XCTUnwrap(third["worktreePath"] as? String)
        XCTAssertNotEqual(thirdBranch, firstBranch)
        XCTAssertTrue(thirdBranch.hasPrefix("several-worktrees-ui"), thirdBranch)
        XCTAssertEqual(try worktreeRecords(taskID).compactMap { $0["worktreePath"] as? String }, [firstPath, secondPath, thirdPath], "Every worktree persists.")

        for command in [
            ["task", "repository", "remove", taskID, "--repo", fixture.primary.path],
            ["task", "repository", "renew", taskID, "--repo", fixture.primary.path],
            ["task", "repository", "edit", taskID, "--repo", fixture.primary.path, "--branch", "x", "--branch-from", "main"],
            ["task", "pr", "link", taskID, "--repo", fixture.primary.path, "--url", "https://github.com/playhouse-test/fixture/pull/1"],
        ] {
            let ambiguous = try runCLI(command, expectedStatus: 2)
            assertCLIError(ambiguous, code: "invalid_argument")
            let message = cliErrorMessage(ambiguous)
            XCTAssertTrue(message.contains("has 3 worktrees on this task") && message.contains("--worktree"), message)
            for path in [firstPath, secondPath, thirdPath] { XCTAssertTrue(message.contains(path), message) }
        }
        XCTAssertEqual(try worktreeRecords(taskID).count, 3, "Ambiguous commands change nothing.")

        // The settings' Remove worktree removes just the worktree shown: the newest, third one.
        badge.click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue).contains(thirdBranch) }, timeout: 5), accessibleLabelOrValue(of: branchValue))
        let removeWorktree = element("conversation-repository-remove-worktree-button")
        XCTAssertTrue(removeWorktree.waitToExist(timeout: 5), app.debugDescription)
        removeWorktree.click()
        XCTAssertTrue(waitUntil({ (try? self.worktreeRecords(taskID).compactMap { $0["worktreePath"] as? String }) == [firstPath, secondPath] }, timeout: 10),
                      "Remove worktree removes only the worktree shown.")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue).contains("second-line") }, timeout: 10),
                      "The settings move to the repository's remaining active worktree: \(accessibleLabelOrValue(of: branchValue))")
        XCTAssertTrue(waitUntil({ !FileManager.default.fileExists(atPath: thirdPath) }, timeout: 20), "Removing a worktree removes its folder.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !branchField.exists }, timeout: 5))

        // Past three repositories the header shows a +N button listing the rest.
        for repository in [fixture.secondary, fixture.changes, fixture.alternate] {
            _ = try runCLI(["task", "repository", "add", taskID, "--repo", repository.path])
        }
        let overflow = element("conversation-repository-overflow-button")
        XCTAssertTrue(overflow.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(overflow.label, "1 more repository")
        XCTAssertEqual(overflow.frame.height, 28, accuracy: 1, "The +1 capsule is as tall as a chip: \(overflow.frame)")
        XCTAssertLessThan(overflow.frame.width, 60, "The +1 capsule hugs its count: \(overflow.frame)")
        XCTAssertTrue(element("conversation-repository-badge-changes").exists)
        let alternateBadge = element("conversation-repository-badge-alternate")
        XCTAssertFalse(alternateBadge.exists, "The fourth repository waits behind +1.")
        XCTAssertGreaterThan(element("task-view-title").frame.width, 100, "The title keeps room beside the chips.")
        attachScreenshot(named: "Four repositories: three chips and a +1 button")
        attachRegionScreenshot([badge, element("conversation-repository-badge-secondary"), element("conversation-repository-badge-changes"), overflow],
                               named: "The header's chip row: three chips and +1")
        overflow.click()
        XCTAssertTrue(alternateBadge.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertTrue(element("remove-conversation-repository-alternate").exists)
        attachScreenshot(named: "The +1 button lists the other repository's chip")
        attachElementScreenshot(app.popovers.firstMatch, named: "The +1 button's list of chips")
        alternateBadge.click()
        let settingsTitle = element("conversation-repository-settings-title")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: settingsTitle) == "alternate" }, timeout: 5), "A listed chip opens its settings: \(accessibleLabelOrValue(of: settingsTitle))")
        XCTAssertFalse(alternateBadge.exists, "Opening its settings closes the list.")
        XCTAssertLessThan(abs(app.popovers.firstMatch.frame.midX - overflow.frame.midX), app.popovers.firstMatch.frame.width / 2,
                          "The listed chip's settings point at the +1 button.")
        attachScreenshot(named: "A listed chip's settings open from the +1 button")
        attachElementScreenshot(app.popovers.firstMatch, named: "The listed alternate chip's settings")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !settingsTitle.exists }, timeout: 5))
        overflow.click()
        let removeAlternate = element("remove-conversation-repository-alternate")
        XCTAssertTrue(removeAlternate.waitToExist(timeout: 5))
        removeAlternate.click()
        XCTAssertTrue(waitUntil({ !overflow.exists }, timeout: 10), "With three repositories left the +N button goes away.")
        for repository in [fixture.secondary, fixture.changes] {
            _ = try runCLI(["task", "repository", "remove", taskID, "--repo", repository.path])
        }
        XCTAssertTrue(waitUntil({ (try? self.worktreeRecords(taskID).compactMap { $0["worktreePath"] as? String }) == [firstPath, secondPath] }, timeout: 10))

        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Several worktrees UI", prompt: "Keep going on both lines.")
        let history = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(codexFixtureExecutable) + ".history"))) as? [String: Any]
        let instructions = ([history?["threadStartDeveloperInstructions"]] + ((history?["threadResumeDeveloperInstructions"] as? [Any]) ?? []))
            .compactMap { $0 as? String }.joined(separator: "\n")
        let repositoryPath = try XCTUnwrap(first["repositoryPath"] as? String)
        XCTAssertTrue(instructions.contains("\(repositoryPath) -> \(firstPath)"))
        XCTAssertTrue(instructions.contains("\(repositoryPath) -> \(secondPath)"))
        // The rules name the commands; their usage is in the task agent's help, with this task's ID given.
        XCTAssertTrue(instructions.contains("create one with task repository add-worktree and work in its returned worktreePath"))
        XCTAssertTrue(instructions.contains("register it right away with task pr link from that worktree's branch"))
        XCTAssertTrue(instructions.contains("This task's ID is \(taskID)."))
        XCTAssertTrue(instructions.contains("\(cliURL.path)' help --for task"))
        XCTAssertTrue(instructions.contains("Never switch the branch checked out in a task worktree"))

        // A new task can list one repository twice: each gets its own chip and, once started, its own branch.
        let repeated = try XCTUnwrap(try runCLI([
            "task", "create", "--title", "Repeated repository UI", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--repo", fixture.primary.path, "--repo", fixture.primary.path,
        ])["result"] as? [String: Any])
        let repeatedID = try XCTUnwrap(repeated["id"] as? String)
        XCTAssertEqual(try worktreeRecords(repeatedID).map { "\($0["branch"] as? String ?? "") \($0["isPending"] as? Bool ?? false)" },
                       ["auto true", "auto 2 true", "auto 3 true"])
        openTask(named: "Repeated repository UI")
        XCTAssertTrue(badge.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(chipBadges.count, 1, "The three pending worktrees share one chip.")
        attachScreenshot(named: "A new task lists one repository three times, in one chip")

        // Each pending worktree is chosen from the branch menu, then edited or removed on its own.
        badge.click()
        XCTAssertTrue(worktreeMenu.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue) == "auto 3" }, timeout: 5), "The newest pending worktree is the active one.")
        worktreeMenu.click()
        XCTAssertTrue(app.menuItems["conversation-repository-worktree-auto"].waitToExist(timeout: 5))
        XCTAssertTrue(app.menuItems["conversation-repository-worktree-auto 3"].exists)
        app.menuItems["conversation-repository-worktree-auto 2"].click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue) == "auto 2" }, timeout: 5), accessibleLabelOrValue(of: branchValue))
        let pendingBranchEdit = element("conversation-repository-branch-edit")
        XCTAssertTrue(pendingBranchEdit.waitToExist(timeout: 5), "A pending worktree's settings stay editable.")
        pendingBranchEdit.click()
        let pendingBranchField = element("conversation-repository-branch")
        XCTAssertTrue(pendingBranchField.waitToExist(timeout: 5))
        replaceText(pendingBranchField, with: "repeated-second-ui")
        element("conversation-repository-branch-save").click()
        XCTAssertTrue(waitUntil({
            (try? self.worktreeRecords(repeatedID).compactMap { $0["branch"] as? String }) == ["auto", "repeated-second-ui", "auto 3"]
        }, timeout: 10), "Saving the chosen worktree's branch changes only that worktree.")
        XCTAssertTrue(waitUntil({ (worktreeMenu.value as? String ?? "").contains("repeated-second-ui") }, timeout: 5), "The menu names the edited branch: \(String(describing: worktreeMenu.value))")
        attachElementScreenshot(app.popovers.firstMatch, named: "The second pending worktree, chosen and renamed")
        worktreeMenu.click()
        app.menuItems["conversation-repository-worktree-auto 3"].click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue) == "auto 3" }, timeout: 5))
        element("conversation-repository-remove-worktree-button").click()
        XCTAssertTrue(waitUntil({
            (try? self.worktreeRecords(repeatedID).compactMap { $0["branch"] as? String }) == ["auto", "repeated-second-ui"]
        }, timeout: 10), "Remove worktree removes only the chosen worktree.")
        app.typeKey(.escape, modifierFlags: [])
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Repeated repository UI")
        let started = try worktreeRecords(repeatedID)
        let startedBranches = started.compactMap { $0["branch"] as? String }
        XCTAssertEqual(Set(startedBranches).count, 2, "Each worktree starts on its own branch: \(startedBranches)")
        XCTAssertEqual(Set(started.compactMap { $0["worktreePath"] as? String }).count, 2)
        for record in started {
            let path = try XCTUnwrap(record["worktreePath"] as? String)
            XCTAssertEqual(try runGitOutput(URL(fileURLWithPath: path), "branch", "--show-current").trimmingCharacters(in: .whitespacesAndNewlines), record["branch"] as? String)
        }
        XCTAssertTrue(badge.waitToExist(timeout: 10), app.debugDescription)
        badge.click()
        worktreeMenu.click()
        for branch in startedBranches {
            XCTAssertTrue(app.menuItems["conversation-repository-worktree-\(branch)"].waitToExist(timeout: 10), app.debugDescription)
        }
        attachScreenshot(named: "Both started worktrees of the repeated repository in its branch menu")
        attachRegionScreenshot(startedBranches.map { app.menuItems["conversation-repository-worktree-\($0)"] }, named: "The started worktrees in the branch menu")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !branchValue.exists }, timeout: 5))

        // The chip's remove badge removes every worktree of the repository as one change,
        // refused whole while any of them has uncommitted changes.
        let startedPaths = try started.map { try XCTUnwrap($0["worktreePath"] as? String) }
        let dirty = URL(fileURLWithPath: startedPaths[1]).appendingPathComponent("uncommitted.txt")
        try "keep me\n".write(to: dirty, atomically: true, encoding: .utf8)
        let removePrimary = element("remove-conversation-repository-primary")
        removePrimary.click()
        let removeError = element("codex-chat-error")
        XCTAssertTrue(removeError.waitToExist(timeout: 15), app.debugDescription)
        XCTAssertTrue(accessibleLabelOrValue(of: removeError).contains("uncommitted changes"), accessibleLabelOrValue(of: removeError))
        XCTAssertEqual(try worktreeRecords(repeatedID).compactMap { $0["worktreePath"] as? String }, startedPaths, "A refused removal removes no worktree.")
        XCTAssertTrue(badge.exists && startedPaths.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        attachScreenshot(named: "Removing the repository is refused while a worktree has uncommitted changes")
        try FileManager.default.removeItem(at: dirty)
        removePrimary.click()
        XCTAssertTrue(waitUntil({ (try? self.worktreeRecords(repeatedID).count) == 0 }, timeout: 15), "The badge removes both worktrees.")
        XCTAssertTrue(waitForDisappearance(badge, timeout: 10), "The repository's chip goes away.")
        XCTAssertTrue(waitUntil({ startedPaths.allSatisfy { !FileManager.default.fileExists(atPath: $0) } }, timeout: 20), "Both worktree folders are removed.")
        attachScreenshot(named: "The remove badge removed both worktrees of the repository")
        let tasksBefore = ((try runCLI(["board", "list"])["result"] as? [String: Any])?["tasks"] as? [Any])?.count
        let sameBranch = try runCLI([
            "task", "create", "--title", "Same branch twice UI", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--repo", fixture.primary.path, "--branch", "\(fixture.primary.path)=twice",
        ], expectedStatus: 2)
        assertCLIError(sameBranch, code: "invalid_argument")
        XCTAssertTrue(cliErrorMessage(sameBranch).contains("needs its own branch"), cliErrorMessage(sameBranch))
        XCTAssertEqual(((try runCLI(["board", "list"])["result"] as? [String: Any])?["tasks"] as? [Any])?.count, tasksBefore, "A rejected create adds no task.")
    }

    // case-contract: test_task_pr_status_detects_branch_pull_requests_and_switched_branches | A pull request status read looks up the pull request GitHub has for each started worktree's checked-out branch, so one opened outside Playhouse (for example with gh pr create) is recorded with its number and URL and listed by `task get` and `task pr status` with the worktree it belongs to. Two worktrees of one repository each get their own. When a worktree's branch was switched by hand, the read records the branch actually checked out, keeps the earlier pull request listed with the task's past pull requests, and finds the new branch's pull request; a closed pull request is recorded as closed, and `task pr status` lists it with closed health beside the open one and the earlier one marked past; a later one for that branch replaces it. After one worktree's pull request merges, `task repository renew --worktree <path>` gives just that worktree a fresh branch, lists the merged pull request once with the past ones, and leaves the other worktree and its pull request as they were. Once that one merges too, the repository's single chip opens the renewed worktree, the one whose pull request isn't merged, and its branch menu lists the other with its merged pull request, whose settings show read-only. A read that finds nothing leaves the task unchanged, and a Done task is never probed: its status read lists only its recorded pull requests. The task card has room for two pull request numbers: up to two show on it as they are; with more, a single open one stays on the card beside an "N past" button whose popover lists the merged, closed and earlier ones, and with several open ones every pull request moves into the popover of an "N PRs" button, open ones first and each group oldest first.
    func test_task_pr_status_detects_branch_pull_requests_and_switched_branches() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        let detectLogURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"]))
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try XCTUnwrap(try runCLI([
            "task", "create", "--title", "Detect pull requests UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        openTask(named: "Detect pull requests UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Detect pull requests UI")
        element("back-to-board-button").click()
        let first = try XCTUnwrap(try worktreeRecords(taskID).first)
        let firstBranch = try XCTUnwrap(first["branch"] as? String)
        let firstPath = try XCTUnwrap(first["worktreePath"] as? String)
        let second = try XCTUnwrap(((try runCLI(["task", "repository", "add-worktree", taskID, "--repo", fixture.primary.path, "--branch", "detect-second"])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.last)
        let secondPath = try XCTUnwrap(second["worktreePath"] as? String)

        let nothing = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]]
        XCTAssertEqual(nothing?.count, 0, "No pull request exists yet.")
        let probes = (try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? ""
        XCTAssertTrue(probes.contains("--head \(firstBranch) --state all") && probes.contains("--head detect-second --state all"), probes)
        XCTAssertEqual(try worktreeRecords(taskID).compactMap { $0["pullRequestNumber"] as? Int }, [])

        // Both PRs were opened with gh pr create, outside Playhouse. The card's own probe finds them:
        // a third worktree changes its branches, so it looks again without any CLI status read.
        try "head.\(firstBranch)=611\nhead.detect-second=612\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let probe = try XCTUnwrap(((try runCLI(["task", "repository", "add-worktree", taskID, "--repo", fixture.primary.path, "--branch", "detect-probe"])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.last)
        let link611 = app.links["task-pr-link-\(taskID)-611"]
        let link612 = app.links["task-pr-link-\(taskID)-612"]
        XCTAssertTrue(link611.waitToExist(timeout: 30), "The card probed its worktrees' branches: \(app.debugDescription)")
        XCTAssertTrue(link612.waitToExist(timeout: 15), "The card lists each worktree's detected pull request.")
        XCTAssertEqual(try worktreeRecords(taskID).compactMap { $0["pullRequestNumber"] as? Int }, [611, 612])
        _ = try runCLI(["task", "repository", "remove", taskID, "--worktree", try XCTUnwrap(probe["worktreePath"] as? String)])
        let status = try XCTUnwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])
        XCTAssertEqual(Set(status.compactMap { item in (item["number"] as? Int).map { "\($0) \(item["worktreePath"] as? String ?? "")" } }),
                       ["611 \(firstPath)", "612 \(secondPath)"])
        XCTAssertFalse(element("task-pr-list-button-\(taskID)").exists, "Two PRs fit on the card, so no list button shows.")
        revealOnBoard(link612)
        attachScreenshot(named: "Card lists both detected pull requests")
        attachElementScreenshot(element("task-card-\(taskID)"), named: "The card's pull request links, one per worktree")

        // Someone switches the second worktree to another branch by hand and opens a PR there, later closed.
        try runGit(URL(fileURLWithPath: secondPath), "checkout", "-q", "-b", "detect-switched")
        try "head.\(firstBranch)=611\nhead.detect-second=612\nhead.detect-switched=613\n613.closed=true\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let switchedStatus = try XCTUnwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])
        XCTAssertEqual(
            switchedStatus.map { "\($0["number"] as? Int ?? 0) closed=\($0["closed"] as? Bool ?? false) past=\($0["past"] as? Bool ?? false)" }.sorted(),
            ["611 closed=false past=false", "612 closed=false past=true", "613 closed=true past=false"],
            "The status read lists the open PR, the closed one and the earlier branch's PR, marked past."
        )
        XCTAssertEqual(switchedStatus.first { $0["number"] as? Int == 613 }?["health"] as? String, "closed")
        let switched = try XCTUnwrap(try worktreeRecords(taskID).last)
        XCTAssertEqual(switched["branch"] as? String, "detect-switched", "The checked-out branch replaces the recorded one.")
        XCTAssertEqual(switched["pullRequestNumber"] as? Int, 613)
        XCTAssertEqual(switched["isPullRequestClosed"] as? Bool, true)
        XCTAssertEqual(try pastPullRequestNumbers(taskID), [612], "The earlier branch's PR stays listed.")
        XCTAssertEqual(try worktreeRecords(taskID).first?["pullRequestNumber"] as? Int, 611, "The other worktree keeps its PR.")
        // Three PRs don't fit on the card: the open one stays and the earlier and closed ones
        // move behind a button listing them.
        let listButton = element("task-pr-list-button-\(taskID)")
        XCTAssertTrue(waitUntil({ listButton.exists && listButton.value as? String == "past" }, timeout: 15), app.debugDescription)
        XCTAssertEqual(listButton.label, "2 past. Show past pull requests")
        XCTAssertTrue(link611.exists, "The open PR stays on the card.")
        XCTAssertFalse(link612.exists || app.links["task-pr-link-\(taskID)-613"].exists, "The past PRs leave the card for the list.")
        revealOnBoard(listButton)
        attachElementScreenshot(element("task-card-\(taskID)"), named: "The open PR stays on the card beside the past PRs button")
        listButton.click()
        let link613 = app.links["task-pr-link-\(taskID)-613"]
        XCTAssertTrue(link613.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitUntil({ link613.value as? String == "closed" }, timeout: 10), "A closed PR reads as closed: \(String(describing: link613.value))")
        XCTAssertTrue(link612.exists, "The earlier PR is listed.")
        XCTAssertLessThan(link612.frame.minY, link613.frame.minY, "The list is oldest first.")
        attachScreenshot(named: "Switched branch: earlier and closed PRs listed")
        attachElementScreenshot(element("task-pr-list-\(taskID)"), named: "The past PRs list: the earlier PR above the closed one")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !link613.exists }, timeout: 5), "Escape closes the list.")

        // The closed PR is replaced by a fresh one for the same branch.
        try "head.\(firstBranch)=611\nhead.detect-switched=614\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        XCTAssertEqual(try worktreeRecords(taskID).last?["pullRequestNumber"] as? Int, 614)
        XCTAssertEqual(try pastPullRequestNumbers(taskID), [612, 613])
        // With two open PRs, every PR moves into the list: the open ones first, then the past ones.
        XCTAssertTrue(waitUntil({ listButton.value as? String == "all" }, timeout: 15), app.debugDescription)
        XCTAssertEqual(listButton.label, "4 PRs. Show pull requests")
        XCTAssertFalse(link611.exists, "Several open PRs leave the card for the list.")
        revealOnBoard(listButton)
        listButton.click()
        XCTAssertTrue(app.links["task-pr-link-\(taskID)-614"].waitToExist(timeout: 5), app.debugDescription)
        let listedOrder = [611, 614, 612, 613].map { app.links["task-pr-link-\(taskID)-\($0)"].frame.minY }
        XCTAssertEqual(listedOrder, listedOrder.sorted(), "Open PRs come first, then the past ones, each oldest first: \(listedOrder)")
        attachScreenshot(named: "Two open PRs: every PR listed, open ones first")
        attachElementScreenshot(element("task-pr-list-\(taskID)"), named: "The pull request list, open ones above the past ones")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !self.app.links["task-pr-link-\(taskID)-614"].exists }, timeout: 5), "Escape closes the list.")

        // The first worktree's PR merges; renewing just that worktree gives it a fresh branch.
        try "611=merged\nhead.\(firstBranch)=611\nhead.detect-switched=614\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        XCTAssertEqual(try worktreeRecords(taskID).first?["isPullRequestMerged"] as? Bool, true)
        let renewed = try XCTUnwrap((try runCLI(["task", "repository", "renew", taskID, "--worktree", firstPath])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])
        XCTAssertEqual(renewed.count, 2)
        XCTAssertNotEqual(renewed[0]["branch"] as? String, firstBranch, "The renewed worktree is on a fresh branch.")
        XCTAssertNil(renewed[0]["pullRequestNumber"] as? Int)
        XCTAssertEqual(renewed[1]["worktreePath"] as? String, secondPath)
        XCTAssertEqual(renewed[1]["branch"] as? String, "detect-switched")
        XCTAssertEqual(renewed[1]["pullRequestNumber"] as? Int, 614, "The other worktree and its PR are unchanged.")
        XCTAssertEqual(try pastPullRequestNumbers(taskID).sorted(), [611, 612, 613], "The merged PR is listed once with the past ones.")
        // One open PR is left: it shows on the card again, and the merged one joins the past ones.
        XCTAssertTrue(waitUntil({ listButton.value as? String == "past" && self.app.links["task-pr-link-\(taskID)-614"].exists }, timeout: 15),
                      "The sibling's open PR stays on the card: \(app.debugDescription)")
        XCTAssertEqual(listButton.label, "3 past. Show past pull requests")
        revealOnBoard(listButton)
        listButton.click()
        XCTAssertTrue(waitUntil({ self.app.links["task-pr-link-\(taskID)-611"].value as? String == "merged" }, timeout: 15),
                      "The list keeps the merged PR, read as merged.")
        attachScreenshot(named: "Renewed worktree: merged PR listed, sibling on the card")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil({ !self.app.links["task-pr-link-\(taskID)-611"].exists }, timeout: 5), "Escape closes the list.")

        try "611=merged\n614=merged\nhead.detect-switched=614\n".write(to: stateURL, atomically: true, encoding: .utf8)
        // Once the sibling's PR merges too, the repository's one chip opens the renewed worktree,
        // the active one, and its branch menu shows the merged worktree's locked settings.
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        XCTAssertTrue(waitUntil({ (try? self.worktreeRecords(taskID).last?["isPullRequestMerged"] as? Bool) == true }, timeout: 15))
        let renewedBranch = try XCTUnwrap(renewed[0]["branch"] as? String)
        openTask(named: "Detect pull requests UI")
        let chip = element("conversation-repository-badge-primary")
        XCTAssertTrue(chip.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertFalse(element("conversation-repository-badge-primary-detect-switched").exists, "One chip for the repository's two worktrees.")
        XCTAssertEqual(chip.label, "primary")
        let chipCapsule = element("conversation-repository-chip-primary")
        for number in [611, 614] {
            let links = app.links.matching(identifier: "task-header-pr-link-\(number)")
            XCTAssertTrue(links.firstMatch.waitToExist(timeout: 10), "The header links #\(number).")
            XCTAssertEqual(links.count, 1, "#\(number) is linked once.")
            XCTAssertTrue(chipCapsule.frame.insetBy(dx: -1, dy: -1).contains(links.firstMatch.frame), "#\(number) sits inside the repository's one chip.")
        }
        attachElementScreenshot(chipCapsule, named: "One chip links the pull requests of both worktrees")
        chip.click()
        let branchValue = element("conversation-repository-branch-value")
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue) == renewedBranch }, timeout: 5),
                      "The chip opens the worktree whose pull request isn't merged: \(accessibleLabelOrValue(of: branchValue))")
        let worktreeMenu = element("conversation-repository-worktree-menu")
        XCTAssertTrue(worktreeMenu.waitToExist(timeout: 5))
        worktreeMenu.click()
        let mergedChoice = app.menuItems["conversation-repository-worktree-detect-switched"]
        XCTAssertTrue(mergedChoice.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertTrue(mergedChoice.title.contains("#614 merged"), "The menu marks the merged worktree: \(mergedChoice.title)")
        attachScreenshot(named: "The branch menu lists the merged worktree")
        attachRegionScreenshot([app.menuItems["conversation-repository-worktree-\(renewedBranch)"], mergedChoice], named: "The branch menu marks the merged worktree")
        mergedChoice.click()
        XCTAssertTrue(waitUntil({ self.accessibleLabelOrValue(of: branchValue) == "detect-switched" }, timeout: 5))
        XCTAssertTrue(element("conversation-repository-settings-locked").exists, "A merged worktree's settings are read-only.")
        XCTAssertFalse(element("conversation-repository-branch-edit").exists)
        attachElementScreenshot(app.popovers.firstMatch, named: "The merged worktree's read-only settings")
        app.typeKey(.escape, modifierFlags: [])
        element("back-to-board-button").click()
        XCTAssertEqual((try runCLI(["task", "move", taskID, "Done"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["status"] as? String, "Done")
        let probesAtDone = (try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? ""
        let doneStatus = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]]
        XCTAssertEqual(
            (doneStatus ?? []).map { "\($0["number"] as? Int ?? 0) past=\($0["past"] as? Bool ?? false)" }.sorted(),
            ["611 past=true", "612 past=true", "613 past=true", "614 past=false"],
            "A Done task lists its recorded pull requests without probing."
        )
        XCTAssertEqual((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "", probesAtDone, "A Done task is never probed.")
        element("done-archive-button").click()
        XCTAssertTrue(element("done-archive-task-\(taskID)").waitToExist(timeout: 10))
        for number in [611, 612, 613, 614] {
            let link = app.links["done-archive-pr-link-\(taskID)-\(number)"]
            XCTAssertTrue(link.waitToExist(timeout: 10), "The Done archive row lists PR #\(number).")
            // Four links beside the title keep each number on one line: a wrapped
            // number would shrink its link to the 30 pt minimum.
            XCTAssertGreaterThan(link.frame.width, 31, "PR #\(number) isn't wrapped: \(link.frame)")
        }
        XCTAssertEqual(app.links["done-archive-pr-link-\(taskID)-613"].value as? String, "closed")
        XCTAssertEqual(app.links["done-archive-pr-link-\(taskID)-614"].value as? String, "merged")
        attachElementScreenshot(element("done-archive-task-\(taskID)"), named: "The Done archive row's pull request links")
        attachScreenshot(named: "Done archive lists every pull request of the task")
    }

    // case-contract: test_task_pr_link_registers_pull_request_for_worktree_branch | `task pr link <task-id> --worktree <path> --url <pr-url>` reads the pull request from GitHub and records it on that worktree when its head branch is the worktree's checked-out branch, so `task get` and `task pr status` list it. A pull request for another branch is rejected with an error naming both branches, an invalid URL and a pull request GitHub can't find are rejected, and each failure leaves the task unchanged. With one worktree of the repository `--repo` selects it; a pull request GitHub later closes is recorded as closed on the next read, and the worktree's chip settings in the task header show it as #N · closed, linking to it; the task header links every pull request inside its repository's chip, right of the repository name, as a #N link valued its recorded state, and no separate pull request link stands outside the chips; the earlier pull request comes first. Linking again replaces the link and keeps the earlier pull request listed with the task's past pull requests, and the header then links both in that worktree's chip (the retired record keeps the worktree's path), the new one valued open and the earlier one closed. A worktree switched by hand to a branch that can't be a task branch (the repository's default branch) keeps its recorded branch and pull request on a read, and linking that branch's pull request is rejected. Linking is rejected on a Done task.
    func test_task_pr_link_registers_pull_request_for_worktree_branch() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try XCTUnwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try XCTUnwrap(try runCLI([
            "task", "create", "--title", "Link pull requests UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any])
        let taskID = try XCTUnwrap(created["id"] as? String)
        openTask(named: "Link pull requests UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Link pull requests UI")
        element("back-to-board-button").click()
        let record = try XCTUnwrap(try worktreeRecords(taskID).first)
        let branch = try XCTUnwrap(record["branch"] as? String)
        let worktreePath = try XCTUnwrap(record["worktreePath"] as? String)
        // Only the other branch's PR exists yet, so the card's own probe has nothing to detect.
        try "head.someone-else=622\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let link = ["task", "pr", "link", taskID, "--worktree", worktreePath, "--url"]

        assertCLIError(try runCLI(link + ["not a url"], expectedStatus: 2, extraEnvironment: ghEnvironment), code: "invalid_argument")
        let mismatch = try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/622"], expectedStatus: 2, extraEnvironment: ghEnvironment)
        assertCLIError(mismatch, code: "invalid_argument")
        XCTAssertTrue(cliErrorMessage(mismatch).contains("is for branch 'someone-else'"), cliErrorMessage(mismatch))
        XCTAssertTrue(cliErrorMessage(mismatch).contains("is on branch '\(branch)'"), cliErrorMessage(mismatch))
        let missing = try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/699"], expectedStatus: 1, extraEnvironment: ghEnvironment)
        XCTAssertEqual(missing["ok"] as? Bool, false)
        XCTAssertNil(try worktreeRecords(taskID).first?["pullRequestNumber"] as? Int, "Failed links change nothing.")
        XCTAssertFalse(app.links["task-pr-link-\(taskID)-622"].exists)

        try "head.\(branch)=621\nhead.someone-else=622\nhead.\(branch)-later=623\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let linked = try XCTUnwrap(((try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/621"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.first)
        XCTAssertEqual(linked["pullRequestNumber"] as? Int, 621)
        XCTAssertEqual(linked["pullRequestURL"] as? String, "https://github.com/playhouse-test/fixture/pull/621")
        let status = try XCTUnwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])
        XCTAssertEqual(status.compactMap { $0["number"] as? Int }, [621])
        XCTAssertEqual(status.first?["worktreePath"] as? String, worktreePath)
        let link621 = app.links["task-pr-link-\(taskID)-621"]
        XCTAssertTrue(link621.waitToExist(timeout: 15), app.debugDescription)
        revealOnBoard(link621)
        attachScreenshot(named: "Linked pull request on the card")

        // GitHub closes the linked PR: the next read records it as closed.
        try "head.\(branch)=621\n621.closed=true\nhead.someone-else=622\nhead.\(branch)-later=623\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        let closed = try XCTUnwrap(try worktreeRecords(taskID).first)
        XCTAssertEqual(closed["pullRequestNumber"] as? Int, 621)
        XCTAssertEqual(closed["isPullRequestClosed"] as? Bool, true, "A PR closed on GitHub is recorded as closed.")
        XCTAssertEqual(closed["isPullRequestMerged"] as? Bool, false)
        XCTAssertTrue(waitUntil({ link621.value as? String == "closed" }, timeout: 15), "The card reads the PR as closed: \(String(describing: link621.value))")
        // The task header's chip settings show the worktree's pull request and its state.
        openTask(named: "Link pull requests UI")
        let badge = element("conversation-repository-badge-primary")
        XCTAssertTrue(badge.waitToExist(timeout: 10), app.debugDescription)
        // The repository chip itself links the pull request, right of the repository name.
        let chip = element("conversation-repository-chip-primary")
        let headerLink621 = app.links["task-header-pr-link-621"]
        XCTAssertTrue(headerLink621.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(headerLink621.value as? String, "closed", "The chip's link reads the recorded state.")
        XCTAssertEqual(headerLink621.label, "Pull request #621", "The link names its pull request.")
        XCTAssertGreaterThanOrEqual(headerLink621.frame.minX, badge.frame.maxX - 1, "The link sits right of the repository name.")
        XCTAssertTrue(chip.frame.insetBy(dx: -1, dy: -1).contains(headerLink621.frame), "The link sits inside the repository chip.")
        XCTAssertTrue(chip.frame.insetBy(dx: -1, dy: -1).contains(badge.frame), "The chip holds its name too.")
        XCTAssertEqual(app.links.matching(identifier: "task-header-pr-link-621").count, 1, "No separate link stands outside the chip.")
        assertPullRequestNumberColor(headerLink621, state: "closed")
        attachScreenshot(named: "Task header links its closed pull request inside the repository chip")
        attachElementScreenshot(chip, named: "The repository chip with its closed pull request link")
        badge.click()
        // A recorded URL makes the row a link to the pull request on GitHub.
        let headerPullRequest = app.links["conversation-repository-pull-request"]
        XCTAssertTrue(headerPullRequest.waitToExist(timeout: 5), app.debugDescription)
        XCTAssertEqual(headerPullRequest.label, "#621 · closed", "The worktree's settings name its pull request and state.")
        XCTAssertEqual(headerPullRequest.value as? String, "closed")
        attachScreenshot(named: "Worktree settings list its closed pull request")
        attachElementScreenshot(app.popovers.firstMatch, named: "The worktree settings' pull request row")
        app.typeKey(.escape, modifierFlags: [])
        element("back-to-board-button").click()

        // With a single worktree of the repository, --repo selects it.
        try runGit(URL(fileURLWithPath: worktreePath), "checkout", "-q", "-b", "\(branch)-later")
        let relinked = try XCTUnwrap(try runCLI([
            "task", "pr", "link", taskID, "--repo", fixture.primary.path, "--url", "https://github.com/playhouse-test/fixture/pull/623",
        ], extraEnvironment: ghEnvironment)["result"] as? [String: Any])
        let relinkedRecord = try XCTUnwrap((relinked["repositoryWorktrees"] as? [[String: Any]])?.first)
        XCTAssertEqual(relinkedRecord["pullRequestNumber"] as? Int, 623)
        XCTAssertEqual(relinkedRecord["branch"] as? String, "\(branch)-later", "Linking records the branch the PR is for.")
        XCTAssertEqual(try pastPullRequestNumbers(taskID), [621])
        let link623 = app.links["task-pr-link-\(taskID)-623"]
        XCTAssertTrue(link623.waitToExist(timeout: 15), app.debugDescription)
        XCTAssertTrue(link621.exists, "The earlier linked PR stays on the card.")
        attachScreenshot(named: "Relinked pull request beside the earlier one")
        // The chip links the relinked PR beside the earlier, closed one.
        openTask(named: "Link pull requests UI")
        let headerLink623 = app.links["task-header-pr-link-623"]
        XCTAssertTrue(headerLink623.waitToExist(timeout: 10), app.debugDescription)
        XCTAssertEqual(headerLink623.value as? String, "open")
        let earlierHeaderLink = app.links["task-header-pr-link-621"]
        XCTAssertEqual(earlierHeaderLink.value as? String, "closed", "The earlier PR stays linked in the header.")
        XCTAssertEqual(headerLink623.label, "Pull request #623", "The link names its pull request.")
        XCTAssertLessThanOrEqual(earlierHeaderLink.frame.maxX, headerLink623.frame.minX + 1, "The earlier PR comes first.")
        let relinkedBadge = element("conversation-repository-badge-primary")
        let relinkedChip = element("conversation-repository-chip-primary")
        XCTAssertGreaterThanOrEqual(earlierHeaderLink.frame.minX, relinkedBadge.frame.maxX - 1, "Both links sit right of the repository name.")
        XCTAssertTrue(relinkedChip.frame.insetBy(dx: -1, dy: -1).contains(headerLink623.frame), "The relinked PR sits in the worktree's chip.")
        XCTAssertTrue(relinkedChip.frame.insetBy(dx: -1, dy: -1).contains(earlierHeaderLink.frame), "The earlier PR stays in the same chip.")
        assertPullRequestNumberColor(headerLink623, state: "open")
        assertPullRequestNumberColor(earlierHeaderLink, state: "closed")
        attachScreenshot(named: "Task header links the relinked and earlier pull requests inside the repository chip")
        attachElementScreenshot(relinkedChip, named: "The repository chip with its open and closed pull request links")
        element("back-to-board-button").click()

        // A worktree switched to a branch that can't be a task branch (the default branch) keeps its record.
        let defaultBranch = try runGitOutput(fixture.primary, "branch", "--show-current").trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(URL(fileURLWithPath: worktreePath), "checkout", "-q", "--ignore-other-worktrees", defaultBranch)
        try "head.\(branch)-later=623\nhead.\(defaultBranch)=624\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        let guarded = try XCTUnwrap(try worktreeRecords(taskID).first)
        XCTAssertEqual(guarded["branch"] as? String, "\(branch)-later", "A read doesn't adopt the default branch.")
        XCTAssertEqual(guarded["pullRequestNumber"] as? Int, 623)
        let refused = try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/624"], expectedStatus: 2, extraEnvironment: ghEnvironment)
        assertCLIError(refused, code: "invalid_argument")
        XCTAssertTrue(cliErrorMessage(refused).contains("is on branch '\(defaultBranch)', which can't be a task branch"), cliErrorMessage(refused))
        XCTAssertFalse(app.links["task-pr-link-\(taskID)-624"].waitToExist(timeout: 3), "The default branch's PR never reaches the card.")
        try runGit(URL(fileURLWithPath: worktreePath), "checkout", "-q", "\(branch)-later")

        try "623=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        XCTAssertEqual((try runCLI(["task", "move", taskID, "Done"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["status"] as? String, "Done")
        assertCLIError(try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/621"], expectedStatus: 1, extraEnvironment: ghEnvironment), code: "invalid_transition")
    }
}

extension PlayhouseUITests {
    /// The size, in points, of what is drawn in `frame` (screen points) of `image`, an element screenshot
    /// whose top left is at `origin`: the box around the pixels that stand out from the screenshot's
    /// top-left background, looking `margin` points past the frame.
    func inkSize(of frame: CGRect, in image: (NSBitmapImageRep, CGFloat), at origin: CGPoint, margin: CGFloat = 4) -> CGSize {
        let (bitmap, scale) = image
        let background = rgb(bitmap, 0, 0)
        let area = frame.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -margin, dy: -margin)
        var (x0, y0, x1, y1) = (Int.max, Int.max, -1, -1)
        for x in max(0, Int(area.minX * scale))..<max(0, min(bitmap.pixelsWide, Int(area.maxX * scale))) {
            for y in max(0, Int(area.minY * scale))..<max(0, min(bitmap.pixelsHigh, Int(area.maxY * scale)))
            where zip(rgb(bitmap, x, y), background).map({ abs($0 - $1) }).max() ?? 0 > 60 {
                x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x + 1); y1 = max(y1, y + 1)
            }
        }
        return x1 < 0 ? .zero : CGSize(width: CGFloat(x1 - x0) / scale, height: CGFloat(y1 - y0) / scale)
    }

    /// The share of the ink box `inkSize` finds that is inked: an outlined glyph leaves most of it
    /// empty, a glyph drawn as a filled silhouette covers nearly all of it.
    func inkCoverage(of frame: CGRect, in image: (NSBitmapImageRep, CGFloat), at origin: CGPoint, margin: CGFloat = 4) -> Double {
        let (bitmap, scale) = image
        let background = rgb(bitmap, 0, 0)
        let area = frame.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -margin, dy: -margin)
        var (x0, y0, x1, y1, inked) = (Int.max, Int.max, -1, -1, 0)
        for x in max(0, Int(area.minX * scale))..<max(0, min(bitmap.pixelsWide, Int(area.maxX * scale))) {
            for y in max(0, Int(area.minY * scale))..<max(0, min(bitmap.pixelsHigh, Int(area.maxY * scale)))
            where zip(rgb(bitmap, x, y), background).map({ abs($0 - $1) }).max() ?? 0 > 60 {
                x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x + 1); y1 = max(y1, y + 1); inked += 1
            }
        }
        return x1 < 0 ? 0 : Double(inked) / Double((x1 - x0) * (y1 - y0))
    }

    /// The first column of `element`'s screenshot, in points from its leading edge, holding a pixel that
    /// stands out from the background at its leading edge.
    func firstInkedColumn(in element: XCUIElement) -> CGFloat? {
        guard let (bitmap, scale) = elementBitmap(element) else { return nil }
        let background = rgb(bitmap, 0, bitmap.pixelsHigh / 2)
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh where zip(rgb(bitmap, x, y), background).map({ abs($0 - $1) }).max() ?? 0 > 60 {
                return CGFloat(x) / scale
            }
        }
        return nil
    }

    /// The share of `element`'s screenshot in an accent blue: the system accent and the workspace's
    /// tint, not the grays and whites around them.
    func accentShare(of element: XCUIElement) -> Double {
        guard let (bitmap, _) = elementBitmap(element), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { return 0 }
        var accent = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                let pixel = rgb(bitmap, x, y)
                if pixel[2] >= 170, pixel[2] - pixel[0] >= 120, pixel[1] <= 170 { accent += 1 }
            }
        }
        return Double(accent) / Double(bitmap.pixelsWide * bitmap.pixelsHigh)
    }

    /// The mean color of `element`'s accent pixels (as `accentShare` counts them), to tell the
    /// board's tint (#007ACC) from the system accent (#007AFF); nil when it has none.
    func accentMean(of element: XCUIElement) -> [Double]? {
        guard let (bitmap, _) = elementBitmap(element) else { return nil }
        var sum = [0.0, 0.0, 0.0], count = 0.0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                let pixel = rgb(bitmap, x, y)
                guard pixel[2] >= 170, pixel[2] - pixel[0] >= 120, pixel[1] <= 170 else { continue }
                sum = zip(sum, pixel).map { $0 + Double($1) }; count += 1
            }
        }
        return count > 0 ? sum.map { $0 / count } : nil
    }

    /// The pixels in the trailing quarter of `element`'s screenshot that stand out from its
    /// background at its leading edge: a pull-down's chevron after its title.
    func trailingInk(of element: XCUIElement) -> Int {
        guard let (bitmap, _) = elementBitmap(element) else { return 0 }
        let background = rgb(bitmap, 0, bitmap.pixelsHigh / 2)
        var inked = 0
        for x in (bitmap.pixelsWide * 3 / 4)..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh where zip(rgb(bitmap, x, y), background).map({ abs($0 - $1) }).max() ?? 0 > 60 { inked += 1 }
        }
        return inked
    }

    /// The middle of `element`'s near-white pixels (a glyph drawn in white), as fractions of its
    /// width and height; nil when it draws none.
    func brightCentroid(of element: XCUIElement) -> CGPoint? {
        guard let (bitmap, _) = elementBitmap(element), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { return nil }
        var sumX = 0.0, sumY = 0.0, count = 0.0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh where rgb(bitmap, x, y).min() ?? 0 >= 225 {
                sumX += Double(x) + 0.5; sumY += Double(y) + 0.5; count += 1
            }
        }
        guard count > 0 else { return nil }
        return CGPoint(x: sumX / count / Double(bitmap.pixelsWide), y: sumY / count / Double(bitmap.pixelsHigh))
    }

    /// The pixels of `element`'s screenshot left of `column` points that stand out from its background.
    func inkedPixels(in element: XCUIElement, before column: CGFloat) -> Int {
        guard let (bitmap, scale) = elementBitmap(element) else { return 0 }
        let background = rgb(bitmap, 0, bitmap.pixelsHigh / 2)
        var inked = 0
        for x in 0..<min(bitmap.pixelsWide, Int((column - 2) * scale)) {
            for y in 0..<bitmap.pixelsHigh where zip(rgb(bitmap, x, y), background).map({ abs($0 - $1) }).max() ?? 0 > 60 { inked += 1 }
        }
        return inked
    }

    private func elementBitmap(_ element: XCUIElement) -> (NSBitmapImageRep, CGFloat)? {
        guard element.frame.width > 0,
              let image = element.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return (NSBitmapImageRep(cgImage: image), CGFloat(image.width) / element.frame.width)
    }

    private func rgb(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return [0, 0, 0] }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }
}
