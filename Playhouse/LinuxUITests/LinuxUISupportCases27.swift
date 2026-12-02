import Foundation

/// Helpers only the Skills cases of Cases27 use.
extension LinuxUIFixture {
    /// The macOS suite's `realPath(_: String)`: the path with symlinks resolved and standardized.
    func resolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Clicks a screen point, as XCUITest's `XCUICoordinate.click()`.
    func click(atScreenX x: Int, y: Int) throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(x), String(y), "click", "1"])
    }

    /// Clicks a skill row, as XCUITest's `element.click()`. The pointer arrives on the row before
    /// the button goes down: a press synthesized in the same instant as the pointer's entry into
    /// a row, right after a click on another row re-rendered the gallery, never reaches GTK's
    /// button, which no person's click can hit.
    func clickSkillRow(_ name: String) throws {
        let row = try waitFor("skill-row-\(name)")
        try hover(row)
        Thread.sleep(forTimeInterval: 0.2)
        try click(row)
    }

    /// Types `text` into the focused control, as `type`, even when it starts with a dash
    /// (a SKILL.md starts with `---`, which xdotool would read as an option), and with each line
    /// break pressed as Return (xdotool types a newline as a linefeed key GTK's text view ignores).
    func typeLiteral(_ text: String) throws {
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { try keys("Return") }
            if !line.isEmpty { _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "--delay", "12", "--", String(line)]) }
        }
    }

    /// The composer's text (its accessible label on GTK), as the macOS `composer.value`.
    func composerText() -> String {
        ((try? query("message-composer")) ?? nil)?.label ?? ""
    }

    /// The visible rows `rowID` (several rows can share one identifier), top to bottom.
    func rows(_ rowID: String) throws -> [AccessibleElement] {
        try queryAll(rowID).filter { $0.width > 0 && $0.height > 0 }.sorted { $0.top < $1.top }
    }

    /// The row `rowID` that holds the element `childID`, as XCUITest's
    /// `matching(identifier:).containing(.any, identifier:)`.
    func row(_ rowID: String, containing childID: String) throws -> AccessibleElement? {
        guard let child = try query(childID) else { return nil }
        return try rows(rowID).first {
            child.midX >= $0.left && child.midX <= $0.right && child.midY >= $0.top && child.midY <= $0.bottom
        }
    }

    /// Answers the Codex fixture's question form when it shows, as the macOS cases' `answerQuestionIfAsked`.
    func answerFixtureQuestionIfAsked() throws {
        guard (try? waitFor("ai-question-form-title", timeout: .seconds(10))) != nil else { return }
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button"))
    }
}
