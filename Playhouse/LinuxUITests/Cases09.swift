import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases09.swift.
extension LinuxUIFixture {
    // case-contract: test_standalone_chat_legacy_hidden_task_migrates | A standalone chat left in the store as a hidden board task is converted once into its own model: it keeps its ID so the existing conversation transcript stays attached, keeps its provider session, carries its in-flight turn state across with the status message and progress report that explain it, is removed from the board so it never lists or resolves as a task, and reopening the chat returns that same migrated chat rather than creating a second one.
    func test_standalone_chat_legacy_hidden_task_migrates() throws {
        let legacyID = try seedLegacyStandaloneChatTask()
        try launchApp(defaultParent: fixture.parent.path)

        // The board renders from its own task-store query, so this is where a leftover hidden
        // task would actually surface as a card.
        try assert((try? waitFor("task-card-\(legacyID)", timeout: .seconds(3))) == nil,
                   "A chat migrated off the board must not render as a card.")
        try assert(try tasksFromBoardList().isEmpty, "The migrated chat must no longer be a board task.")
        try assertCLIError(try runCLI(["task", "get", legacyID], expectedStatus: 3), code: "not_found")

        let opened = try cli(["chat", "open"])
        try assert(opened["id"] as? String == legacyID, "The migrated chat must keep its ID so its existing transcript stays attached: \(opened)")
        try assert(opened["claudeSessionID"] as? String == "legacy-chat-session", "The chat's provider session must survive migration.")
        // The turn state must arrive with its explanation, not just the raw status.
        try assert(opened["status"] as? String == "In Progress", "status: \(opened)")
        try assert(opened["statusMessage"] as? String == "Carried from the legacy chat task.", "statusMessage: \(opened)")
        try assert(opened["progressType"] as? String == "searching", "progressType: \(opened)")
        try assert(opened["progressLabel"] as? String == "Searching", "progressLabel: \(opened)")
        try assert(opened["progressDetail"] as? String == "Looking into volcanoes", "progressDetail: \(opened)")

        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar")
        try attach("Migrated standalone chat")

        let reopened = try cli(["chat", "open"])
        try assert(reopened["id"] as? String == legacyID, "Migration must run once, not create a second chat.")
    }
}

extension LinuxUIFixture {
    static let cases09: [String: LinuxUICase] = [
        "test_standalone_chat_legacy_hidden_task_migrates": { try $0.test_standalone_chat_legacy_hidden_task_migrates() },
    ]
}
