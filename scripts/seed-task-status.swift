import Foundation

// Compiled with scripts/task-store-seeding.swift. Puts tasks in a board column directly, as a
// finished turn would, so a test can arrange started and done tasks without running agents:
// seed-task-status <data-directory> <status> <task-id>...
@main
struct SeedTaskStatus {
    static let statuses = ["Backlog", "In Progress", "Blocked", "Waiting Response", "Review", "Done"]

    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 3, statuses.contains(arguments[1]) else {
            throw TaskStoreSeedError.unavailable("Use: seed-task-status <data-directory> <\(statuses.joined(separator: "|"))> <task-id>...")
        }
        let status = arguments[1]
        let taskIDs = Array(arguments.dropFirst(2))
        let store = try TaskStoreSeeding(dataDirectory: URL(fileURLWithPath: arguments[0], isDirectory: true))
        for taskID in taskIDs {
            guard try store.queryInt("SELECT count(*) FROM board_tasks WHERE upper(id) = upper(?)", [taskID]) == 1 else {
                throw TaskStoreSeedError.unavailable("No task \(taskID) in the store.")
            }
        }
        try store.write { revision in
            for taskID in taskIDs {
                try store.execute(
                    "UPDATE board_tasks SET statusRawValue = ?, revision = ? WHERE upper(id) = upper(?)",
                    [status, revision, taskID]
                )
            }
        }
        print("Seeded \(taskIDs.count) task(s) as \(status).")
    }
}
