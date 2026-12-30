import Foundation
import GRDBSQLite

package enum GitHubPullRequestManager {
    package struct PullRequest: Decodable, Sendable {
        package let number: Int
        package let url: String
        package let baseRefName: String?

        package init(number: Int, url: String, baseRefName: String?) {
            self.number = number
            self.url = url
            self.baseRefName = baseRefName
        }
    }

    private struct PullRequestState: Decodable {
        let url: String?
        let baseRefName: String?
        let mergedAt: String?
    }

    /// A pull request as `gh pr list --state all` or `gh pr view <url>` reports it.
    package struct PullRequestDetails: Decodable, Sendable {
        package let number: Int
        package let url: String
        /// OPEN, MERGED or CLOSED.
        package let state: String
        package let headRefName: String?
        package let baseRefName: String?

        package var isMerged: Bool { state.uppercased() == "MERGED" }
        package var isClosed: Bool { state.uppercased() == "CLOSED" }

        package init(number: Int, url: String, state: String, headRefName: String?, baseRefName: String? = nil) {
            self.number = number
            self.url = url
            self.state = state
            self.headRefName = headRefName
            self.baseRefName = baseRefName
        }
    }

    /// A pull request as `gh pr view <url>` reports it for a link by URL alone: also its
    /// base branch and whether its head lives in another repository (a fork).
    package struct LinkedPullRequestDetails: Decodable, Sendable {
        package let number: Int
        package let url: String
        package let state: String
        package let headRefName: String?
        package let baseRefName: String?
        package let isCrossRepository: Bool?

        package var isMerged: Bool { state.uppercased() == "MERGED" }
        package var isClosed: Bool { state.uppercased() == "CLOSED" }
    }

    private struct PullRequestReviewResponse: Decodable {
        let mergedAt: String?
        let mergeable: String?
        let headRefOid: String?
        let url: String?
        let baseRefName: String?
        let statusCheckRollup: [CheckRollupItem]?
        let state: String?
    }

    /// One entry of `statusCheckRollup`: a check run (`status`/`conclusion`) or a
    /// commit status context (`state`).
    private struct CheckRollupItem: Decodable {
        let name: String?
        let context: String?
        let status: String?
        let conclusion: String?
        let state: String?
        let workflowName: String?
        let startedAt: String?
        let completedAt: String?
        let createdAt: String?
        let typename: String?

        enum CodingKeys: String, CodingKey {
            case name, context, status, conclusion, state, workflowName, startedAt, completedAt, createdAt
            case typename = "__typename"
        }

        /// The key GitHub's badge groups reruns by: a check run's name within its
        /// workflow, or a status context's name.
        var identity: String {
            if typename == "StatusContext" || (name == nil && context != nil) {
                return "context\u{0}\(context ?? "")"
            }
            return "run\u{0}\(workflowName ?? "")\u{0}\(name ?? "")"
        }

        /// When this run started or was reported; nil when the rollup gave no usable time.
        var timestamp: Date? {
            for value in [startedAt, createdAt, completedAt] {
                if let value, !value.isEmpty, let date = ISO8601DateFormatter().date(from: value),
                   date.timeIntervalSince1970 > 946_684_800 { return date }  // queued runs report 0001-01-01
            }
            return nil
        }
    }

    private struct ReviewThreadsResponse: Decodable {
        struct DataPayload: Decodable { let repository: Repository? }
        struct Repository: Decodable { let pullRequest: PullRequest? }
        struct PullRequest: Decodable { let reviewThreads: Threads }
        struct Threads: Decodable { let nodes: [Thread] }
        struct Thread: Decodable { let isResolved: Bool }
        let data: DataPayload?
    }

    /// How long a pushed head may show no checks at all before that counts as a
    /// repository without CI rather than checks GitHub hasn't registered yet.
    package static let checksRegistrationGrace: TimeInterval = 180

    package static func reviewState(_ record: RepositoryWorktreeRecord, executable: String, includeReviewThreads: Bool = false) throws -> PullRequestReviewState {
        guard let number = record.pullRequestNumber else {
            throw BridgeCommandError(code: "invalid_transition", message: "This repository has no linked pull request.")
        }
        return try inGhDirectory(for: record) { directory in
            try reviewState(record, number: number, directory: directory, executable: executable, includeReviewThreads: includeReviewThreads)
        }
    }

    private static func reviewState(_ record: RepositoryWorktreeRecord, number: Int, directory: String, executable: String, includeReviewThreads: Bool) throws -> PullRequestReviewState {
        let result = try run(executable, ["pr", "view", selector(number, record: record, directory: directory), "--json", "mergedAt,mergeable,headRefOid,statusCheckRollup,state,url,baseRefName"], directory: directory)
        let response = try JSONDecoder().decode(PullRequestReviewResponse.self, from: Data(result.utf8))
        let localHead: String?
        var localHeadCommittedAt: Date?
        if directory != record.worktreePath {
            // No readable checkout: nothing local can be unpushed, as for a pull request linked by URL alone.
            localHead = response.headRefOid
        } else if response.headRefOid != nil {
            let git = try PlayhouseProcessRunner.run(executable: "/usr/bin/git", arguments: ["log", "-1", "--format=%H%n%ct", "HEAD"], directory: record.worktreePath)
            guard git.status == 0 else {
                throw BridgeCommandError(code: "operation_failed", message: "Couldn't inspect the local head for pull request #\(number).")
            }
            let lines = (String(data: git.stdout, encoding: .utf8) ?? "").split(whereSeparator: \.isNewline).map(String.init)
            localHead = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            localHeadCommittedAt = lines.dropFirst().first.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        } else {
            localHead = nil
        }
        let checks = summarizeChecks(
            response.statusCheckRollup ?? [],
            headRecentlyCommitted: localHeadCommittedAt.map { Date().timeIntervalSince($0) < checksRegistrationGrace } ?? false
        )
        let unresolvedThreads = includeReviewThreads && response.mergedAt == nil
            ? try unresolvedReviewThreadCount(url: response.url ?? record.pullRequestURL, number: number, directory: directory, executable: executable)
            : nil
        return PullRequestReviewState(
            repositoryPath: record.repositoryPath, worktreePath: record.worktreePath, branch: record.branch,
            url: response.url ?? record.pullRequestURL, number: number,
            merged: response.mergedAt != nil, mergeable: response.mergeable ?? "UNKNOWN",
            headRefOid: response.headRefOid, localHeadOid: localHead,
            checks: checks.state, failingChecks: checks.failing,
            unresolvedReviewThreads: unresolvedThreads,
            closed: response.state == "CLOSED", targetBranch: response.baseRefName ?? record.mergeTarget
        )
    }

    /// Where `gh` runs for a pull request read by URL alone: no checkout is needed, and
    /// none is a repository `gh` could mistake for the pull request's.
    package static var checkoutFreeDirectory: String { FileManager.default.temporaryDirectory.path }

    /// The review state of a pull request linked by URL alone, read from GitHub by URL.
    /// With no local checkout, the local head is GitHub's, so nothing reads as unpushed.
    package static func reviewState(linked record: LinkedPullRequestRecord, executable: String, includeReviewThreads: Bool = false) throws -> PullRequestReviewState {
        let directory = checkoutFreeDirectory
        let result = try run(executable, ["pr", "view", record.url, "--json", "mergedAt,mergeable,headRefOid,statusCheckRollup,state,url,baseRefName"], directory: directory)
        let response = try JSONDecoder().decode(PullRequestReviewResponse.self, from: Data(result.utf8))
        let checks = summarizeChecks(response.statusCheckRollup ?? [], headRecentlyCommitted: false)
        let unresolvedThreads = includeReviewThreads && response.mergedAt == nil && response.state != "CLOSED"
            ? try unresolvedReviewThreadCount(url: record.url, number: record.number, directory: directory, executable: executable)
            : nil
        var state = PullRequestReviewState(
            repositoryPath: record.repository, worktreePath: "", branch: record.headRefName ?? "",
            url: record.url, number: record.number,
            merged: response.mergedAt != nil, mergeable: response.mergeable ?? "UNKNOWN",
            headRefOid: response.headRefOid, localHeadOid: response.headRefOid,
            checks: checks.state, failingChecks: checks.failing,
            unresolvedReviewThreads: unresolvedThreads,
            closed: response.state == "CLOSED", targetBranch: response.baseRefName ?? record.baseRefName
        )
        state.linkOnly = true
        state.problem = record.autopilotProblem
        return state
    }

    /// The pull request at `url`, read by URL alone for `task pr link --url`.
    package static func viewLinked(url: String, executable: String) throws -> LinkedPullRequestDetails {
        let result = try run(executable, ["pr", "view", url, "--json", "number,url,state,headRefName,baseRefName,isCrossRepository"], directory: checkoutFreeDirectory)
        return try JSONDecoder().decode(LinkedPullRequestDetails.self, from: Data(result.utf8))
    }

    static func confirmedMerge(linked record: LinkedPullRequestRecord, executable: String) throws -> ConfirmedPullRequestMerge? {
        let result = try run(executable, ["pr", "view", record.url, "--json", "mergedAt,url,baseRefName"], directory: checkoutFreeDirectory)
        let state = try JSONDecoder().decode(PullRequestState.self, from: Data(result.utf8))
        guard state.mergedAt != nil else { return nil }
        return ConfirmedPullRequestMerge(url: state.url ?? record.url, number: record.number,
                                         repository: record.repository, targetBranch: state.baseRefName ?? record.baseRefName)
    }

    /// Clones the GitHub repository ("owner/name") into `destination` with `gh repo clone`,
    /// which uses the protocol and credentials `gh` is set up with.
    package static func clone(repository: String, into destination: String, executable: String) throws {
        let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
        _ = try run(executable, ["repo", "clone", repository, destination], directory: parent)
    }

    /// A rerun adds a rollup entry beside the old one; GitHub's badge counts only the
    /// latest per check. Without timestamps the later rollup entry wins.
    private static func latestChecks(_ items: [CheckRollupItem]) -> [CheckRollupItem] {
        var latest: [String: (index: Int, item: CheckRollupItem)] = [:]
        for (index, item) in items.enumerated() {
            if let current = latest[item.identity] {
                if let new = item.timestamp, let old = current.item.timestamp, new < old { continue }
            }
            latest[item.identity] = (index, item)
        }
        return latest.values.sorted { $0.index < $1.index }.map(\.item)
    }

    /// Failure outranks pending, which outranks success, as on GitHub's own badge.
    /// A head with no checks yet is pending while GitHub may still register them.
    private static func summarizeChecks(_ items: [CheckRollupItem], headRecentlyCommitted: Bool) -> (state: PullRequestChecksState, failing: [String]) {
        guard !items.isEmpty else { return (headRecentlyCommitted ? .pending : .none, []) }
        let items = latestChecks(items)
        let failingConclusions: Set<String> = ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "ERROR"]
        var failing: [String] = []
        var pending = false
        for item in items {
            let label = item.name ?? item.context ?? "check"
            if let state = item.state?.uppercased() {
                if ["FAILURE", "ERROR"].contains(state) { failing.append(label) }
                else if ["PENDING", "EXPECTED"].contains(state) { pending = true }
            } else if item.status?.uppercased() != "COMPLETED" {
                pending = true
            } else if failingConclusions.contains(item.conclusion?.uppercased() ?? "") {
                failing.append(label)
            }
        }
        if !failing.isEmpty { return (.failure, Array(Set(failing)).sorted()) }
        return (pending ? .pending : .success, [])
    }

    /// Unresolved review threads are the PR comments that can be replied to and
    /// resolved; GitHub exposes them only through GraphQL.
    private static func unresolvedReviewThreadCount(url pullRequestURL: String?, number: Int, directory: String, executable: String) throws -> Int {
        guard let url = pullRequestURL.flatMap(URL.init(string:)) else {
            throw BridgeCommandError(code: "operation_failed", message: "Pull request #\(number) has no URL to read its review threads from.")
        }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2 else {
            throw BridgeCommandError(code: "operation_failed", message: "Couldn't read the repository of pull request #\(number) from \(url.absoluteString).")
        }
        let query = "query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { reviewThreads(first: 100) { nodes { isResolved } } } } }"
        let result = try run(executable, [
            "api", "graphql", "-f", "query=\(query)",
            "-f", "owner=\(components[0])", "-f", "name=\(components[1])", "-F", "number=\(number)"
        ], directory: directory)
        let response = try JSONDecoder().decode(ReviewThreadsResponse.self, from: Data(result.utf8))
        guard let threads = response.data?.repository?.pullRequest?.reviewThreads.nodes else {
            throw BridgeCommandError(code: "operation_failed", message: "GitHub didn't return the review threads of pull request #\(number).")
        }
        return threads.filter { !$0.isResolved }.count
    }

    package static func resolveExecutable() throws -> String {
        let paths = (PlayhouseProcessEnvironment.current["PATH"] ?? "").split(separator: ":").map {
            URL(fileURLWithPath: String($0)).appendingPathComponent("gh").path
        } + ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw BridgeCommandError(code: "operation_failed", message: "GitHub CLI (gh) isn't available. Install GitHub CLI and try again.")
        }
        return path
    }

    package static func findOpen(_ record: RepositoryWorktreeRecord, executable: String) throws -> PullRequest? {
        let result = try inGhDirectory(for: record) { directory in
            try run(executable, ["pr", "list", "--head", record.branch, "--state", "open", "--json", "number,url,baseRefName", "--limit", "1"], directory: directory)
        }
        guard let pullRequest = try JSONDecoder().decode([PullRequest].self, from: Data(result.utf8)).first else {
            return nil
        }
        if let mergeTarget = configuredMergeTarget(for: record) {
            guard let baseRefName = pullRequest.baseRefName else {
                throw BridgeCommandError(
                    code: "operation_failed",
                    message: "GitHub couldn't confirm the base branch of the existing pull request for \(record.branch). Its configured merge target is \(mergeTarget)."
                )
            }
            guard baseRefName == mergeTarget else {
                throw BridgeCommandError(
                    code: "invalid_transition",
                    message: "An open pull request for \(record.branch) targets \(baseRefName), but this repository is configured to merge into \(mergeTarget). The existing pull request was left unchanged."
                )
            }
        }
        return pullRequest
    }

    /// The pull request GitHub has for `branch` in any state: an open one first, then a
    /// merged one, then the most recent closed one. Nil when the branch has none.
    package static func find(branch: String, record: RepositoryWorktreeRecord, executable: String) throws -> PullRequestDetails? {
        let result = try inGhDirectory(for: record) { directory in
            try run(executable, ["pr", "list", "--head", branch, "--state", "all", "--json", "number,url,state,headRefName,baseRefName", "--limit", "20"], directory: directory)
        }
        let pullRequests = try JSONDecoder().decode([PullRequestDetails].self, from: Data(result.utf8))
        return pullRequests.first { $0.state.uppercased() == "OPEN" }
            ?? pullRequests.first(where: \.isMerged)
            ?? pullRequests.first
    }

    /// The pull request at `url`, read in the worktree's repository.
    package static func view(url: String, record: RepositoryWorktreeRecord, executable: String) throws -> PullRequestDetails {
        let result = try inGhDirectory(for: record) { directory in
            try run(executable, ["pr", "view", url, "--json", "number,url,state,headRefName,baseRefName"], directory: directory)
        }
        return try JSONDecoder().decode(PullRequestDetails.self, from: Data(result.utf8))
    }

    package static func create(_ record: RepositoryWorktreeRecord, title: String, body: String, executable: String) throws -> PullRequest {
        var arguments = ["pr", "create", "--title", title, "--body", body, "--head", record.branch]
        if let mergeTarget = configuredMergeTarget(for: record) {
            arguments += ["--base", mergeTarget]
        }
        let result = try run(executable, arguments, directory: ghDirectory(for: record))
        guard let url = result.split(whereSeparator: \.isNewline).last.map(String.init),
              URL(string: url)?.host != nil,
              let number = URL(string: url)?.pathComponents.last.flatMap(Int.init) else {
            throw BridgeCommandError(code: "operation_failed", message: "GitHub CLI created a pull request but did not return its number and URL.")
        }
        return PullRequest(number: number, url: url, baseRefName: nil)
    }

    private static func configuredMergeTarget(for record: RepositoryWorktreeRecord) -> String? {
        guard let mergeTarget = record.mergeTarget?.trimmingCharacters(in: .whitespacesAndNewlines),
              !mergeTarget.isEmpty else {
            return nil
        }
        return mergeTarget
    }

    private struct RepositoryMergeMethods: Decodable {
        let squashMergeAllowed: Bool?
        let mergeCommitAllowed: Bool?
        let rebaseMergeAllowed: Bool?
    }

    /// Merges the PR with the first method the repository allows (squash, then a
    /// merge commit, then rebase). The task branch and worktree are kept.
    /// `headOid` pins the merge to the commit autopilot saw green: GitHub refuses it
    /// if anything was pushed since.
    package static func merge(_ record: RepositoryWorktreeRecord, headOid: String, executable: String) throws -> String {
        guard let number = record.pullRequestNumber else {
            throw BridgeCommandError(code: "invalid_transition", message: "This repository has no linked pull request.")
        }
        let directory = ghDirectory(for: record)
        // Outside a checkout `gh` needs the repository named.
        let repository = directory == checkoutFreeDirectory ? record.pullRequestURL.flatMap(repositorySlug).map { [$0] } ?? [] : []
        let allowed = try JSONDecoder().decode(
            RepositoryMergeMethods.self,
            from: Data(run(executable, ["repo", "view"] + repository + ["--json", "squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed"], directory: directory).utf8)
        )
        let method: String
        if allowed.squashMergeAllowed != false { method = "squash" }
        else if allowed.mergeCommitAllowed != false { method = "merge" }
        else if allowed.rebaseMergeAllowed != false { method = "rebase" }
        else {
            throw BridgeCommandError(code: "operation_failed", message: "The repository of pull request #\(number) allows no merge method.")
        }
        _ = try run(executable, ["pr", "merge", selector(number, record: record, directory: directory), "--\(method)", "--match-head-commit", headOid], directory: directory)
        return method
    }

    static func confirmedMerge(_ record: RepositoryWorktreeRecord, executable: String) throws -> ConfirmedPullRequestMerge? {
        guard let number = record.pullRequestNumber else { return nil }
        let result = try inGhDirectory(for: record) { directory in
            try run(executable, ["pr", "view", selector(number, record: record, directory: directory), "--json", "mergedAt,url,baseRefName"], directory: directory)
        }
        let state = try JSONDecoder().decode(PullRequestState.self, from: Data(result.utf8))
        guard state.mergedAt != nil else { return nil }
        return ConfirmedPullRequestMerge(url: state.url ?? record.pullRequestURL, number: number,
                                         repository: record.repositoryPath, targetBranch: state.baseRefName ?? record.mergeTarget)
    }

    /// Where `gh` runs for a worktree's pull request: the worktree while git can read it, else
    /// its repository, which has the same remotes, so a worktree that is missing or that git
    /// lost track of doesn't fail every pull request request.
    private static func ghDirectory(for record: RepositoryWorktreeRecord) -> String {
        if PlayhouseWorktreeManager.hasWorkingGitLink(record.worktreePath) { return record.worktreePath }
        if PlayhouseWorktreeManager.hasWorkingGitLink(record.repositoryPath) { return record.repositoryPath }
        return checkoutFreeDirectory
    }

    /// Runs the read `body` in the directory `gh` uses for the worktree's pull request. A worktree
    /// folder deleted (or unlinked from Git) after that choice fails whatever then starts in it, so
    /// a failed read is retried once from the directory chosen again when that choice changed, as
    /// if the folder had been missing from the start.
    /// Creating and merging aren't retried: a second attempt could act twice.
    private static func inGhDirectory<T>(for record: RepositoryWorktreeRecord, _ body: (String) throws -> T) throws -> T {
        let directory = ghDirectory(for: record)
        do {
            return try body(directory)
        } catch {
            let again = ghDirectory(for: record)
            guard again != directory else { throw error }
            return try body(again)
        }
    }

    /// The pull request as `gh` names it from `directory`: its number in a checkout, its URL outside one.
    private static func selector(_ number: Int, record: RepositoryWorktreeRecord, directory: String) -> String {
        directory == checkoutFreeDirectory ? record.pullRequestURL ?? String(number) : String(number)
    }

    /// "owner/name" of a GitHub pull request URL.
    private static func repositorySlug(_ url: String) -> String? {
        let components = URL(string: url)?.pathComponents.filter { $0 != "/" } ?? []
        return components.count >= 2 ? "\(components[0])/\(components[1])" : nil
    }

    static func closeIfOpen(url: String, executable: String) throws -> (merged: Bool, base: String?) {
        struct Status: Decodable {
            let state: String
            let baseRefName: String?
        }
        let result = try run(executable, ["pr", "view", url, "--json", "state,baseRefName"], directory: checkoutFreeDirectory)
        let status = try JSONDecoder().decode(Status.self, from: Data(result.utf8))
        switch status.state {
        case "MERGED": return (true, status.baseRefName)
        case "CLOSED": return (false, nil)
        case "OPEN":
            _ = try run(executable, ["pr", "close", url], directory: checkoutFreeDirectory)
            return (false, nil)
        default: throw PlayhouseManagerError.invalidTransition("Unknown pull request state for \(url).")
        }
    }

    private static func run(_ executable: String, _ arguments: [String], directory: String) throws -> String {
        let result: PlayhouseProcessResult
        // A quarantined test fixture script runs through its interpreter.
        let command = ConversationProviderFixture.launchCommand(executable: executable, arguments: arguments)
        do {
            result = try PlayhouseProcessRunner.run(
                executable: command.executable,
                arguments: command.arguments,
                directory: directory
            )
        } catch {
            throw BridgeCommandError(code: "operation_failed", message: "Couldn't start GitHub CLI: \(error.localizedDescription)")
        }
        let text = String(data: result.stdout, encoding: .utf8) ?? ""
        guard result.status == 0 else {
            let detail = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let guidance = detail.localizedCaseInsensitiveContains("auth") || detail.localizedCaseInsensitiveContains("login")
                ? "GitHub CLI isn't authorized. Run `gh auth login` in Terminal, then try again. "
                : "GitHub CLI couldn't complete the request. "
            throw BridgeCommandError(code: "operation_failed", message: guidance + (detail.isEmpty ? "Exit status \(result.status)." : detail))
        }
        return text
    }
}

/// The combined CI state of a pull request's head commit. `none` is a head with
/// no checks at all (past the registration grace), which reads as green and, in
/// merge mode, merges.
package enum PullRequestChecksState: String, Codable, Sendable {
    case success, failure, pending, none
}

/// The colour a linked PR number shows on its task card.
package enum PullRequestHealth: String, Codable, Sendable {
    case green, red, pending, merged, closed
}

package struct PullRequestReviewState: Codable, Sendable {
    package let repositoryPath: String
    /// The worktree whose pull request this is; a task may hold several worktrees
    /// of one repository, each with its own pull request.
    package let worktreePath: String
    package let branch: String
    package let url: String?
    package let number: Int
    package let merged: Bool
    package let targetBranch: String?
    /// Closed without merging on GitHub; nothing is left to review or merge.
    package let closed: Bool
    package let mergeable: String
    package let headRefOid: String?
    package let localHeadOid: String?
    package let hasConflicts: Bool
    package let checks: PullRequestChecksState
    package let failingChecks: [String]
    /// Nil unless the probe asked for review threads (autopilot tasks only).
    package let unresolvedReviewThreads: Int?
    package let health: PullRequestHealth
    /// Set on a status read's full listing (`task pr status`) for a pull request of a
    /// worktree the task retired (renew); such entries are read from the task's
    /// records, not probed, and nothing acts on them.
    package var past: Bool? = nil
    /// Set for a pull request linked by URL alone, which no worktree of the task has
    /// checked out: `repositoryPath` is then its GitHub repository ("owner/name"),
    /// `worktreePath` is empty and `branch` is its head branch.
    package var linkOnly: Bool? = nil
    /// Why autopilot couldn't check a link-only pull request out (`linkOnly`), if it tried and failed.
    package var problem: String? = nil

    package init(
        repositoryPath: String, worktreePath: String, branch: String, url: String?, number: Int, merged: Bool, mergeable: String, headRefOid: String?, localHeadOid: String?,
        checks: PullRequestChecksState = .none, failingChecks: [String] = [], unresolvedReviewThreads: Int? = nil, closed: Bool = false, targetBranch: String? = nil
    ) {
        self.repositoryPath = repositoryPath
        self.worktreePath = worktreePath
        self.branch = branch
        self.url = url
        self.number = number
        self.merged = merged
        self.targetBranch = targetBranch
        self.closed = closed && !merged
        self.mergeable = mergeable
        self.headRefOid = headRefOid
        self.localHeadOid = localHeadOid
        self.checks = checks
        self.failingChecks = failingChecks
        self.unresolvedReviewThreads = unresolvedReviewThreads
        if merged { health = .merged }
        else if self.closed { health = .closed }
        else if checks == .failure || mergeable == "CONFLICTING" { health = .red }
        else if checks == .pending { health = .pending }
        else { health = .green }
        hasConflicts = !merged && mergeable == "CONFLICTING"
    }
}

extension PullRequestMode {
    package static func parse(_ value: String) throws -> PullRequestMode {
        guard let mode = PullRequestMode(rawValue: value.lowercased()) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Unknown pull request mode '\(value)'. Valid modes: manual, pr, autopilot, merge.")
        }
        return mode
    }
}

/// The `task.pr.autopilot` command's result. `action` is inactive, merged (every
/// PR is merged, by merge mode or before), green, pending, stalled (moved to
/// Waiting Response), or fixed (a fix turn ran).
package struct PullRequestAutopilotOutcome: Codable, Sendable {
    package let action: String
    package let states: [PullRequestReviewState]
    package let taskStatus: String
    package let reason: String?
    /// The PRs this pass merged (merge mode); nil when it merged none.
    package var mergedPullRequests: [Int]? = nil
    /// True when the pass was inactive because the Review task has no linked
    /// pull request, which no later pass can change by itself.
    package var noPullRequest: Bool? = nil

    package init(action: String, states: [PullRequestReviewState], taskStatus: String, reason: String?, mergedPullRequests: [Int]? = nil, noPullRequest: Bool? = nil) {
        self.action = action
        self.states = states
        self.taskStatus = taskStatus
        self.reason = reason
        self.mergedPullRequests = mergedPullRequests
        self.noPullRequest = noPullRequest
    }
}

/// What the review sync did to one PR-linked repository: pr-merged, no-remote,
/// no-remote-branch, up-to-date, pushed, merged-and-pushed, or resolved-and-pushed.
package struct TaskBranchSyncResult: Codable, Sendable {
    package let repositoryPath: String
    package let action: String

    package init(repositoryPath: String, action: String) {
        self.repositoryPath = repositoryPath
        self.action = action
    }
}

/// The `task.pr.sync` command's result: per-repository actions, or
/// `skipped == "turn-active"` when an active turn owns the worktree.
package struct PullRequestSyncOutcome: Codable, Sendable {
    package let records: [TaskBranchSyncResult]
    package let skipped: String?

    package init(records: [TaskBranchSyncResult], skipped: String?) {
        self.records = records
        self.skipped = skipped
    }
}

package struct PlayhousePullRequestService {

    /// Records which `gh` binary each operation runs, for diagnosing PATH and sign-in
    /// problems. Arguments are left out: they can carry pull request titles and bodies.
    private func recordStarted(_ operation: String, executable: String) async {
        await PlayhouseDiagnostics.record("github.cli.started", fields: ["operation": operation, "executable": executable])
    }

    package func resolveExecutable() throws -> String {
        try GitHubPullRequestManager.resolveExecutable()
    }

    package func findOpen(_ record: RepositoryWorktreeRecord, executable: String) async throws -> GitHubPullRequestManager.PullRequest? {
        await recordStarted("findOpen", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.findOpen(record, executable: executable)
        }
    }

    package func create(
        _ record: RepositoryWorktreeRecord,
        title: String,
        body: String,
        executable: String
    ) async throws -> GitHubPullRequestManager.PullRequest {
        await recordStarted("create", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.create(record, title: title, body: body, executable: executable)
        }
    }

    package func find(branch: String, record: RepositoryWorktreeRecord, executable: String) async throws -> GitHubPullRequestManager.PullRequestDetails? {
        await recordStarted("find", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.find(branch: branch, record: record, executable: executable)
        }
    }

    package func view(url: String, record: RepositoryWorktreeRecord, executable: String) async throws -> GitHubPullRequestManager.PullRequestDetails {
        await recordStarted("view", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.view(url: url, record: record, executable: executable)
        }
    }

    /// Returns whether the PR was merged instead of closed.
    package func closeIfOpen(url: String, executable: String) async throws -> (merged: Bool, base: String?) {
        try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.closeIfOpen(url: url, executable: executable)
        }
    }

    package func viewLinked(url: String, executable: String) async throws -> GitHubPullRequestManager.LinkedPullRequestDetails {
        await recordStarted("viewLinked", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.viewLinked(url: url, executable: executable)
        }
    }

    package func reviewState(linked record: LinkedPullRequestRecord, executable: String, includeReviewThreads: Bool = false) async throws -> PullRequestReviewState {
        await recordStarted("reviewStateLinked", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.reviewState(linked: record, executable: executable, includeReviewThreads: includeReviewThreads)
        }
    }

    func confirmedMerge(linked record: LinkedPullRequestRecord, executable: String) async throws -> ConfirmedPullRequestMerge? {
        await recordStarted("isMergedLinked", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.confirmedMerge(linked: record, executable: executable)
        }
    }

    package func clone(repository: String, into destination: String, executable: String) async throws {
        await recordStarted("clone", executable: executable)
        try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.clone(repository: repository, into: destination, executable: executable)
        }
    }

    package func merge(_ record: RepositoryWorktreeRecord, headOid: String, executable: String) async throws -> String {
        await recordStarted("merge", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.merge(record, headOid: headOid, executable: executable)
        }
    }

    func confirmedMerge(_ record: RepositoryWorktreeRecord, executable: String) async throws -> ConfirmedPullRequestMerge? {
        await recordStarted("isMerged", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.confirmedMerge(record, executable: executable)
        }
    }

    package func reviewState(_ record: RepositoryWorktreeRecord, executable: String, includeReviewThreads: Bool = false) async throws -> PullRequestReviewState {
        await recordStarted("reviewState", executable: executable)
        return try await PlayhouseBackgroundOperation.run {
            try GitHubPullRequestManager.reviewState(record, executable: executable, includeReviewThreads: includeReviewThreads)
        }
    }
}

package enum PlayhouseManagerError: LocalizedError {
    case invalidTitle
    case taskNotFound(UUID)
    case invalidStatus(String)
    case noWorkspaceRoots
    case unavailableWorkspaceRoot(String)
    case invalidParentFolder(String)
    case invalidMessage
    case repositoryAssigned(String)
    case branchAssigned(branch: String, taskTitle: String)
    case invalidTransition(String)
    case unmergedPullRequests([Int])
    case uncommittedChanges([String])

    package var errorDescription: String? {
        switch self {
        case .invalidTitle:
            "Task title can't be empty."
        case .taskNotFound(let id):
            "No task exists with ID \(id)."
        case .invalidStatus(let status):
            "Unknown task status '\(status)'. Valid statuses: \(TaskStatus.allCases.map(\.rawValue).joined(separator: ", "))."
        case .noWorkspaceRoots:
            "Choose at least one working folder."
        case .unavailableWorkspaceRoot(let path):
            "The working folder is unavailable: \(path)"
        case .invalidParentFolder(let path):
            "The parent folder isn't an available directory: \(path)"
        case .invalidMessage:
            "Message can't be empty."
        case .repositoryAssigned(let path):
            "This branch worktree is already assigned to another active task: \(path). Choose another branch or finish that task first."
        case .branchAssigned(let branch, let taskTitle):
            "Branch `\(branch)` is already used by task \"\(taskTitle)\". Choose another branch or finish that task first."
        case .invalidTransition(let message):
            message
        case .unmergedPullRequests(let numbers):
            "Pull request(s) \(numbers.map { "#\($0)" }.joined(separator: ", ")) haven't been merged. Open linked pull requests will be closed. Confirm that you want to mark this task Done."
        case .uncommittedChanges(let paths):
            "Marking this task Done removes its worktree and discards the uncommitted changes in \(paths.joined(separator: ", ")). Confirm that you want to discard them."
        }
    }
}
