import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// A pull request the task linked, as the Done archive's chips and the task
/// header's links show it.
package struct PullRequestLinkModel: Codable, Equatable, Sendable {
    package var number: Int
    package var url: String
    /// The repository's folder name, with the worktree's branch when the
    /// task has several worktrees of it, or "owner/name" for a pull request
    /// linked by URL alone; the chip's help.
    package var repository: String
    /// "open", "merged" or "closed", the chip's value and the end of its help.
    package var state: String
    /// The repository's short name, which the task header's chip shows: the
    /// folder's name, or the GitHub repository's name without its owner.
    package var name: String?

    package init(number: Int, url: String, repository: String, state: String, name: String? = nil) {
        self.number = number
        self.url = url
        self.repository = repository
        self.state = state
        self.name = name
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
        records.map {
            PullRequestLinkModel(
                number: $0.number, url: $0.url, repository: $0.repository, state: $0.pullRequestState,
                name: $0.repository.split(separator: "/").last.map(String.init) ?? $0.repository
            )
        }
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
                state: record.pullRequestState ?? "open",
                name: name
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

/// The task header's pull request links that no repository chip holds (linked
/// by URL alone, or their repository left the task), composed only of plugin
/// atoms: one chip per repository, like a repository chip, its repository's
/// name and then each of its pull requests' numbers colored by the state the
/// task last recorded, opening the pull request on GitHub. With no worktree
/// behind it the name opens no settings. Every other pull request is linked
/// inside its repository chip.
package struct TaskHeaderPullRequestLinks: PHView {
    /// A chip's repository name and its pull requests, in the order they were linked.
    struct Group: Equatable {
        var name: String
        var links: [PullRequestLinkModel]

        /// The name's help: each distinct repository its links name ("owner/name"
        /// for a URL-linked one), so owners sharing a name are told apart.
        var help: String {
            links.map(\.repository).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
        }
    }

    package let links: [PullRequestLinkModel]

    /// The links grouped by repository name, each group where its first link was.
    var groups: [Group] {
        links.reduce(into: [Group]()) { groups, link in
            let name = link.name ?? link.repository
            if let index = groups.firstIndex(where: { $0.name == name }) {
                groups[index].links.append(link)
            } else {
                groups.append(Group(name: name, links: [link]))
            }
        }
    }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 10)) {
            PHForEach(groups, id: \.name) { group in
                RepositoryChipCapsule(testID: "task-header-pr-chip-\(group.name)") {
                    RepositoryChipName(
                        name: group.name, accent: "themeAccent", textID: "task-header-pr-repository-\(group.name)",
                        common: AtomCommon(help: group.help, padding: 7, paddingX: 5.5)
                    )
                    PHForEach(group.links, id: \.url) { link in
                        PullRequestLink(link: link, padding: PullRequestLink.chipPadding)
                    }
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
    /// What pads a pull request's link right of a repository chip's name.
    package static var chipPadding: AtomCommon { AtomCommon(paddingY: 7, paddingLeading: 1, paddingTrailing: 7) }

    package let link: PullRequestLinkModel
    package var prefix = ""
    package var padding = AtomCommon()

    package var body: some PHView {
        AtomLink(
            props: LinkProps(url: link.url),
            common: AtomCommon(
                testID: "\(prefix)task-header-pr-link-\(link.number)", label: "Pull request #\(link.number)", value: link.state,
                help: "Open pull request #\(link.number) of \(link.repository) on GitHub · \(link.state)"
            )
        ) {
            AtomText(props: TextProps(text: "#\(link.number)", size: 13, weight: "semibold", design: "monospaced", color: link.stateColor, lineLimit: 1), common: padding)
        }
    }

    package init(link: PullRequestLinkModel, prefix: String = "", padding: AtomCommon = AtomCommon()) {
        self.link = link
        self.prefix = prefix
        self.padding = padding
    }
}
