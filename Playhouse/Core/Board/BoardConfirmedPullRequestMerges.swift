import Foundation

struct ConfirmedPullRequestMerge {
    let url: String?
    let number: Int
    let repository: String
    let targetBranch: String?

    init(url: String?, number: Int, repository: String, targetBranch: String?) {
        self.url = url
        self.number = number
        self.repository = repository
        self.targetBranch = targetBranch
    }

    init(_ state: PullRequestReviewState) {
        self.init(url: state.url, number: state.number, repository: state.repositoryPath, targetBranch: state.targetBranch)
    }

    init(_ record: LinkedPullRequestRecord) {
        self.init(url: record.url, number: record.number, repository: record.repository, targetBranch: record.baseRefName)
    }
}

extension BoardTaskManager {
    /// Called under the task operation lock, with evidence from GitHub or a successful
    /// direct merge. The ledger survives retiring, reattaching and unlinking a PR.
    func saveConfirmedMerges(_ merges: [ConfirmedPullRequestMerge], on task: BoardTask) async throws {
        let previous = task.confirmedPullRequestMergesData
        var recorded = previous.flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        var events: [PlayhouseEvent] = []
        for merge in merges {
            let parsed = merge.url.flatMap(LinkedPullRequestRecord.parse(url:))
            let repository = parsed?.repository ?? merge.repository
            let host = merge.url.flatMap { URL(string: $0)?.host?.lowercased() } ?? "github.com"
            let identity = "\(host)/\(repository.lowercased())/pull/\(merge.number)"
            guard recorded.insert(identity).inserted else { continue }
            events.append(PlayhouseEvent(name: PlayhouseEventName.pullRequestMerged, payload: [
                "taskID": .string(task.id.uuidString),
                "url": merge.url.map(BridgeValue.string) ?? .null,
                "repository": .string(repository),
                "number": .integer(merge.number),
                "targetBranch": merge.targetBranch.map(BridgeValue.string) ?? .null
            ]))
        }
        if !events.isEmpty {
            task.confirmedPullRequestMergesData = try JSONEncoder().encode(recorded.sorted())
        }
        guard modelContext.hasChanges else { return }
        do {
            try await saveTaskContext(taskID: task.id)
        } catch {
            task.confirmedPullRequestMergesData = previous
            throw error
        }
        for event in events { PlayhouseEvents.publish(event) }
    }
}
