import Foundation

/// Pull requests a task links by URL alone (`LinkedPullRequestRecord`): kept on the task
/// rather than a worktree, read from GitHub by URL, and moved onto a worktree once the
/// task has one of their repository on their head branch. Autopilot checks one out
/// (finding or cloning its repository under the repository suggestions folder) when it
/// needs to change it. A pull request whose head lives in a fork is shown and probed like
/// any other, but autopilot doesn't check it out.
extension BoardTaskManager {
    /// Records the pull request at `url` on the task without a worktree. Any GitHub pull
    /// request URL is accepted; its author and repository aren't checked. Linking the same
    /// pull request again keeps one record, and one a worktree of the task already holds
    /// isn't added again. When a started worktree is on its repository and head branch, it
    /// moves onto that worktree right away.
    package func linkPullRequest(_ id: UUID, url: String) async throws -> BoardTaskRecord {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LinkedPullRequestRecord.parse(url: trimmedURL) != nil else {
            throw BridgeCommandError(code: "invalid_argument", message: "Pass a GitHub pull request URL, for example https://github.com/owner/repo/pull/12.")
        }
        guard try requireTask(id).status != .done else {
            throw BridgeCommandError(code: "invalid_transition", message: "Pull requests can't be linked on a completed task.")
        }
        let executable = try pullRequestService.resolveExecutable()
        let details = try await pullRequestService.viewLinked(url: trimmedURL, executable: executable)
        // GitHub's URL is canonical, so another spelling of the same link matches it.
        guard let parsed = LinkedPullRequestRecord.parse(url: details.url) ?? LinkedPullRequestRecord.parse(url: trimmedURL) else {
            throw BridgeCommandError(code: "operation_failed", message: "GitHub returned a pull request URL Playhouse can't read: \(details.url)")
        }
        let linked = LinkedPullRequestRecord(
            url: details.url, number: details.number, repository: parsed.repository,
            headRefName: details.headRefName, baseRefName: details.baseRefName,
            isCrossRepository: details.isCrossRepository ?? false,
            isPullRequestMerged: details.isMerged, isPullRequestClosed: details.isClosed
        )
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard task.status != .done else {
                throw BridgeCommandError(code: "invalid_transition", message: "Pull requests can't be linked on a completed task.")
            }
            guard !task.repositoryWorktrees.contains(where: { Self.isSamePullRequest($0.pullRequestURL, linked.url) }) else { return }
            var records = task.linkedPullRequests
            if let index = records.firstIndex(where: { Self.isSamePullRequest($0.url, linked.url) }) {
                records[index] = linked
            } else {
                records.append(linked)
            }
            task.linkedPullRequests = records
            try await saveConfirmedMerges(linked.isPullRequestMerged ? [ConfirmedPullRequestMerge(linked)] : [], on: task)
            PlayhouseDiagnostics.record("task.pr.linked_by_url", fields: [
                "taskID": id.uuidString, "repository": linked.repository, "number": String(linked.number)
            ])
        }
        try await attachLinkedPullRequests(id)
        return try get(id)
    }

    /// Removes a pull request linked by URL alone from the task. One held by a worktree
    /// goes with that worktree (`task repository remove`), so it is refused here.
    package func unlinkPullRequest(_ id: UUID, url: String) async throws -> BoardTaskRecord {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            let records = task.linkedPullRequests
            guard records.contains(where: { Self.isSamePullRequest($0.url, trimmedURL) }) else {
                if task.repositoryWorktrees.contains(where: { Self.isSamePullRequest($0.pullRequestURL, trimmedURL) }) {
                    throw BridgeCommandError(code: "invalid_argument", message: "That pull request is held by one of the task's worktrees; remove the worktree with task repository remove instead.")
                }
                throw BridgeCommandError(code: "not_found", message: "This task has no pull request linked by URL at \(trimmedURL).")
            }
            task.linkedPullRequests = records.filter { !Self.isSamePullRequest($0.url, trimmedURL) }
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.pr.unlinked", fields: ["taskID": id.uuidString])
            return BoardTaskRecord(task: task)
        }
    }

    /// Moves each pull request linked by URL alone onto the task's started worktree of its
    /// repository whose checked-out branch is its head branch, so it has one record. A
    /// worktree already holding an open or merged pull request of another URL keeps it.
    /// A fork's pull request is never attached: its head branch lives in another repository,
    /// so a same-named branch here isn't its head. Best effort; returns whether any moved.
    @discardableResult
    package func attachLinkedPullRequests(_ id: UUID) async throws -> Bool {
        let task = try requireTask(id)
        guard task.status != .done, task.linkedPullRequests.contains(where: { !$0.isCrossRepository && $0.headRefName != nil }) else { return false }
        let candidates = task.repositoryWorktrees.filter { !$0.isPending && FileManager.default.fileExists(atPath: $0.worktreePath) }
        guard !candidates.isEmpty else { return false }
        let origins = await worktreeService.originRepositories(Array(Set(candidates.map(\.repositoryPath))))
        return try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            var worktrees = task.repositoryWorktrees
            var remaining: [LinkedPullRequestRecord] = []
            var retired: [RepositoryWorktreeRecord] = []
            for linked in task.linkedPullRequests {
                guard !linked.isCrossRepository, let head = linked.headRefName,
                      let index = worktrees.firstIndex(where: { record in
                          !record.isPending && record.branch == head
                              && origins[record.repositoryPath] == linked.repository.lowercased()
                              && (!record.hasPullRequest || Self.isSamePullRequest(record.pullRequestURL, linked.url)
                                  || (record.isPullRequestClosed && !record.isPullRequestMerged))
                      }) else {
                    remaining.append(linked)
                    continue
                }
                let record = worktrees[index]
                if record.hasPullRequest, !Self.isSamePullRequest(record.pullRequestURL, linked.url) { retired.append(record) }
                worktrees[index].pullRequestNumber = linked.number
                worktrees[index].pullRequestURL = linked.url
                worktrees[index].isPullRequestMerged = linked.isPullRequestMerged
                worktrees[index].isPullRequestClosed = linked.isPullRequestClosed
                worktrees[index].pullRequestSkippedHead = nil
                PlayhouseDiagnostics.record("task.pr.linked.attached", fields: [
                    "taskID": id.uuidString, "number": String(linked.number), "worktreePath": record.worktreePath
                ])
            }
            guard remaining.count != task.linkedPullRequests.count else { return false }
            task.repositoryWorktrees = worktrees
            task.linkedPullRequests = remaining
            retirePullRequests(retired, on: task)
            try await saveTaskContext(taskID: id)
            return true
        }
    }

    /// The review state of every open pull request the task links by URL alone, recording
    /// those GitHub reports merged or closed; closed ones are left out like a worktree's.
    package func reviewLinkedPullRequests(_ task: BoardTask, includeReviewThreads: Bool) async throws -> [PullRequestReviewState] {
        let records = task.linkedPullRequests.filter { !$0.isPullRequestClosed }
        guard !records.isEmpty else { return [] }
        let executable = try pullRequestService.resolveExecutable()
        let states = try await withThrowingTaskGroup(of: PullRequestReviewState.self) { group in
            for record in records {
                group.addTask {
                    try await PlayhousePullRequestService().reviewState(linked: record, executable: executable, includeReviewThreads: includeReviewThreads)
                }
            }
            var states: [PullRequestReviewState] = []
            for try await state in group { states.append(state) }
            return states.sorted { ($0.repositoryPath, $0.number) < ($1.repositoryPath, $1.number) }
        }
        try await recordLinkedPullRequestOutcomes(task.id, states: states)
        return states.filter { !$0.closed }
    }

    private func recordLinkedPullRequestOutcomes(_ id: UUID, states: [PullRequestReviewState]) async throws {
        let outcomes = states.filter { $0.merged || $0.closed }
        guard !outcomes.isEmpty else { return }
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            var confirmations: [ConfirmedPullRequestMerge] = []
            let current = task.linkedPullRequests
            let records = current.map { record in
                guard let state = outcomes.first(where: { $0.url == record.url }) else { return record }
                var record = record
                if state.merged {
                    record.isPullRequestMerged = true
                    confirmations.append(ConfirmedPullRequestMerge(state))
                }
                if state.closed { record.isPullRequestClosed = true }
                return record
            }
            if records != current { task.linkedPullRequests = records }
            if records != current || !confirmations.isEmpty {
                try await saveConfirmedMerges(confirmations, on: task)
            }
        }
    }

    /// Link-only pull requests a status read's answer leaves out (closed ones, and every
    /// one of a Done task), read from the task's records.
    package func recordedLinkedPullRequests(_ task: BoardTask, besides probed: [PullRequestReviewState]) -> [PullRequestReviewState] {
        task.linkedPullRequests.filter { record in !probed.contains { $0.url == record.url } }.map { record in
            var state = PullRequestReviewState(
                repositoryPath: record.repository, worktreePath: "", branch: record.headRefName ?? "",
                url: record.url, number: record.number, merged: record.isPullRequestMerged,
                mergeable: "UNKNOWN", headRefOid: nil, localHeadOid: nil, closed: record.isPullRequestClosed
            )
            state.linkOnly = true
            state.problem = record.autopilotProblem
            return state
        }
    }

    /// The link-only pull requests GitHub reports in conflict with their base, named by
    /// their repository ("owner/name"); `task pr conflicts` adds them to its check.
    package func linkedPullRequestConflicts(_ id: UUID) async throws -> [String] {
        let task = try requireTask(id)
        guard task.linkedPullRequests.contains(where: \.isOpen) else { return [] }
        return try await reviewLinkedPullRequests(task, includeReviewThreads: false)
            .filter(\.hasConflicts).map { "\($0.repositoryPath)#\($0.number)" }
    }

    /// Gives autopilot a worktree for each open link-only pull request, so it can push to
    /// them: the repository is found among those under the repository suggestions folder
    /// (by its origin's GitHub repository) or cloned there, a worktree checks out the pull
    /// request's existing head branch, and the pull request moves onto it. A failure (no
    /// access, a deleted branch, a fork) is recorded on the pull request, which stays
    /// linked by URL, and thrown. `urls` narrows it to those pull requests (a fix turn's
    /// red ones), so a green one elsewhere isn't cloned for nothing.
    package func checkOutLinkedPullRequests(_ id: UUID, settings: WorkspaceSettingsManager, urls: Set<String>? = nil) async throws {
        for linked in try requireTask(id).linkedPullRequests where linked.isOpen && (urls?.contains(linked.url) ?? true) {
            do {
                try await checkOutLinkedPullRequest(id, linked, settings: settings)
            } catch {
                let problem = "Autopilot couldn't check out pull request #\(linked.number) of \(linked.repository): \(error.localizedDescription)"
                try await setLinkedPullRequestProblem(id, url: linked.url, problem: problem)
                PlayhouseDiagnostics.record("task.pr.linked.checkout_failed", fields: [
                    "taskID": id.uuidString, "number": String(linked.number), "error": error.localizedDescription
                ])
                throw BridgeCommandError(code: "operation_failed", message: problem)
            }
        }
    }

    private func checkOutLinkedPullRequest(_ id: UUID, _ linked: LinkedPullRequestRecord, settings: WorkspaceSettingsManager) async throws {
        guard !linked.isCrossRepository else {
            throw BridgeCommandError(
                code: "invalid_transition",
                message: "its head branch is in a fork, which autopilot doesn't check out. Check the fork out yourself, or push to the pull request from it."
            )
        }
        guard let head = linked.headRefName, !head.isEmpty else {
            throw BridgeCommandError(code: "operation_failed", message: "GitHub didn't report its head branch.")
        }
        // A worktree already on the branch only needs the pull request moved onto it.
        if try await attachLinkedPullRequests(id), try !requireTask(id).linkedPullRequests.contains(where: { $0.url == linked.url }) { return }
        let repositoryPath = try await localRepository(for: linked.repository, taskID: id, settings: settings)
        PlayhouseDiagnostics.record("task.pr.linked.checkout", fields: [
            "taskID": id.uuidString, "number": String(linked.number), "repositoryPath": repositoryPath, "branch": head
        ])
        _ = try await addWorktree(id, repositoryPath: repositoryPath, branch: head, existingBranch: true, mergeTarget: linked.baseRefName)
        guard try !requireTask(id).linkedPullRequests.contains(where: { $0.url == linked.url }) else {
            throw BridgeCommandError(code: "operation_failed", message: "the worktree on '\(head)' in \(repositoryPath) isn't a checkout of \(linked.repository).")
        }
    }

    /// The local clone of the GitHub repository `repository` ("owner/name"): one of the
    /// task's repositories, else one under the repository suggestions folder, else a new
    /// clone made there with `gh repo clone`.
    private func localRepository(for repository: String, taskID id: UUID, settings: WorkspaceSettingsManager) async throws -> String {
        let wanted = repository.lowercased()
        let root = try settings.requireRepositoryRootFolder()
        let attached = try requireTask(id).repositoryWorktrees.map(\.repositoryPath)
        let scanned = await RepositoryScanner.scan(parent: root).map(\.path)
        var candidates: [String] = []
        for path in attached + scanned where !candidates.contains(path) { candidates.append(path) }
        let origins = await worktreeService.originRepositories(candidates)
        if let found = candidates.first(where: { origins[$0] == wanted }) { return found }
        let parts = repository.split(separator: "/").map(String.init)
        guard parts.count == 2 else {
            throw BridgeCommandError(code: "operation_failed", message: "'\(repository)' isn't a GitHub repository name.")
        }
        let destination = [parts[1], "\(parts[0])-\(parts[1])"]
            .map { root.appendingPathComponent($0, isDirectory: true).path }
            .first { !FileManager.default.fileExists(atPath: $0) }
        guard let destination else {
            throw BridgeCommandError(code: "operation_failed", message: "Neither \(parts[1]) nor \(parts[0])-\(parts[1]) is free in \(root.path) to clone \(repository) into.")
        }
        let executable = try pullRequestService.resolveExecutable()
        try await pullRequestService.clone(repository: repository, into: destination, executable: executable)
        PlayhouseDiagnostics.record("task.pr.linked.cloned", fields: ["taskID": id.uuidString, "repository": repository, "path": destination])
        return URL(fileURLWithPath: destination, isDirectory: true).standardizedFileURL.path
    }

    private func setLinkedPullRequestProblem(_ id: UUID, url: String, problem: String?) async throws {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            task.linkedPullRequests = task.linkedPullRequests.map { record in
                var record = record
                if record.url == url { record.autopilotProblem = problem }
                return record
            }
            try await saveTaskContext(taskID: id)
        }
    }

    /// Whether two pull request URLs name the same pull request: same repository
    /// (ignoring case) and number, whatever else the URLs carry.
    package static func isSamePullRequest(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        guard let left = LinkedPullRequestRecord.parse(url: lhs), let right = LinkedPullRequestRecord.parse(url: rhs) else { return lhs == rhs }
        return left.number == right.number && left.repository.lowercased() == right.repository.lowercased()
    }
}
