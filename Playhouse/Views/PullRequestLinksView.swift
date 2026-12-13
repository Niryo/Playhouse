import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// A pull request the task linked, as the Done archive's chips and the task
/// header's links show it.
package struct PullRequestLinkModel: Codable, Equatable {
    package var number: Int
    package var url: String
    /// The repository's folder name, with the worktree's branch when the
    /// task has several worktrees of it; the chip's help.
    package var repository: String
    /// "open", "merged" or "closed", the chip's value and the end of its help.
    package var state: String
    package var isLinkOnly: Bool?

    package var title: String {
        let reference = "#\(number)"
        guard isLinkOnly == true, let name = repository.split(separator: "/").last else { return reference }
        return "\(name) \(reference)"
    }

    package init(number: Int, url: String, repository: String, state: String, isLinkOnly: Bool? = nil) {
        self.number = number
        self.url = url
        self.repository = repository
        self.state = state
        self.isLinkOnly = isLinkOnly
    }
}

extension PullRequestLinkModel {
    /// Every pull request the task linked, each once: those merged before a
    /// renewed worktree ahead of the current ones, several per repository included.
    package static func links(of task: BoardTask) -> [PullRequestLinkModel] {
        links(current: task.repositoryWorktrees, past: task.pastRepositoryWorktrees) + links(linkOnly: task.linkedPullRequests)
    }

    /// Pull requests linked by URL alone, named by their GitHub repository; no chip holds them.
    package static func links(linkOnly records: [LinkedPullRequestRecord]) -> [PullRequestLinkModel] {
        records.map { PullRequestLinkModel(number: $0.number, url: $0.url, repository: $0.repository, state: $0.pullRequestState, isLinkOnly: true) }
    }

    package static func links(current: [RepositoryWorktreeRecord], past: [RepositoryWorktreeRecord]) -> [PullRequestLinkModel] {
        linkedRecords(current: current, past: past).map(\.link)
    }

    /// The same links, each with the worktree record that holds it, which
    /// places it in its repository chip.
    package static func linkedRecords(current: [RepositoryWorktreeRecord], past: [RepositoryWorktreeRecord]) -> [(record: RepositoryWorktreeRecord, link: PullRequestLinkModel)] {
        let records = past.filter(\.hasPullRequest) + current.filter(\.hasPullRequest)
        let worktreesPerRepository = Dictionary(grouping: records + current, by: \.repositoryPath)
            .mapValues { Set($0.map(\.branch)).count }
        var seen = Set<String>()
        // The newest record of a URL wins, so a relinked PR shows its current state.
        return Array(records.reversed().compactMap { record -> (record: RepositoryWorktreeRecord, link: PullRequestLinkModel)? in
            guard let number = record.pullRequestNumber, let url = record.pullRequestURL, seen.insert(url).inserted else { return nil }
            let name = URL(fileURLWithPath: record.repositoryPath).lastPathComponent
            return (record, PullRequestLinkModel(
                number: number, url: url,
                repository: (worktreesPerRepository[record.repositoryPath] ?? 0) > 1 ? "\(name) (\(record.branch))" : name,
                state: record.pullRequestState ?? "open"
            ))
        }.reversed())
    }

    /// The state's color: green while open, purple once merged, grey when closed.
    /// Grey is a plain color: a link's hierarchical secondary style would take its tint.
    package var stateColor: String {
        switch state {
        case "merged": "purple"
        case "closed": "gray"
        default: "green"
        }
    }
}

/// The task header's pull request links that no repository chip holds (their
/// repository left the task), composed only of plugin atoms: a capsule per
/// linked pull request, its number colored by the state the task last
/// recorded, opening the pull request on GitHub. Every other pull request is
/// linked inside its repository chip.
package struct TaskHeaderPullRequestLinks: PHView {
    package let links: [PullRequestLinkModel]

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8)) {
            PHForEach(links, id: \.url) { link in
                AtomPanel(
                    props: PanelProps(fill: "primary", fillOpacity: 0.08, capsule: true, stroke: "primary", strokeOpacity: 0.14),
                    common: AtomCommon(padding: 0)
                ) {
                    PullRequestLink(link: link, padding: AtomCommon(padding: 7, paddingX: 10))
                }
            }
        }
    }

    package init(links: [PullRequestLinkModel]) {
        self.links = links
    }
}

/// A pull request's link, as a repository chip and the header show it: its
/// number in the task card's style, colored by the recorded state, opening the pull
/// request on GitHub. `padding` pads its content, so the padding is clickable.
package struct PullRequestLink: PHView {
    package let link: PullRequestLinkModel
    package var prefix = ""
    package var padding = AtomCommon()

    package var body: some PHView {
        AtomLink(
            props: LinkProps(url: link.url),
            common: AtomCommon(
                testID: "\(prefix)task-header-pr-link-\(link.number)", label: "Pull request \(link.title)", value: link.state,
                help: "Open pull request #\(link.number) of \(link.repository) on GitHub · \(link.state)"
            )
        ) {
            AtomText(props: TextProps(text: link.title, size: 13, weight: "semibold", design: "monospaced", color: link.stateColor, lineLimit: 1), common: padding)
        }
    }

    package init(link: PullRequestLinkModel, prefix: String = "", padding: AtomCommon = AtomCommon()) {
        self.link = link
        self.prefix = prefix
        self.padding = padding
    }
}
