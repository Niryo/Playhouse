import Foundation
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// The task card's pull request controls, the built-in plugin
/// `BuiltInPlugins.pullRequestsID`. It is written in Swift but composed only
/// of atoms, and it does only what a JavaScript plugin can:
/// - the create button runs `task.pr.create`;
/// - each linked pull request (and those of worktrees the task removed) is a
///   link coloured by what `task.pr.status` last reported; past two, the
///   ones the card has no room for open from a button in a `Popover`;
/// - in Review, a task whose pull requests have all merged gets a check that
///   moves it to Done (`Playhouse.ui.moveTask`, trusting the merge it just
///   saw), and one whose local branch and pull request have diverged is
///   synced with `task.pr.sync`; conflicts show as a red link, which the
///   Green and Merge modes fix;
/// - failures show as an alert (`Playhouse.ui.alert`); a probe failing the same way
///   again doesn't repeat it.
/// It probes when it appears, when the task moves (`task.statusChanged`) and
/// when the app comes to the front (`app.focus`), through the shared
/// `PluginThrottle` (`Playhouse.throttle`), and again a few minutes later
/// while checks are still running.
package struct PullRequestsPlugin: PHView {
    package let host: PluginHost
    package let props: [String: PluginValue]

    /// Each task's last probe, shared by every card showing the task, so a card rebuilt (on the
    /// way back to the board) keeps its colours while it probes again. A card is also rebuilt
    /// when its task moves to another column, and a probe or poll its earlier copy started can
    /// finish after that: the card on screen observes the result and shows it.
    /// A JavaScript plugin keeps the same in its saved state.
    private static var probes: [String: PullRequestProbe] = [:]
    @PHState private var isCreating = false
    @PHState private var isSyncing = false
    /// Each local/remote head pairing is synced once, so a repository the sync
    /// can't act on isn't retried in a loop.
    @PHState private var attemptedSyncSignature: String?
    @PHState private var isPollScheduled = false
    /// Whether the list of the pull requests the card has no room for is open.
    @PHState private var isListPresented = false

    private var task: [String: PluginValue] { props["task"]?.object ?? [:] }
    private var taskID: String { task["id"]?.string ?? "" }
    private var status: String { task["status"]?.string ?? "" }
    private var isInReview: Bool { status == TaskStatus.review.rawValue }
    private var repositories: [[String: PluginValue]] { props["repositories"]?.array?.compactMap(\.object) ?? [] }

    private struct PullRequestLink: Equatable {
        var repositoryPath: String
        var worktreePath: String
        var branch: String
        var number: Int
        var url: String
        var merged: Bool
        var closed: Bool
    }

    private static func link(_ owner: [String: PluginValue], _ pullRequest: [String: PluginValue]?) -> PullRequestLink? {
        guard let pullRequest, let number = pullRequest["number"]?.int, let url = pullRequest["url"]?.string, URL(string: url) != nil else { return nil }
        return PullRequestLink(
            repositoryPath: owner["repositoryPath"]?.string ?? "", worktreePath: owner["worktreePath"]?.string ?? "",
            branch: owner["branch"]?.string ?? "", number: number, url: url,
            merged: pullRequest["merged"] == .bool(true), closed: pullRequest["closed"] == .bool(true)
        )
    }

    private var states: [PullRequestReviewState]? { Self.probe(of: taskID).states }

    private func remember(_ states: [PullRequestReviewState]?) {
        Self.probe(of: taskID).states = states
    }

    private static func probe(of taskID: String) -> PullRequestProbe {
        if let probe = probes[taskID] { return probe }
        let probe = PullRequestProbe()
        probes[taskID] = probe
        return probe
    }

    /// Pull requests linked by URL alone, with no worktree; probed and shown like the rest.
    private var linkOnly: [PullRequestLink] {
        (props["linkedPullRequests"]?.array ?? []).compactMap { $0.object.flatMap { Self.link($0, $0) } }
    }
    private var worktreeLinked: [PullRequestLink] { repositories.compactMap { Self.link($0, $0["pullRequest"]?.object) } }
    private var linked: [PullRequestLink] { worktreeLinked + linkOnly }
    /// Linked pull requests still open or merged; a closed one shows grey and is never acted on.
    private var active: [PullRequestLink] { linked.filter { !$0.closed } }
    private var pastLinks: [PullRequestLink] {
        let current = Set(linked.map(\.url))
        return (props["pastPullRequests"]?.array ?? []).compactMap { $0.object.flatMap { Self.link($0, $0) } }.filter { !current.contains($0.url) }
    }
    /// Started worktrees with no pull request yet: a probe looks one up on GitHub for each.
    private var undetected: [[String: PluginValue]] {
        repositories.filter { $0["isPending"] != .bool(true) && ($0["pullRequest"]?.object == nil || $0["pullRequest"]?.object?["closed"] == .bool(true)) }
    }
    /// Help names the branch once a repository has several worktrees on the task.
    private func displayName(_ link: PullRequestLink) -> String {
        let name = URL(fileURLWithPath: link.repositoryPath).lastPathComponent
        let siblings = (repositories + (props["pastPullRequests"]?.array?.compactMap(\.object) ?? []))
            .filter { $0["repositoryPath"]?.string == link.repositoryPath }
        return siblings.count > 1 && !link.branch.isEmpty ? "\(name) (\(link.branch))" : name
    }

    /// What decides when to probe: the task, its column, its linked pull requests and its worktrees.
    private var probeKey: String {
        "\(taskID):\(status):\(linked.map { "\($0.number)\($0.merged)\($0.closed)" }.joined(separator: ",")):\(repositories.map { $0["branch"]?.string ?? "" }.joined(separator: ","))"
    }
    private var throttleKey: String { "pr-status:\(taskID)" }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 5)) {
            controls
        }
        .task(id: probeKey) { requestProbe() }
        .phOnAppActivation { requestProbe() }
    }

    // MARK: Controls

    @PHViewBuilder
    private var controls: some PHView {
        if status != TaskStatus.backlog.rawValue {
            if !repositories.isEmpty, let create = createButton {
                AtomButton(
                    props: ButtonProps(style: "borderless", emphasis: 10, disabled: isCreating),
                    common: AtomCommon(testID: "task-create-pr-\(taskID)", label: create.label, help: create.help, width: 30, height: 30),
                    action: createPullRequests
                ) {
                    if isCreating {
                        AtomSpinner(props: SpinnerProps(size: "mini"))
                    } else {
                        AtomText(props: TextProps(text: create.title, size: 10, weight: "semibold"))
                    }
                }
            }
            if allMerged {
                // The capsule hugs the small check and the 30 pt slot centers it.
                AtomStack(props: StackProps(axis: "h"), common: AtomCommon(width: 30, height: 30)) {
                    AtomButton(
                        props: ButtonProps(style: "borderless", emphasis: 10, overhang: true),
                        common: AtomCommon(testID: "task-complete-merged-pr-\(taskID)", label: "Green checkmark. Complete task, all linked pull requests merged", help: "Complete task: all linked pull requests have merged"),
                        action: { ui("moveTask", ["taskID": .string(taskID), "status": .string(TaskStatus.done.rawValue), "pullRequestsMerged": .bool(true)]) }
                    ) {
                        AtomIcon(props: IconProps(name: PHIcon.checkmark.name, size: 11, weight: "bold", color: "green"))
                    }
                }
            } else {
                links
            }
        } else {
            links
        }
    }

    /// A pull request as the card shows it, with the colour its state gives it.
    private struct ShownLink {
        var link: PullRequestLink
        var health: PullRequestHealth?
        /// From before the task renewed or switched its worktree's branch.
        var past: Bool
        /// Still open on a current worktree or URL link: not merged, closed or past.
        var isActive: Bool { !past && !link.closed && health != .merged }
    }

    /// Every pull request the card shows, oldest first: those from before the
    /// task renewed its worktree (merged ones in purple) ahead of the current ones.
    private var shownLinks: [ShownLink] {
        // A pull request linked by URL alone shows whatever the task's repositories.
        let current = (status != TaskStatus.backlog.rawValue && !repositories.isEmpty ? worktreeLinked : []) + linkOnly
        return pastLinks.map { ShownLink(link: $0, health: $0.closed ? nil : $0.merged ? .merged : nil, past: true) }
            + current.map { ShownLink(link: $0, health: $0.closed ? nil : health(of: $0), past: false) }
    }

    /// The card has room for two pull request numbers. Up to two show as they
    /// are; past that, a single active one stays on the card beside a button
    /// listing the rest (merged, closed or past), and several active ones all
    /// move into the list, active ones first and each group oldest first.
    private var linkLayout: (inline: [ShownLink], listed: [ShownLink]) {
        let all = shownLinks
        guard all.count > Self.inlineLimit else { return (all, []) }
        let active = all.filter(\.isActive)
        let inactive = all.filter { !$0.isActive }
        return active.count > 1 ? ([], active + inactive) : (active, inactive)
    }

    private static let inlineLimit = 2

    @PHViewBuilder
    private var links: some PHView {
        let layout = linkLayout
        PHForEach(layout.inline, id: \.link.url) { linkView($0, inList: false) }
        if !layout.listed.isEmpty {
            listButton(layout.listed)
        }
    }

    /// A pull request's number linking to it, coloured by its state; in the
    /// list it is followed by its repository and state.
    private func linkView(_ shown: ShownLink, inList: Bool) -> some PHView {
        let link = shown.link
        let state = link.closed ? "closed" : shown.health.map(Self.healthDescription) ?? (shown.past ? "past" : "")
        let color = link.closed ? "secondary" : Self.healthColor(shown.health)
        return AtomLink(
            props: LinkProps(url: link.url, emphasis: 5),
            common: AtomCommon(
                testID: "task-pr-link-\(taskID)-\(link.number)", label: "#\(link.number)",
                value: link.closed ? "closed" : shown.health?.rawValue ?? "unknown",
                help: displayName(link) + (state.isEmpty ? "" : " · \(state)") + (problem(of: link).map { " · \($0)" } ?? ""),
                minWidth: 30, minHeight: inList ? 22 : 30
            )
        ) {
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomText(props: TextProps(text: "#\(link.number)", size: inList ? 12 : 10, weight: "semibold", design: "monospaced", color: color))
                if inList {
                    AtomText(props: TextProps(text: displayName(link), size: 12, color: "primary", lineLimit: 1))
                    AtomSpacer()
                    AtomText(props: TextProps(text: state, size: 11, color: "secondary", lineLimit: 1))
                }
            }
        }
    }

    /// The button opening the list of the pull requests the card has no room
    /// for: "N past" when none of them is active, "N PRs" when it lists them all.
    private func listButton(_ listed: [ShownLink]) -> some PHView {
        let pastOnly = !listed.contains(where: \.isActive)
        let title = pastOnly ? "\(listed.count) past" : "\(listed.count) PRs"
        return AtomPopover(
            props: PopoverProps(isPresented: isListPresented, arrowEdge: "bottom", width: 280, inset: 12),
            common: AtomCommon(testID: "task-pr-list-popover-\(taskID)"),
            onDismiss: { isListPresented = false },
            anchor: {
                AtomButton(
                    props: ButtonProps(style: "borderless", emphasis: 10),
                    common: AtomCommon(
                        testID: "task-pr-list-button-\(taskID)",
                        label: pastOnly ? "\(title). Show past pull requests" : "\(title). Show pull requests",
                        value: pastOnly ? "past" : "all",
                        help: pastOnly ? "Show the task's merged, closed and earlier pull requests" : "Show the task's pull requests",
                        height: 30, minWidth: 30
                    ),
                    action: { isListPresented.toggle() }
                ) {
                    AtomText(props: TextProps(text: title, size: 10, weight: "semibold", color: pastOnly ? "purple" : "accent", lineLimit: 1))
                }
            },
            content: {
                AtomStack(props: StackProps(axis: "v", spacing: 8, align: "leading")) {
                    AtomText(props: TextProps(text: pastOnly ? "Past pull requests" : "Pull requests", size: 11, weight: "semibold", color: "secondary"))
                    AtomStack(props: StackProps(axis: "v", spacing: 4, align: "leading", group: true), common: AtomCommon(testID: "task-pr-list-\(taskID)")) {
                        PHForEach(listed, id: \.link.url) { linkView($0, inList: true) }
                    }
                }
            }
        )
    }

    private struct CreateButton {
        var title: String
        var label: String
        var help: String
    }

    /// Repositories PR creation found unchanged drop out of the count, so a
    /// two-repository task that changed one offers a single "PR". While the
    /// task is worked on with no pull request yet, the mode pill alone stands
    /// in for the button: the mode opens the pull request when the task reaches
    /// Review. From Review on, the button shows beside the pill.
    private var createButton: CreateButton? {
        let awaiting = repositories.filter { $0["awaitsPullRequest"] == .bool(true) }
        let started = repositories.filter { $0["isPending"] != .bool(true) }
        let plural = (awaiting.isEmpty ? started : awaiting).count > 1
        if linked.isEmpty {
            guard ![TaskStatus.inProgress, .blocked, .waitingResponse].map(\.rawValue).contains(status) else { return nil }
            return CreateButton(
                title: plural ? "PRs" : "PR",
                label: plural ? "PRs. Create pull requests for each repository linked to this task" : "PR. Create a pull request for each repository linked to this task",
                help: "Create a pull request for each repository linked to this task"
            )
        }
        guard !awaiting.isEmpty else { return nil }
        return CreateButton(
            title: plural ? "PRs" : "PR",
            label: plural ? "PRs. Create pull requests for repositories without a linked pull request" : "PR. Create a pull request for the repository without a linked pull request",
            help: "Create pull requests for repositories without a linked pull request"
        )
    }

    /// Every linked pull request merged, as the task recorded them or as last
    /// probed. A merge is final, so a recorded one (the pull request mode's)
    /// counts even when the last probe ran before it: the probe its `probeKey`
    /// change asks for can be throttled or answered from the shared cache.
    private var allMerged: Bool {
        guard isInReview, !linked.isEmpty else { return false }
        guard let states, !states.isEmpty else { return linked.allSatisfy(\.merged) }
        return linked.allSatisfy { link in
            link.merged || states.contains { $0.merged && $0.url == link.url }
        }
    }

    /// A link keeps its last probed colour while the task is worked on, and
    /// shows merged once the task recorded it so, even before a probe sees it.
    private func health(of link: PullRequestLink) -> PullRequestHealth? {
        if link.merged { return .merged }
        return states?.first { $0.number == link.number && $0.worktreePath == link.worktreePath }?.health
            ?? states?.first { $0.number == link.number && $0.repositoryPath == link.repositoryPath }?.health
            ?? states?.first { $0.number == link.number }?.health
    }

    /// Why autopilot couldn't check out a pull request linked by URL alone, as last probed.
    private func problem(of link: PullRequestLink) -> String? {
        guard link.worktreePath.isEmpty else { return nil }
        return states?.first { $0.linkOnly == true && $0.url == link.url }?.problem
    }

    package static func healthColor(_ health: PullRequestHealth?) -> String {
        switch health {
        case .green: "green"
        case .red: "red"
        case .pending: "blue"
        case .merged: "purple"
        case .closed: "secondary"
        case nil: "accent"
        }
    }

    package static func healthDescription(_ health: PullRequestHealth) -> String {
        switch health {
        case .green: "checks passing"
        case .red: "checks failing or conflicted"
        case .pending: "checks running"
        case .merged: "merged"
        case .closed: "closed"
        }
    }

    // MARK: Actions

    private func ui(_ name: String, _ arguments: [String: PluginValue]) {
        Task { try? await host.call("ui", name, arguments) }
    }

    private func alert(_ error: Error) async {
        // A probe or sync still in flight when its task was deleted (the card leaves the board
        // as the delete is confirmed) has nothing left to report.
        if (error as? PluginHostError)?.code == "not_found" { return }
        try? await host.call("ui", "alert", ["title": .string("Pull request operation failed"), "message": .string(PullRequestModePlugin.message(error))])
    }

    private func createPullRequests() {
        guard !isCreating else { return }
        isCreating = true
        let taskID = taskID
        Task {
            defer { isCreating = false }
            do {
                try await host.call("bridge", "task.pr.create", ["taskID": .string(taskID)])
            } catch {
                await alert(error)
            }
        }
    }

    // MARK: Probing

    /// Open pull requests are worth asking GitHub about; in Review, so are
    /// merged ones, since the merged check follows the latest probe. A started
    /// worktree without one is too: the probe records a pull request opened
    /// outside Playhouse for its branch.
    private var shouldProbe: Bool {
        status != TaskStatus.backlog.rawValue && status != TaskStatus.done.rawValue
            && (!undetected.isEmpty || (isInReview ? !active.isEmpty : active.contains { !$0.merged }))
    }

    private func requestProbe(resetCooldown: Bool = false) {
        guard shouldProbe else {
            if linked.isEmpty { remember(nil) }
            return
        }
        if resetCooldown { PluginThrottle.shared.reset(throttleKey) }
        PluginThrottle.shared.run(throttleKey) { await probe() }
    }

    private func probe() async {
        let taskID = taskID
        guard shouldProbe else { return }
        do {
            let probed = try await host.bridge("task.pr.status", ["taskID": .string(taskID), "shared": .bool(true)], as: [PullRequestReviewState].self)
            guard taskID == self.taskID else { return }
            Self.probe(of: taskID).alertedFailure = nil
            // An empty answer is a store that hasn't caught up yet; keep the colours.
            if !probed.isEmpty { remember(probed) }
            if isInReview { syncIfNeeded(probed) }
            if probed.contains(where: { $0.health == .pending }) { schedulePoll() }
        } catch {
            // A card that already knows its task left Review stays quiet. One still holding
            // Review when the task moved to Done is answered by the daemon, whose status read
            // reports no state for a Done task whose worktrees are gone.
            guard taskID == self.taskID, isInReview else { return }
            // A probe that keeps failing the same way alerts once, not on every refresh.
            let message = PullRequestModePlugin.message(error)
            guard Self.probe(of: taskID).alertedFailure != message else { return }
            Self.probe(of: taskID).alertedFailure = message
            await alert(error)
        }
    }

    /// While checks run, look again in a few minutes.
    private func schedulePoll() {
        guard !isPollScheduled else { return }
        isPollScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(PullRequestModeService.pollInterval))
            isPollScheduled = false
            requestProbe()
        }
    }

    /// A reviewed task must not hold local-only pull request changes: when the
    /// local and remote heads of a mergeable PR differ, `task.pr.sync` commits,
    /// merges the remote PR commits and pushes. The daemon moves the task to
    /// Blocked when a sync fails.
    private func syncIfNeeded(_ states: [PullRequestReviewState]) {
        let needsSync = states.contains { !$0.merged && !$0.hasConflicts && $0.headRefOid != nil && $0.headRefOid != $0.localHeadOid }
        guard needsSync, !isSyncing else { return }
        let signature = states.map { "\($0.number):\($0.headRefOid ?? "-"):\($0.localHeadOid ?? "-")" }.sorted().joined(separator: "|")
        guard attemptedSyncSignature != signature else { return }
        attemptedSyncSignature = signature
        isSyncing = true
        let taskID = taskID
        Task {
            defer { isSyncing = false }
            do {
                let outcome = try await host.bridge("task.pr.sync", ["taskID": .string(taskID)], as: PullRequestSyncOutcome.self)
                if outcome.skipped != nil {
                    // An active turn owns the worktree; a later probe retries.
                    attemptedSyncSignature = nil
                    return
                }
                guard outcome.records.contains(where: { $0.action.hasSuffix("pushed") }) else { return }
                requestProbe(resetCooldown: true)
            } catch {
                attemptedSyncSignature = nil
                await alert(error)
            }
        }
    }

    package init(host: PluginHost, props: [String: PluginValue]) {
        self.host = host
        self.props = props
    }
}

/// One task's last pull request probe (see `PullRequestsPlugin.probes`).
@MainActor @Observable
private final class PullRequestProbe {
    var states: [PullRequestReviewState]?
    /// The failure the last alert showed, until a probe succeeds again.
    var alertedFailure: String?
}
