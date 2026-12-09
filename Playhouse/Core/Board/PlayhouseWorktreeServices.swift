import Foundation

package enum PlayhouseWorktreeManager {
    /// Task worktrees live in the app's data directory, so removing that one
    /// folder removes them too. Worktrees made before this stay at the paths
    /// their tasks recorded.
    package static func defaultRoot(dataDirectory: String? = nil) -> URL {
        #if DEBUG
        if let override = PlayhouseProcessEnvironment.current["PLAYHOUSE_E2E_WORKTREE_DIRECTORY"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        }
        #endif
        // The same data directory the store opens: a window reads it from its
        // launch environment, the daemon from each request.
        let base = (dataDirectory ?? PlayhouseProcessEnvironment.current["PLAYHOUSE_DATA_DIRECTORY"])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? (try? PlayhouseAppIdentity.defaultDataDirectory())
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".playhouse", isDirectory: true)
        // Not "Worktrees": that folder already holds each worktree build's data
        // directory, and the file system ignores case.
        return base.appendingPathComponent("task-worktrees", isDirectory: true).standardizedFileURL
    }

    package static func branchSlug(_ title: String) -> String {
        let lower = title.lowercased()
        var result = ""
        var needsSeparator = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if needsSeparator, !result.isEmpty { result.append("-") }
                result.unicodeScalars.append(scalar)
                needsSeparator = false
            } else {
                needsSeparator = true
            }
        }
        return result.isEmpty ? "task" : result
    }

    package static func branchTitle(_ branch: String) -> String {
        branch
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    package static func repositoryRoot(_ path: String) throws -> String {
        let result = try git(path, ["rev-parse", "--show-toplevel"]).output
        return URL(fileURLWithPath: result.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
            .standardizedFileURL.path
    }

    package static func defaultLocalBranch(repositoryPath: String) throws -> String {
        let repository = try repositoryRoot(repositoryPath)
        let current = try defaultBranches(repository: repository).mergeTarget
        guard !current.isEmpty else {
            throw BridgeCommandError(code: "operation_failed", message: "Choose a local branch as the merge target for \(repository).")
        }
        return current
    }

    /// `reservedBranches` are branch names other active tasks already use in this
    /// repository; an auto-named branch avoids them (and any other taken name).
    package static func resolve(
        spec: RepositoryWorktreeSpec,
        title: String,
        root: URL,
        reservedBranches: Set<String> = []
    ) throws -> RepositoryWorktreeRecord {
        let repository = try repositoryRoot(spec.repositoryPath)
        let requested = spec.branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isAuto = requested.isEmpty || RepositoryWorktreeRecord.isAutomaticBranch(requested)
        var branch = isAuto ? branchSlug(title) : requested
        guard !branch.hasPrefix("-") else {
            throw BridgeCommandError(code: "invalid_argument", message: "Branch names can't begin with a hyphen.")
        }
        let branchCheck = try git(repository, ["check-ref-format", "--branch", branch], allowFailure: true)
        guard branchCheck.status == 0 else {
            throw BridgeCommandError(code: "invalid_argument", message: "'\(branch)' isn't a valid Git branch name.")
        }
        let defaults = try defaultBranchOptionsIfNeeded(repository: repository, spec: spec)
        let branchFrom = try resolveBase(repository: repository, requested: spec.branchFrom, defaults: defaults)
        let mergeTarget = try resolveMergeTarget(repository: repository, requested: spec.mergeTarget, defaults: defaults)
        if isAuto {
            branch = try uniqueAutoBranch(slug: branch, repository: repository, root: root, reserved: reservedBranches)
        }
        guard branch != mergeTarget else {
            throw BridgeCommandError(code: "invalid_argument", message: "A task branch can't also be its merge target: \(branch).")
        }
        let existing = try worktrees(repository: repository)
        if let path = existing.first(where: { $0.branch == branch })?.path {
            return RepositoryWorktreeRecord(repositoryPath: repository, branch: branch, worktreePath: path, branchFrom: branchFrom, createdByPlayhouse: false, mergeTarget: mergeTarget)
        }
        let branchExists = try git(repository, ["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], allowFailure: true).status == 0
        let destination = managedPath(root: root, repository: repository, branch: branch)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw BridgeCommandError(code: "operation_failed", message: "The worktree destination already exists: \(destination.path)")
        }
        if branchExists {
            _ = try git(repository, ["worktree", "add", destination.path, branch])
        } else {
            try refreshOriginBase(repository: repository, base: branchFrom)
            // A remote branch-from must not become the task branch's upstream.
            _ = try git(repository, ["worktree", "add", "--no-track", "-b", branch, destination.path, branchFrom])
        }
        return RepositoryWorktreeRecord(repositoryPath: repository, branch: branch, worktreePath: destination.path, branchFrom: branchFrom, createdByPlayhouse: true, mergeTarget: mergeTarget)
    }

    /// A worktree on `branch` as origin has it, for work on a pull request opened before:
    /// pushes from it must update that pull request, so no new branch is made. A local
    /// branch of that name is used when origin's is at or ahead of it; one holding commits
    /// origin lacks is refused rather than reset. `mergeTarget` is the pull request's base.
    package static func resolveExistingBranch(
        repositoryPath: String,
        branch: String,
        mergeTarget requestedTarget: String?,
        root: URL
    ) throws -> RepositoryWorktreeRecord {
        let repository = try repositoryRoot(repositoryPath)
        guard !branch.hasPrefix("-"), try git(repository, ["check-ref-format", "--branch", branch], allowFailure: true).status == 0 else {
            throw BridgeCommandError(code: "invalid_argument", message: "'\(branch)' isn't a valid Git branch name.")
        }
        let trackingRef = "refs/remotes/origin/\(branch)"
        let fetch = try fetchTrackingRef(repository: repository, remote: "origin", branch: branch)
        guard fetch.status == 0, try isCommit(repository: repository, trackingRef) else {
            let missing = fetch.status == 0 || fetch.error.localizedCaseInsensitiveContains("couldn't find remote ref")
            throw BridgeCommandError(
                code: "operation_failed",
                message: missing
                    ? "The branch '\(branch)' doesn't exist on origin of \(repository)."
                    : "Git couldn't fetch '\(branch)' from origin of \(repository): \(fetch.error.isEmpty ? "unknown error" : fetch.error)"
            )
        }
        let requested = requestedTarget?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = try requested.isEmpty ? defaultBranches(repository: repository).mergeTarget : requested
        guard target != branch else {
            throw BridgeCommandError(code: "invalid_argument", message: "A task branch can't also be its merge target: \(branch).")
        }
        let branchFrom = try isCommit(repository: repository, "refs/remotes/origin/\(target)") ? "origin/\(target)" : target
        if let path = try worktrees(repository: repository).first(where: { $0.branch == branch })?.path {
            return RepositoryWorktreeRecord(repositoryPath: repository, branch: branch, worktreePath: path, branchFrom: branchFrom, createdByPlayhouse: false, mergeTarget: target)
        }
        let destination = managedPath(root: root, repository: repository, branch: branch)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw BridgeCommandError(code: "operation_failed", message: "The worktree destination already exists: \(destination.path)")
        }
        if try git(repository, ["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], allowFailure: true).status == 0 {
            guard try git(repository, ["merge-base", "--is-ancestor", "refs/heads/\(branch)", trackingRef], allowFailure: true).status == 0 else {
                throw BridgeCommandError(
                    code: "operation_failed",
                    message: "The local branch '\(branch)' in \(repository) has commits that aren't on origin. Push or remove them, then try again."
                )
            }
            _ = try git(repository, ["worktree", "add", destination.path, branch])
            _ = try git(destination.path, ["merge", "--ff-only", "--quiet", trackingRef])
            _ = try git(repository, ["branch", "--set-upstream-to", "origin/\(branch)", branch])
        } else {
            _ = try git(repository, ["worktree", "add", "--track", "-b", branch, destination.path, "origin/\(branch)"])
        }
        return RepositoryWorktreeRecord(repositoryPath: repository, branch: branch, worktreePath: destination.path, branchFrom: branchFrom, createdByPlayhouse: true, mergeTarget: target)
    }

    /// The GitHub repository ("owner/name", lowercased) the repository's origin points at,
    /// read from its configured URL as written (before any `insteadOf` rewrite); nil when
    /// origin is missing or isn't a GitHub-style URL.
    package static func originRepository(_ path: String) -> String? {
        guard let result = try? git(path, ["config", "--get", "remote.origin.url"], allowFailure: true), result.status == 0 else { return nil }
        return LinkedPullRequestRecord.repository(ofRemoteURL: result.output)
    }

    private static let suffixAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    /// The slug when nothing uses it yet, else the slug plus a short random suffix
    /// that is also free, so an auto task always gets a fresh branch and worktree.
    private static func uniqueAutoBranch(slug: String, repository: String, root: URL, reserved: Set<String>) throws -> String {
        let taken = try takenBranchNames(repository: repository, reserved: reserved)
        func isTaken(_ name: String) -> Bool {
            taken.contains(name)
                || FileManager.default.fileExists(atPath: managedPath(root: root, repository: repository, branch: name).path)
        }
        guard isTaken(slug) else { return slug }
        for _ in 0..<10 {
            let suffix = String((0..<4).map { _ in suffixAlphabet.randomElement()! })
            let candidate = "\(slug)-\(suffix)"
            guard !isTaken(candidate) else { continue }
            guard try git(repository, ["check-ref-format", "--branch", candidate], allowFailure: true).status == 0 else { continue }
            return candidate
        }
        throw BridgeCommandError(code: "operation_failed", message: "Couldn't find an unused branch name based on '\(slug)'. Choose a branch name instead.")
    }

    private static func takenBranchNames(repository: String, reserved: Set<String>) throws -> Set<String> {
        var names = reserved
        let refs = try git(repository, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes"]).output
        for ref in refs.split(whereSeparator: \.isNewline).map(String.init) {
            if ref.hasPrefix("refs/heads/") {
                names.insert(String(ref.dropFirst("refs/heads/".count)))
            } else if ref.hasPrefix("refs/remotes/") {
                // refs/remotes/<remote>/<branch>
                let parts = ref.dropFirst("refs/remotes/".count).split(separator: "/", maxSplits: 1)
                if parts.count == 2 { names.insert(String(parts[1])) }
            }
        }
        for worktree in try worktrees(repository: repository) {
            if let branch = worktree.branch { names.insert(branch) }
        }
        return names
    }

    package static func pendingRecord(spec: RepositoryWorktreeSpec) throws -> RepositoryWorktreeRecord {
        let isUnset = { (value: String?) in value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }
        let requestedBranch = spec.branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // With nothing chosen, nothing needs Git yet: the defaults wait in the record
        // until its settings open or the task starts (`resolvingDefaults(of:)`).
        if isUnset(spec.branchFrom), isUnset(spec.mergeTarget),
           requestedBranch.isEmpty || RepositoryWorktreeRecord.isAutomaticBranch(requestedBranch),
           let repository = knownRepositoryRoot(spec.repositoryPath) {
            return RepositoryWorktreeRecord(
                repositoryPath: repository, branch: "auto", worktreePath: repository,
                branchFrom: "", createdByPlayhouse: false, mergeTarget: nil, isPending: true
            )
        }
        let repository = try repositoryRoot(spec.repositoryPath)
        let defaults = try defaultBranchOptionsIfNeeded(repository: repository, spec: spec)
        let branchFrom = try resolveBase(repository: repository, requested: spec.branchFrom, defaults: defaults)
        let mergeTarget = try resolveMergeTarget(repository: repository, requested: spec.mergeTarget, defaults: defaults)
        let branch = (spec.branch?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { RepositoryWorktreeRecord.isAutomaticBranch($0) ? nil : $0 }
        if let branch, !branch.isEmpty {
            guard !branch.hasPrefix("-"), try git(repository, ["check-ref-format", "--branch", branch], allowFailure: true).status == 0 else {
                throw BridgeCommandError(code: "invalid_argument", message: "'\(branch)' isn't a valid Git branch name.")
            }
            guard branch != mergeTarget else {
                throw BridgeCommandError(code: "invalid_argument", message: "A task branch can't also be its merge target: \(branch).")
            }
        }
        return RepositoryWorktreeRecord(
            repositoryPath: repository,
            branch: branch.flatMap { $0.isEmpty ? nil : $0 } ?? "auto",
            worktreePath: repository,
            branchFrom: branchFrom,
            createdByPlayhouse: false,
            mergeTarget: mergeTarget,
            isPending: true
        )
    }

    /// A pending record with its undecided branch-from and merge target filled in from
    /// the repository's defaults; anything already chosen is kept.
    package static func resolvingDefaults(of record: RepositoryWorktreeRecord) throws -> RepositoryWorktreeRecord {
        guard record.hasUndecidedDefaults else { return record }
        let repository = try repositoryRoot(record.repositoryPath)
        let defaults = try defaultBranches(repository: repository)
        var resolved = record
        if resolved.branchFrom.isEmpty {
            resolved.branchFrom = try resolveBase(repository: repository, requested: nil, defaults: defaults)
        }
        if resolved.mergeTarget == nil {
            resolved.mergeTarget = try resolveMergeTarget(repository: repository, requested: nil, defaults: defaults)
        }
        return resolved
    }

    /// The top level of the repository at `path` without running Git, when its files alone
    /// show a checked-out branch with a commit, whose defaults are then sure to resolve: a
    /// `.git` directory whose HEAD names a branch with a loose or packed ref, resolved through
    /// symlinks as `git rev-parse --show-toplevel` reports it. Anything else (a detached HEAD,
    /// an unborn branch, a linked worktree, a subfolder) is left to Git. Git's ownership
    /// and object checks are not repeated here; they surface when the defaults resolve.
    private static func knownRepositoryRoot(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let gitDirectory = url.appendingPathComponent(".git", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let head = try? String(contentsOf: gitDirectory.appendingPathComponent("HEAD"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard head.hasPrefix("ref: ") else { return nil }
        let ref = String(head.dropFirst(5))
        guard ref.hasPrefix("refs/heads/"), !ref.contains("..") else { return nil }
        let isCommitID = { (value: Substring) in (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit) }
        if let loose = try? String(contentsOf: gitDirectory.appendingPathComponent(ref), encoding: .utf8) {
            guard isCommitID(Substring(loose.trimmingCharacters(in: .whitespacesAndNewlines))) else { return nil }
        } else {
            // `git gc` and `git pack-refs` move branch refs into one file.
            guard let packed = try? String(contentsOf: gitDirectory.appendingPathComponent("packed-refs"), encoding: .utf8),
                  packed.split(whereSeparator: \.isNewline).contains(where: { line in
                      let fields = line.split(separator: " ", maxSplits: 1)
                      return fields.count == 2 && fields[1] == ref && isCommitID(fields[0])
                  }) else { return nil }
        }
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true).standardizedFileURL.path
    }

    /// The base for follow-up work after a task's pull request merged: the merge target as
    /// the remote has it now, so the merged commits are included even when the local
    /// branch is stale. Without a reachable remote branch, the local merge target is used.
    package static func freshMergeTargetBase(repositoryPath: String, mergeTarget: String?) throws -> String {
        let repository = try repositoryRoot(repositoryPath)
        let target = try mergeTarget ?? defaultBranches(repository: repository).mergeTarget
        let remotes = try git(repository, ["remote"]).output.split(whereSeparator: \.isNewline).map(String.init)
        if let remote = remotes.first(where: { $0 == "origin" }) ?? remotes.first,
           try git(repository, ["check-ref-format", "--branch", target], allowFailure: true).status == 0 {
            let trackingRef = "refs/remotes/\(remote)/\(target)"
            let fetch = try git(
                repository,
                ["fetch", "--quiet", "--no-tags", remote, "+refs/heads/\(target):\(trackingRef)"],
                allowFailure: true
            )
            if fetch.status == 0, try isCommit(repository: repository, trackingRef) { return "\(remote)/\(target)" }
        }
        guard try isCommit(repository: repository, target) else {
            throw BridgeCommandError(code: "operation_failed", message: "The merge target '\(target)' doesn't exist in \(repository) or on its remotes.")
        }
        return target
    }

    package static func preflightRemoval(_ record: RepositoryWorktreeRecord) throws {
        let status = try git(record.worktreePath, ["status", "--porcelain", "--untracked-files=all"]).output
        guard status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeCommandError(code: "operation_failed", message: "Can't mark this task Done because its worktree has uncommitted changes: \(record.worktreePath)")
        }
    }

    /// Commits the worktree's changes. An in-progress merge is always concluded, even
    /// when its result matches HEAD (the remote commits were already present), so a
    /// leftover MERGE_HEAD can't make the next merge fail.
    package static func commitChanges(_ record: RepositoryWorktreeRecord, message: String) throws {
        let status = try git(record.worktreePath, ["status", "--porcelain", "--untracked-files=all"]).output
        guard try !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasMergeInProgress(record) else { return }
        _ = try git(record.worktreePath, ["add", "-A"])
        _ = try git(record.worktreePath, ["commit", "-m", message])
    }

    package static func publishBranch(_ record: RepositoryWorktreeRecord) throws {
        guard let remote = try resolvedRemote(record) else {
            throw BridgeCommandError(code: "operation_failed", message: "The task branch has no Git remote configured for publishing.")
        }
        _ = try git(record.worktreePath, ["push", "--set-upstream", remote, record.branch])
    }

    /// The remote the task branch publishes to: its configured remote, else origin.
    package static func resolvedRemote(_ record: RepositoryWorktreeRecord) throws -> String? {
        let configuredRemote = try git(record.worktreePath, ["config", "--get", "branch.\(record.branch).remote"], allowFailure: true)
        let remotes = Set(try git(record.worktreePath, ["remote"]).output
            .split(whereSeparator: \.isNewline).map(String.init))
        let configuredName = configuredRemote.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return remotes.contains(configuredName) ? configuredName : (remotes.contains("origin") ? "origin" : nil)
    }

    /// Fetches the task branch from its remote and reports how the local branch
    /// relates to it. FETCH_HEAD is left pointing at the remote branch so a
    /// following merge uses exactly the fetched commit.
    package static func fetchRemoteBranchState(_ record: RepositoryWorktreeRecord) throws -> RemoteBranchSyncState {
        guard let remote = try resolvedRemote(record) else {
            return RemoteBranchSyncState(remote: nil, remoteBranchExists: false, aheadCount: 0, behindCount: 0)
        }
        let fetch = try git(record.worktreePath, ["fetch", "--quiet", remote, record.branch], allowFailure: true)
        guard fetch.status == 0 else {
            if fetch.error.localizedCaseInsensitiveContains("couldn't find remote ref") {
                return RemoteBranchSyncState(remote: remote, remoteBranchExists: false, aheadCount: 0, behindCount: 0)
            }
            throw BridgeCommandError(code: "operation_failed", message: fetch.error.isEmpty ? "Git couldn't fetch the task branch from \(remote)." : fetch.error)
        }
        let ahead = Int(try git(record.worktreePath, ["rev-list", "--count", "FETCH_HEAD..HEAD"]).output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let behind = Int(try git(record.worktreePath, ["rev-list", "--count", "HEAD..FETCH_HEAD"]).output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return RemoteBranchSyncState(remote: remote, remoteBranchExists: true, aheadCount: ahead, behindCount: behind)
    }

    /// Merges the branch commit the last fetch produced, leaving conflicts in the
    /// working tree for resolution. Status 1 means the merge stopped on conflicts.
    package static func mergeFetchedRemoteBranch(_ record: RepositoryWorktreeRecord) throws {
        let result = try git(record.worktreePath, ["merge", "--no-commit", "--no-ff", "FETCH_HEAD"], allowFailure: true)
        guard result.status == 0 || result.status == 1 else {
            throw BridgeCommandError(code: "operation_failed", message: gitFailureMessage(result, fallback: "Git couldn't merge the remote task branch."))
        }
    }

    /// Git reports fatal errors on stderr, so prefer it over stdout in failure messages.
    private static func gitFailureMessage(_ result: GitResult, fallback: String) -> String {
        let detail = [result.error, result.output.trimmingCharacters(in: .whitespacesAndNewlines)].first { !$0.isEmpty }
        return detail.map { "\(fallback) \($0)" } ?? fallback
    }

    /// Syncing commits, merges, and pushes through the worktree's HEAD, so it is only
    /// safe while HEAD is the task branch. An agent that switched the worktree to
    /// another branch would otherwise get the PR branch merged into that branch.
    package static func requireTaskBranchCheckedOut(_ record: RepositoryWorktreeRecord) throws {
        let current = try git(record.worktreePath, ["branch", "--show-current"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard current == record.branch else {
            let checkedOut = current.isEmpty ? "a detached HEAD" : "branch '\(current)'"
            throw BridgeCommandError(
                code: "operation_failed",
                message: "The task worktree \(record.worktreePath) is on \(checkedOut), not its pull request branch '\(record.branch)'. Switch it back to '\(record.branch)' and sync again."
            )
        }
    }

    /// The branch the worktree has checked out, or nil on a detached HEAD.
    package static func checkedOutBranch(_ record: RepositoryWorktreeRecord) throws -> String? {
        let current = try git(record.worktreePath, ["branch", "--show-current"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return current.isEmpty ? nil : current
    }

    package static func hasChanges(_ record: RepositoryWorktreeRecord) throws -> Bool {
        let status = try git(record.worktreePath, ["status", "--porcelain", "--untracked-files=all"]).output
        return !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the branch holds commits its merge target lacks. GitHub rejects a
    /// pull request without any ("No commits between ..."). Without a configured
    /// merge target there is nothing to compare, so GitHub decides.
    package static func hasCommitsAheadOfMergeTarget(_ record: RepositoryWorktreeRecord) throws -> Bool {
        guard record.mergeTarget?.isEmpty == false else { return true }
        let targetRef = try mergeTargetRef(record)
        let count = try git(record.worktreePath, ["rev-list", "--count", "\(targetRef)..HEAD"]).output
        return (Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1) > 0
    }

    package static func headOid(_ record: RepositoryWorktreeRecord) throws -> String {
        try git(record.worktreePath, ["rev-parse", "HEAD"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func hasMergeConflicts(_ record: RepositoryWorktreeRecord) throws -> Bool {
        guard record.mergeTarget?.isEmpty == false else { return false }
        let targetRef = try mergeTargetRef(record)
        let merge = try git(record.worktreePath, ["merge-tree", "--write-tree", "HEAD", targetRef], allowFailure: true)
        guard merge.status == 0 || merge.status == 1 else {
            throw BridgeCommandError(code: "operation_failed", message: merge.output.isEmpty ? "Git couldn't check the configured merge target." : merge.output)
        }
        return merge.status == 1
    }

    package static func mergeTarget(_ record: RepositoryWorktreeRecord, target: String) throws {
        let targetRef = try mergeTargetRef(record)
        let result = try git(record.worktreePath, ["merge", "--no-commit", "--no-ff", targetRef], allowFailure: true)
        guard result.status == 0 || result.status == 1 else {
            throw BridgeCommandError(code: "operation_failed", message: gitFailureMessage(result, fallback: "Git couldn't merge the target branch."))
        }
    }

    private static func mergeTargetRef(_ record: RepositoryWorktreeRecord) throws -> String {
        guard let target = record.mergeTarget, !target.isEmpty else {
            throw BridgeCommandError(code: "invalid_transition", message: "This repository has no configured merge target.")
        }
        let remotes = Set(try git(record.worktreePath, ["remote"]).output.split(whereSeparator: \.isNewline).map(String.init))
        let configured = try git(record.worktreePath, ["config", "--get", "branch.\(target).remote"], allowFailure: true)
            .output.trimmingCharacters(in: .whitespacesAndNewlines)
        let remote = remotes.contains(configured) ? configured : (remotes.contains("origin") ? "origin" : nil)
        if let remote {
            _ = try git(record.worktreePath, ["fetch", "--quiet", remote, target])
            return "FETCH_HEAD"
        }
        let localTarget = try git(record.worktreePath, ["rev-parse", "--verify", "refs/heads/\(target)"], allowFailure: true)
        guard localTarget.status == 0 else {
            throw BridgeCommandError(code: "operation_failed", message: "The configured merge target '\(target)' is not available locally or on a configured remote.")
        }
        return target
    }

    package static func hasUnmergedFiles(_ record: RepositoryWorktreeRecord) throws -> Bool {
        let result = try git(record.worktreePath, ["diff", "--name-only", "--diff-filter=U"])
        return !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    package static func hasMergeInProgress(_ record: RepositoryWorktreeRecord) throws -> Bool {
        let result = try git(record.worktreePath, ["rev-parse", "--verify", "MERGE_HEAD"], allowFailure: true)
        return result.status == 0
    }

    package static func remove(_ record: RepositoryWorktreeRecord) throws {
        try preflightRemoval(record)
        _ = try git(record.repositoryPath, ["worktree", "remove", record.worktreePath])
    }

    // MARK: Removal in the background

    /// Where removed task worktrees wait, renamed aside, for their files to be deleted.
    /// It sits inside the worktree root, so moving a worktree here is a rename on one volume.
    package static func pendingDeletionDirectory(root: URL) -> URL {
        root.appendingPathComponent(".pending-deletion", isDirectory: true)
    }

    /// Whether git can still read the worktree at `path`: it has a `.git` folder, or a
    /// `.git` file whose admin entry (`.git/worktrees/<name>`) still exists.
    package static func hasWorkingGitLink(_ path: String) -> Bool {
        let link = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: link.path, isDirectory: &isDirectory) else { return false }
        if isDirectory.boolValue { return true }
        return adminEntry(path).map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    /// The admin entry (`.git/worktrees/<name>`) a linked worktree's `.git` file names, whether
    /// or not it still exists.
    private static func adminEntry(_ path: String) -> String? {
        let link = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".git")
        guard let text = try? String(contentsOf: link, encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else { return nil }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return target.hasPrefix("/") ? target : URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(target).standardizedFileURL.path
    }

    /// A worktree Playhouse made under `root` whose repository is still there but no longer
    /// knows it (a removal git half finished, say). Git can't read its changes, so there is
    /// nothing to keep: it is removed like any other. A worktree whose whole repository is
    /// missing isn't one: restoring the repository brings it back.
    package static func isOrphaned(_ record: RepositoryWorktreeRecord, root: URL) -> Bool {
        guard record.createdByPlayhouse, !record.isPending,
              isDirectory(record.worktreePath), isDirectory(record.repositoryPath),
              isInside(record.worktreePath, root) else { return false }
        return !hasWorkingGitLink(record.worktreePath)
    }

    /// Takes a worktree Playhouse made out of the way at once, so a Done move or delete never
    /// waits for its files: stops watchman watching it, renames it into the pending-deletion
    /// folder and drops git's entry for it, which frees its branch. Returns the renamed
    /// folder, whose files the caller deletes in the background, or nil when nothing is left
    /// to delete. Throws, leaving the worktree where it was, when git can't read it and it
    /// isn't an orphan (its repository is missing).
    /// Each step is added to `events`, which the caller records on the main actor.
    package static func detachForDeletion(
        _ record: RepositoryWorktreeRecord,
        root: URL,
        events: inout [PlayhouseDiagnosticEvent]
    ) throws -> String? {
        guard record.createdByPlayhouse, !record.isPending else { return nil }
        let path = record.worktreePath
        let fields = ["repositoryPath": record.repositoryPath, "worktreePath": path, "branch": record.branch]
        guard isDirectory(path) else {
            // Already gone: only git's stale entry for it, if any, is left.
            unregister(record, adminEntry: nil, fields: fields, events: &events)
            return nil
        }
        let orphaned = isOrphaned(record, root: root)
        if orphaned {
            events.append(PlayhouseDiagnosticEvent("worktree.removal.orphaned", fields))
        } else if !hasWorkingGitLink(path) {
            throw BridgeCommandError(
                code: "operation_failed",
                message: "Git can't read the worktree because its repository \(record.repositoryPath) is missing. Restore the repository and try again."
            )
        }

        let admin = adminEntry(path)
        var started = DispatchTime.now().uptimeNanoseconds
        let watchman = unwatch(path)
        events.append(PlayhouseDiagnosticEvent("worktree.removal.watchman", fields.merging([
            "result": watchman, "durationMilliseconds": elapsedMilliseconds(since: started)
        ]) { _, new in new }))

        let destination = pendingDeletionDirectory(root: root)
            .appendingPathComponent("\(UUID().uuidString)-\(URL(fileURLWithPath: path).lastPathComponent.prefix(80))")
        started = DispatchTime.now().uptimeNanoseconds
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try POSIX.rename(path, destination.path)
        } catch {
            events.append(PlayhouseDiagnosticEvent("worktree.removal.rename_failed", fields.merging(["error": "\(error)"]) { _, new in new }))
            // A worktree on another volume can't be renamed here; git removes it in place, as before.
            guard !orphaned else { throw error }
            started = DispatchTime.now().uptimeNanoseconds
            _ = try git(record.repositoryPath, ["worktree", "remove", "--force", path])
            events.append(PlayhouseDiagnosticEvent("worktree.removal.removed_in_place", fields.merging([
                "durationMilliseconds": elapsedMilliseconds(since: started)
            ]) { _, new in new }))
            return nil
        }
        events.append(PlayhouseDiagnosticEvent("worktree.removal.renamed", fields.merging([
            "pendingDeletionPath": destination.path, "durationMilliseconds": elapsedMilliseconds(since: started)
        ]) { _, new in new }))
        unregister(record, adminEntry: admin, fields: fields, events: &events)
        return destination.path
    }

    /// Deletes a folder in the pending-deletion directory, making read-only folders
    /// (which some package caches leave) writable when a first attempt fails.
    package static func deletePendingFolder(_ path: String) throws {
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch where FileManager.default.fileExists(atPath: path) {
            _ = try? PlayhouseProcessRunner.run(executable: "/bin/chmod", arguments: ["-R", "u+w", path])
            try FileManager.default.removeItem(atPath: path)
        }
    }

    /// The folders a removal left in the pending-deletion directory.
    package static func pendingDeletions(root: URL) -> [String] {
        let directory = pendingDeletionDirectory(root: root)
        return ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .map { directory.appendingPathComponent($0).path }
    }

    /// Drops git's entry for the removed worktree, which frees its branch. With the worktree's
    /// admin entry known, only that entry goes, as `git worktree prune` removes it; otherwise
    /// prune drops the entries of every worktree whose folder is gone. A failure leaves only a
    /// stale entry the next prune removes, so it is recorded.
    private static func unregister(
        _ record: RepositoryWorktreeRecord,
        adminEntry admin: String?,
        fields: [String: String],
        events: inout [PlayhouseDiagnosticEvent]
    ) {
        guard isDirectory(record.repositoryPath) else { return }
        let started = DispatchTime.now().uptimeNanoseconds
        var result = fields
        if let admin, URL(fileURLWithPath: admin).deletingLastPathComponent().lastPathComponent == "worktrees", isDirectory(admin) {
            result["method"] = "admin-entry"
            do {
                try FileManager.default.removeItem(atPath: admin)
                result["status"] = "0"
            } catch {
                result["error"] = "\(error)"
            }
        } else {
            result["method"] = "prune"
            do {
                let prune = try git(record.repositoryPath, ["worktree", "prune"], allowFailure: true)
                result["status"] = String(prune.status)
                if prune.status != 0 { result["error"] = prune.error }
            } catch {
                result["error"] = "\(error)"
            }
        }
        result["durationMilliseconds"] = elapsedMilliseconds(since: started)
        events.append(PlayhouseDiagnosticEvent(result["status"] == "0" ? "worktree.removal.unregistered" : "worktree.removal.unregister_failed", result))
    }

    /// Asks a running watchman to stop watching `path`, so it doesn't keep writing cookie files
    /// into the folder or hold a stale watch. Never starts watchman, and gives up after a moment.
    private static func unwatch(_ path: String) -> String {
        let candidates = (PlayhouseProcessEnvironment.current["PATH"] ?? "").split(separator: ":").map {
            URL(fileURLWithPath: String($0)).appendingPathComponent("watchman").path
        } + ["/opt/homebrew/bin/watchman", "/usr/local/bin/watchman"]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return "not-installed" }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--no-spawn", "--no-pretty", "watch-del", path]
        process.environment = PlayhouseProcessEnvironment.current
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return "failed" }
        guard exited.wait(timeout: .now() + 2) == .success else {
            process.terminate()
            return "timed-out"
        }
        return process.terminationStatus == 0 ? "unwatched" : "not-watched"
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func isInside(_ path: String, _ root: URL) -> Bool {
        let paths = [URL(fileURLWithPath: path).standardizedFileURL.path, URL(fileURLWithPath: path).resolvingSymlinksInPath().path]
        let roots = [root.standardizedFileURL.path, root.resolvingSymlinksInPath().path]
        return paths.contains { candidate in roots.contains { candidate.hasPrefix($0 + "/") } }
    }

    private static func elapsedMilliseconds(since start: UInt64) -> String {
        String((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    private struct ExistingWorktree { let path: String; let branch: String? }

    private static func worktrees(repository: String) throws -> [ExistingWorktree] {
        let output = try git(repository, ["worktree", "list", "--porcelain"]).output
        var result: [ExistingWorktree] = []
        var path: String?
        var branch: String?
        func flush() {
            if let path { result.append(ExistingWorktree(path: URL(fileURLWithPath: path).standardizedFileURL.path, branch: branch?.replacingOccurrences(of: "refs/heads/", with: ""))) }
            path = nil
            branch = nil
        }
        for line in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.isEmpty { flush() }
            else if line.hasPrefix("worktree ") { path = String(line.dropFirst(9)) }
            else if line.hasPrefix("branch ") { branch = String(line.dropFirst(7)) }
        }
        flush()
        return result
    }

    private struct DefaultBranches {
        let branchFrom: String
        let mergeTarget: String
        let hasLocalMergeTarget: Bool
    }

    private static func defaultBranchOptionsIfNeeded(
        repository: String,
        spec: RepositoryWorktreeSpec
    ) throws -> DefaultBranches? {
        let needsBranchFrom = spec.branchFrom?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        let needsMergeTarget = spec.mergeTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        guard needsBranchFrom || needsMergeTarget else { return nil }
        return try defaultBranches(repository: repository)
    }

    private static func defaultBranches(repository: String) throws -> DefaultBranches {
        let output = try git(repository, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]).output
        let localBranches = Set(output.split(whereSeparator: \.isNewline).map(String.init))
        let remoteHead = try? git(repository, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteBranch = remoteHead?.replacingOccurrences(of: "refs/remotes/origin/", with: "")

        let branchFrom: String
        if localBranches.contains("master") {
            branchFrom = "master"
        } else if let remoteBranch, !remoteBranch.isEmpty {
            branchFrom = remoteBranch
        } else {
            branchFrom = try currentBranch(repository: repository)
        }

        let mergeTarget: String
        if let remoteBranch, localBranches.contains(remoteBranch) {
            mergeTarget = remoteBranch
        } else if localBranches.contains("main") {
            mergeTarget = "main"
        } else if localBranches.contains("master") {
            mergeTarget = "master"
        } else {
            mergeTarget = try currentBranch(repository: repository)
        }
        return DefaultBranches(
            branchFrom: branchFrom,
            mergeTarget: mergeTarget,
            hasLocalMergeTarget: localBranches.contains(mergeTarget)
        )
    }

    private static func currentBranch(repository: String) throws -> String {
        try git(repository, ["branch", "--show-current"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveBase(
        repository: String,
        requested: String?,
        defaults: DefaultBranches? = nil
    ) throws -> String {
        if let requested, !requested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let base = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.hasPrefix("-") else {
                throw BridgeCommandError(code: "invalid_argument", message: "Branch-from names can't begin with a hyphen.")
            }
            if try isCommit(repository: repository, base) { return base }
            if let remoteBase = try remoteBase(repository: repository, branch: base) { return remoteBase }
            throw BridgeCommandError(code: "invalid_argument", message: "Branch-from '\(base)' doesn't exist in \(repository) or on its remotes.")
        }
        // New tasks start from the remote's copy of the default branch rather than a
        // possibly stale local one; the worktree refreshes it when it's created.
        let local = try (defaults ?? defaultBranches(repository: repository)).branchFrom
        guard !local.isEmpty, try isCommit(repository: repository, "refs/remotes/origin/\(local)") else { return local }
        return "origin/\(local)"
    }

    /// Brings an `origin/<branch>` base up to date before a worktree starts from it.
    /// A failed fetch (offline, auth) keeps the last fetched commit, so the task still starts.
    private static func refreshOriginBase(repository: String, base: String) throws {
        let prefix = "origin/"
        guard base.hasPrefix(prefix), base.count > prefix.count else { return }
        let branch = String(base.dropFirst(prefix.count))
        guard try isCommit(repository: repository, "refs/remotes/origin/\(branch)") else { return }
        _ = try fetchTrackingRef(repository: repository, remote: "origin", branch: branch)
    }

    /// Fetches one branch into its remote-tracking ref without ever waiting on a person or
    /// a dead connection: no credential or SSH prompts, and stalled transfers give up, so a
    /// caller holding task or repository locks sees an ordinary fetch failure instead of a hang.
    private static func fetchTrackingRef(repository: String, remote: String, branch: String) throws -> GitResult {
        var environment = ["GIT_TERMINAL_PROMPT": "0"]
        let configuredSSH = try git(repository, ["config", "--get", "core.sshCommand"], allowFailure: true).output
        let environmentSSH = ["GIT_SSH_COMMAND", "GIT_SSH"].contains { PlayhouseProcessEnvironment.current[$0] != nil }
        if !environmentSSH,
           configuredSSH.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            environment["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=15"
        }
        return try git(
            repository,
            [
                "-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=20",
                "fetch", "--quiet", "--no-tags", remote, "+refs/heads/\(branch):refs/remotes/\(remote)/\(branch)",
            ],
            allowFailure: true,
            environment: environment
        )
    }

    private static func isCommit(repository: String, _ ref: String) throws -> Bool {
        try git(repository, ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"], allowFailure: true).status == 0
    }

    /// Resolves a branch that isn't local to its remote-tracking ref, fetching it
    /// when the remote has it but it was never fetched. Origin is tried first.
    /// A name already qualified with a remote ("origin/feature") fetches that branch.
    private static func remoteBase(repository: String, branch: String) throws -> String? {
        let remotes = try git(repository, ["remote"]).output.split(whereSeparator: \.isNewline).map(String.init)
            .sorted { lhs, rhs in lhs == "origin" && rhs != "origin" }
        var candidates = remotes.map { (remote: $0, branch: branch) }
        if let qualified = remotes.first(where: { branch.hasPrefix("\($0)/") && branch.count > $0.count + 1 }) {
            candidates.insert((qualified, String(branch.dropFirst(qualified.count + 1))), at: 0)
        }
        var fetchFailure: String?
        for candidate in candidates {
            guard try git(repository, ["check-ref-format", "--branch", candidate.branch], allowFailure: true).status == 0 else { continue }
            let trackingRef = "refs/remotes/\(candidate.remote)/\(candidate.branch)"
            if try isCommit(repository: repository, trackingRef) { return "\(candidate.remote)/\(candidate.branch)" }
            let fetch = try fetchTrackingRef(repository: repository, remote: candidate.remote, branch: candidate.branch)
            if fetch.status == 0, try isCommit(repository: repository, trackingRef) {
                return "\(candidate.remote)/\(candidate.branch)"
            }
            // A remote that answered without the branch just lacks it; any other
            // failure (offline, auth) must not be reported as a missing branch.
            if fetch.status != 0, !fetch.error.localizedCaseInsensitiveContains("couldn't find remote ref") {
                fetchFailure = fetchFailure ?? "Git couldn't fetch '\(candidate.branch)' from \(candidate.remote): \(fetch.error.isEmpty ? "unknown error" : fetch.error)"
            }
        }
        if let fetchFailure {
            throw BridgeCommandError(code: "operation_failed", message: fetchFailure)
        }
        return nil
    }

    private static func resolveMergeTarget(
        repository: String,
        requested: String?,
        defaults: DefaultBranches? = nil
    ) throws -> String {
        guard let requested,
              !requested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let branchOptions = try defaults ?? defaultBranches(repository: repository)
            let candidate = branchOptions.mergeTarget
            guard !candidate.isEmpty else {
                throw BridgeCommandError(code: "operation_failed", message: "Choose a local branch as the merge target for \(repository).")
            }
            guard branchOptions.hasLocalMergeTarget else {
                throw BridgeCommandError(code: "invalid_argument", message: "Merge target '\(candidate)' must name an existing local branch.")
            }
            return candidate
        }
        let candidate = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.hasPrefix("-") else {
            throw BridgeCommandError(code: "invalid_argument", message: "Merge target names can't begin with a hyphen.")
        }
        guard try git(repository, ["check-ref-format", "--branch", candidate], allowFailure: true).status == 0,
              try git(repository, ["show-ref", "--verify", "--quiet", "refs/heads/\(candidate)"], allowFailure: true).status == 0 else {
            throw BridgeCommandError(code: "invalid_argument", message: "Merge target '\(candidate)' must name an existing local branch.")
        }
        return candidate
    }

    private static func managedPath(root: URL, repository: String, branch: String) -> URL {
        let name = URL(fileURLWithPath: repository).lastPathComponent
        var hash: UInt64 = 14695981039346656037
        for byte in repository.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        let branchToken = branch.utf8.map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("\(name)-\(String(hash, radix: 16))", isDirectory: true)
            .appendingPathComponent(branchToken, isDirectory: true)
    }

    private struct GitResult { let status: Int32; let output: String; var error: String = "" }

    private static func git(
        _ path: String,
        _ arguments: [String],
        allowFailure: Bool = false,
        environment: [String: String]? = nil
    ) throws -> GitResult {
        let candidates = (PlayhouseProcessEnvironment.current["PATH"] ?? "").split(separator: ":").map {
            URL(fileURLWithPath: String($0)).appendingPathComponent("git").path
        } + ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw BridgeCommandError(code: "operation_failed", message: "Git couldn't be found. Install Git and try again.")
        }
        let result = try PlayhouseProcessRunner.run(
            executable: executable,
            arguments: ["-C", path] + arguments,
            environment: environment
        )
        let text = String(data: result.stdout, encoding: .utf8) ?? ""
        let detail = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard result.status == 0 || allowFailure else {
            throw BridgeCommandError(code: "operation_failed", message: detail.isEmpty ? "Git command failed." : detail)
        }
        return GitResult(status: result.status, output: text, error: detail)
    }
}

package struct PlayhouseProcessResult {
    package let status: Int32
    package let stdout: Data
    package let stderr: Data

    package init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

package enum PlayhouseProcessRunner {
    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var outputData = Data()
        private var errorData = Data()

        func setOutput(_ data: Data) {
            lock.lock()
            outputData = data
            lock.unlock()
        }

        func setError(_ data: Data) {
            lock.lock()
            errorData = data
            lock.unlock()
        }

        func values() -> (Data, Data) {
            lock.lock()
            defer { lock.unlock() }
            return (outputData, errorData)
        }
    }

    package static func run(
        executable: String,
        arguments: [String],
        directory: String? = nil,
        environment overrides: [String: String]? = nil
    ) throws -> PlayhouseProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = PlayhouseProcessEnvironment.current.merging(overrides ?? [:]) { _, override in override }
        if overrides != nil {
            // A caller asking for a non-interactive environment also gets no terminal to read from.
            process.standardInput = FileHandle.nullDevice
        }
        if let directory {
            process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        }
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        try? output.fileHandleForWriting.close()
        try? error.fileHandleForWriting.close()

        let box = OutputBox()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            box.setOutput(output.fileHandleForReading.readDataToEndOfFile())
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            box.setError(error.fileHandleForReading.readDataToEndOfFile())
            readers.leave()
        }
        readers.wait()
        process.waitUntilExit()
        let (stdout, stderr) = box.values()
        return PlayhouseProcessResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

package enum PlayhouseBackgroundOperation {
    /// Runs synchronous, possibly slow work (git, `gh`) off the main actor.
    /// The work runs on a thread of its own, with no task context, so the
    /// calling request's environment and diagnostics scope are restored here;
    /// without them it would see the daemon's own bare process environment
    /// instead of its caller's (for example a worktree-relative `PATH`
    /// override, or a test harness's `PLAYHOUSE_E2E_*` fixture overrides).
    ///
    /// Never Swift's cooperative pool: this work blocks on subprocesses, and the pool has one
    /// thread per CPU. Once as many subprocess waits as CPUs blocked it at the same time, they
    /// never finished, and with them every other request the daemon was serving.
    package static func run<Value: Sendable>(
        priority: TaskPriority = .utility,
        _ operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let requestContext = await PlayhouseRequestContext.capture()
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                continuation.resume(with: Result { try requestContext.runSynchronously(operation) })
            }
            thread.name = "playhouse.background-operation"
            thread.qualityOfService = qualityOfService(for: priority)
            thread.start()
        }
    }

    private static func qualityOfService(for priority: TaskPriority) -> QualityOfService {
        switch priority {
        case .high, .userInitiated: .userInitiated
        case .medium: .default
        case .background: .background
        default: .utility
        }
    }
}

@MainActor
package struct PlayhouseWorktreeService {

    private func perform<T>(
        _ operation: String,
        record: RepositoryWorktreeRecord? = nil,
        fields extraFields: [String: String] = [:],
        body: () async throws -> T
    ) async throws -> T {
        var fields = extraFields
        fields["operation"] = operation
        if let record {
            fields["repositoryPath"] = record.repositoryPath
            fields["branch"] = record.branch
            fields["worktreePath"] = record.worktreePath
            fields["isPending"] = String(record.isPending)
            fields["createdByPlayhouse"] = String(record.createdByPlayhouse)
        }
        fields["operationID"] = UUID().uuidString
        let startedAt = DispatchTime.now().uptimeNanoseconds
        PlayhouseDiagnostics.record("git.operation.started", fields: fields)
        do {
            let result = try await body()
            var resultFields = fields
            resultFields["durationMilliseconds"] = String((DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000)
            if let changed = result as? Bool { resultFields["hasChanges"] = String(changed) }
            PlayhouseDiagnostics.record("git.operation.succeeded", fields: resultFields)
            return result
        } catch {
            var failureFields = fields
            failureFields.merge(PlayhouseDiagnostics.errorFields(error)) { _, new in new }
            failureFields["durationMilliseconds"] = String((DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000)
            PlayhouseDiagnostics.record("git.operation.failed", fields: failureFields)
            throw error
        }
    }

    package func pendingRecord(spec: RepositoryWorktreeSpec) async throws -> RepositoryWorktreeRecord {
        try await perform("worktree.prepare", fields: ["repositoryPath": spec.repositoryPath]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.pendingRecord(spec: spec)
            }
        }
    }

    package func resolvingDefaults(of record: RepositoryWorktreeRecord) async throws -> RepositoryWorktreeRecord {
        try await perform("worktree.resolve_defaults", fields: ["repositoryPath": record.repositoryPath]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.resolvingDefaults(of: record)
            }
        }
    }

    package func resolve(
        spec: RepositoryWorktreeSpec,
        title: String,
        root: URL,
        reservedBranches: Set<String> = []
    ) async throws -> RepositoryWorktreeRecord {
        try await perform("worktree.create", fields: [
            "repositoryPath": spec.repositoryPath,
            "branch": spec.branch ?? "auto",
            "branchFrom": spec.branchFrom ?? "",
            "mergeTarget": spec.mergeTarget ?? "",
            "managedRoot": root.path
        ]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.resolve(spec: spec, title: title, root: root, reservedBranches: reservedBranches)
            }
        }
    }

    package func resolveExistingBranch(repositoryPath: String, branch: String, mergeTarget: String?, root: URL) async throws -> RepositoryWorktreeRecord {
        try await perform("worktree.create_existing", fields: [
            "repositoryPath": repositoryPath, "branch": branch, "mergeTarget": mergeTarget ?? "", "managedRoot": root.path
        ]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.resolveExistingBranch(repositoryPath: repositoryPath, branch: branch, mergeTarget: mergeTarget, root: root)
            }
        }
    }

    /// Each path's GitHub repository ("owner/name", lowercased), read off the main actor.
    package func originRepositories(_ paths: [String]) async -> [String: String] {
        (try? await PlayhouseBackgroundOperation.run {
            var result: [String: String] = [:]
            for path in paths { result[path] = PlayhouseWorktreeManager.originRepository(path) }
            return result
        }) ?? [:]
    }

    package func hasChanges(_ record: RepositoryWorktreeRecord) async throws -> Bool {
        try await perform("worktree.check_changes", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.hasChanges(record)
            }
        }
    }

    package func hasMergeConflicts(_ record: RepositoryWorktreeRecord) async throws -> Bool {
        try await perform("git.check_merge_conflicts", record: record, fields: ["mergeTarget": record.mergeTarget ?? ""]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.hasMergeConflicts(record)
            }
        }
    }

    package func mergeTarget(_ record: RepositoryWorktreeRecord, target: String) async throws {
        try await perform("git.merge_target", record: record, fields: ["mergeTarget": target]) {
            try await PlayhouseBackgroundOperation.run { try PlayhouseWorktreeManager.mergeTarget(record, target: target) }
        }
    }

    package func hasUnmergedFiles(_ record: RepositoryWorktreeRecord) async throws -> Bool {
        try await perform("git.check_unmerged_files", record: record) {
            try await PlayhouseBackgroundOperation.run { try PlayhouseWorktreeManager.hasUnmergedFiles(record) }
        }
    }

    package func hasMergeInProgress(_ record: RepositoryWorktreeRecord) async throws -> Bool {
        try await perform("git.check_merge_in_progress", record: record) {
            try await PlayhouseBackgroundOperation.run { try PlayhouseWorktreeManager.hasMergeInProgress(record) }
        }
    }

    package func freshMergeTargetBase(repositoryPath: String, mergeTarget: String?) async throws -> String {
        try await perform("worktree.fresh_base", fields: ["repositoryPath": repositoryPath, "mergeTarget": mergeTarget ?? ""]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.freshMergeTargetBase(repositoryPath: repositoryPath, mergeTarget: mergeTarget)
            }
        }
    }

    package func remove(_ record: RepositoryWorktreeRecord) async throws {
        try await perform("worktree.remove", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.remove(record)
            }
        }
    }

    /// Whether removing the worktree would discard changes. A missing worktree and an
    /// orphaned one (`PlayhouseWorktreeManager.isOrphaned`) hold none git can read, so
    /// neither blocks a Done move or delete.
    package func hasChangesBeforeRemoval(_ record: RepositoryWorktreeRecord, root: URL) async throws -> Bool {
        try await perform("worktree.check_changes", record: record) {
            let orphaned = try await PlayhouseBackgroundOperation.run {
                PlayhouseWorktreeManager.isOrphaned(record, root: root)
            }
            guard !orphaned else {
                PlayhouseDiagnostics.record("worktree.check_changes.orphaned", fields: [
                    "repositoryPath": record.repositoryPath, "worktreePath": record.worktreePath, "branch": record.branch
                ])
                return false
            }
            return try await PlayhouseBackgroundOperation.run {
                guard FileManager.default.fileExists(atPath: record.worktreePath) else { return false }
                return try PlayhouseWorktreeManager.hasChanges(record)
            }
        }
    }

    /// Takes the worktree out of the way at once (`PlayhouseWorktreeManager.detachForDeletion`)
    /// and deletes its files in the background, so nothing waits for them.
    package func detachForDeletion(_ record: RepositoryWorktreeRecord, root: URL) async throws {
        let pending = try await perform("worktree.detach", record: record, fields: ["managedRoot": root.path]) {
            let (outcome, events) = try await PlayhouseBackgroundOperation.run { () -> (Result<String?, any Error>, [PlayhouseDiagnosticEvent]) in
                var events: [PlayhouseDiagnosticEvent] = []
                let outcome = Result { try PlayhouseWorktreeManager.detachForDeletion(record, root: root, events: &events) }
                return (outcome, events)
            }
            for event in events { PlayhouseDiagnostics.record(event.name, fields: event.fields) }
            return try outcome.get()
        }
        if let pending { PlayhouseWorktreeDisposal.deleteInBackground(pending, reason: "removal") }
    }

    package func commitChanges(_ record: RepositoryWorktreeRecord, message: String) async throws {
        try await perform("git.commit", record: record, fields: ["commitMessageBytes": String(message.utf8.count)]) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.commitChanges(record, message: message)
            }
        }
    }

    package func hasCommitsAheadOfMergeTarget(_ record: RepositoryWorktreeRecord) async throws -> Bool {
        try await perform("git.has_commits_ahead", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.hasCommitsAheadOfMergeTarget(record)
            }
        }
    }

    package func headOid(_ record: RepositoryWorktreeRecord) async throws -> String {
        try await perform("git.head_oid", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.headOid(record)
            }
        }
    }

    package func publishBranch(_ record: RepositoryWorktreeRecord) async throws {
        try await perform("git.publish_branch", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.publishBranch(record)
            }
        }
    }

    package func fetchRemoteBranchState(_ record: RepositoryWorktreeRecord) async throws -> RemoteBranchSyncState {
        try await perform("git.fetch_branch_state", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.fetchRemoteBranchState(record)
            }
        }
    }

    package func checkedOutBranch(_ record: RepositoryWorktreeRecord) async throws -> String? {
        try await perform("git.checked_out_branch", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.checkedOutBranch(record)
            }
        }
    }

    package func requireTaskBranchCheckedOut(_ record: RepositoryWorktreeRecord) async throws {
        try await perform("git.require_task_branch", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.requireTaskBranchCheckedOut(record)
            }
        }
    }

    package func mergeFetchedRemoteBranch(_ record: RepositoryWorktreeRecord) async throws {
        try await perform("git.merge_remote_branch", record: record) {
            try await PlayhouseBackgroundOperation.run {
                try PlayhouseWorktreeManager.mergeFetchedRemoteBranch(record)
            }
        }
    }
}

/// How a task branch relates to the same branch on its publishing remote.
package struct RemoteBranchSyncState: Sendable {
    package let remote: String?
    package let remoteBranchExists: Bool
    package let aheadCount: Int
    package let behindCount: Int

    package init(remote: String?, remoteBranchExists: Bool, aheadCount: Int, behindCount: Int) {
        self.remote = remote
        self.remoteBranchExists = remoteBranchExists
        self.aheadCount = aheadCount
        self.behindCount = behindCount
    }
}

/// One diagnostics event gathered off the main actor, recorded on it afterwards.
package struct PlayhouseDiagnosticEvent: Sendable {
    package let name: String
    package let fields: [String: String]

    package init(_ name: String, _ fields: [String: String]) {
        self.name = name
        self.fields = fields
    }
}

/// Deletes the folders removed worktrees were renamed to (see
/// `PlayhouseWorktreeManager.detachForDeletion`), off the main actor and outside every task
/// and repository lock. A folder whose deletion fails, or is cut short because the process
/// quit, stays in the pending-deletion directory, and the next process's sweep deletes it.
@MainActor
package enum PlayhouseWorktreeDisposal {
    private static var deleting: Set<String> = []
    private static var sweptRoots: Set<String> = []

    package static func deleteInBackground(_ path: String, reason: String) {
        guard deleting.insert(path).inserted else { return }
        BridgeBackgroundWork.start(countsAsWorkForUpdate: false) {
            await delete(path, reason: reason)
            deleting.remove(path)
        }
    }

    /// Once per process and worktree root, deletes what earlier removals left in its
    /// pending-deletion directory. Costs a set lookup on every later request.
    package static func sweepOnce(root: URL) {
        let key = root.standardizedFileURL.path
        guard sweptRoots.insert(key).inserted else { return }
        BridgeBackgroundWork.start(countsAsWorkForUpdate: false) {
            let found = (try? await PlayhouseBackgroundOperation.run(priority: .background) {
                PlayhouseWorktreeManager.pendingDeletions(root: root)
            }) ?? []
            let leftovers = found.filter { deleting.insert($0).inserted }
            guard !leftovers.isEmpty else { return }
            PlayhouseDiagnostics.record("worktree.removal.sweep_started", fields: [
                "managedRoot": key, "count": String(leftovers.count)
            ])
            for path in leftovers {
                await delete(path, reason: "recovery")
                deleting.remove(path)
            }
        }
    }

    private static func delete(_ path: String, reason: String) async {
        let fields = ["pendingDeletionPath": path, "reason": reason]
        PlayhouseDiagnostics.record("worktree.removal.delete_started", fields: fields)
        let started = DispatchTime.now().uptimeNanoseconds
        var result = fields
        do {
            try await PlayhouseBackgroundOperation.run(priority: .background) {
                #if DEBUG
                // Tests hold the deletion back to see that nothing waits for it.
                if let delay = PlayhouseProcessEnvironment.current["PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS"].flatMap(TimeInterval.init), delay > 0 {
                    Thread.sleep(forTimeInterval: delay)
                }
                #endif
                try PlayhouseWorktreeManager.deletePendingFolder(path)
            }
            result["durationMilliseconds"] = String((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            PlayhouseDiagnostics.record("worktree.removal.delete_succeeded", fields: result)
        } catch {
            result.merge(PlayhouseDiagnostics.errorFields(error)) { _, new in new }
            result["durationMilliseconds"] = String((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            PlayhouseDiagnostics.record("worktree.removal.delete_failed", fields: result)
        }
    }
}
