import Foundation

extension LinuxUIFixture {
    // case-contract: test_task_rename_persists_and_rejects_blank_title | A rename waits for the real per-task operation lock, then persists across fresh CLI/XPC reads; rejecting a blank rename preserves the last valid title.
    func test_task_rename_persists_and_rejects_blank_title() throws {
        try launchApp()
        let id = try createTask("Before rename")
        let card = try waitFor("task-card-\(id)") { $0.name == "Before rename" }
        let barrier = try LinuxTaskOperationLockBarrier(fixture: self, taskID: id)
        try click(card, button: 3)
        let rename = try waitFor("rename-task-menu-item") { $0.name == "Rename…" }
        try attach("rename-task-context-menu")
        try attach("rename-task-context-menu-detail", elementID: "rename-task-menu-item")
        try click(rename)
        let titleField = try waitFor("rename-task-title-field")
        try attach("rename-task-editor")
        try click(titleField)
        try keys("ctrl+a")
        _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "After rename"])
        _ = try waitFor("rename-task-title-field") { $0.text == "After rename" }
        try click(waitFor("save-task-rename-button") { $0.enabled })
        try waitForPendingRename(taskID: id)
        _ = try waitFor("task-card-\(id)") { $0.name == "Before rename" }
        try assert(try cli(["task", "get", id])["title"] as? String == "Before rename", "Persistence changed with the real task-operation lock held")
        try barrier.release()
        _ = try waitFor("task-card-\(id)") { $0.name == "After rename" }
        let blank = try cliEnvelope(["task", "rename", id, "--title", " "], status: 2)
        try assert((blank["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "The bridge did not reject the blank title")
        try assert(try cli(["task", "get", id])["title"] as? String == "After rename", "A fresh CLI read lost the previous valid title")
        try attach("renamed-task")
    }

    // case-contract: test_task_title_is_selectable_and_matches_persisted_title | The conversation title has no copy button and its text is selectable: selecting and copying it places the task's exact persisted title on the pasteboard, including spaces, an ampersand and non-ASCII text, after a rename, and fresh CLI/XPC reads report the same title.
    func test_task_title_is_selectable_and_matches_persisted_title() throws {
        try launchApp()
        let id = try createTask("Before copy")
        let title = "Café & tea: ready ✓"
        _ = try cli(["task", "rename", id, "--title", title])
        try click(waitFor("task-card-\(id)") { $0.name == title })
        let header = try waitFor("task-view-title") { $0.text == title }
        try assert(try query("task-view-title-copy-button") == nil, "The task title should have no copy button")
        try click(header, firstWord: true)
        try keys("ctrl+c")
        let copiedWord = try command("/usr/bin/xclip", ["-selection", "clipboard", "-out"])
        try assert(String(decoding: copiedWord, as: UTF8.self) == "Café", "Selecting and copying the first word did not yield Café")
        try keys("ctrl+a", "ctrl+c")
        let copiedTitle = try command("/usr/bin/xclip", ["-selection", "clipboard", "-out"])
        try assert(String(decoding: copiedTitle, as: UTF8.self) == title, "Copy did not preserve the full title")
        try assert(try cli(["task", "get", id])["title"] as? String == title, "A fresh CLI read disagrees with the visible title")
        try attach("selected-task-title")
        try attach("selected-task-title-detail", elementID: "task-view-title")
    }
}

extension LinuxUIFixture {
    static let casesTaskTitle: [String: LinuxUICase] = [
        "test_task_rename_persists_and_rejects_blank_title": { try $0.test_task_rename_persists_and_rejects_blank_title() },
        "test_task_title_is_selectable_and_matches_persisted_title": { try $0.test_task_title_is_selectable_and_matches_persisted_title() },
    ]
}
