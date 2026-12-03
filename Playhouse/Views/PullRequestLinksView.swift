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

    package init(number: Int, url: String, repository: String, state: String) {
        self.number = number
        self.url = url
        self.repository = repository
        self.state = state
    }
}

extension PullRequestLinkModel {
    /// Every pull request the task linked, each once: those merged before a
    /// renewed worktree ahead of the current ones, several per repository included.
    package static func links(of task: BoardTask) -> [PullRequestLinkModel] {
        links(current: task.repositoryWorktrees, past: task.pastRepositoryWorktrees)
    }

    package static func links(current: [RepositoryWorktreeRecord], past: [RepositoryWorktreeRecord]) -> [PullRequestLinkModel] {
        let records = past.filter(\.hasPullRequest) + current.filter(\.hasPullRequest)
        let worktreesPerRepository = Dictionary(grouping: records + current, by: \.repositoryPath)
            .mapValues { Set($0.map(\.branch)).count }
        var seen = Set<String>()
        // The newest record of a URL wins, so a relinked PR shows its current state.
        return Array(records.reversed().compactMap { record -> PullRequestLinkModel? in
            guard let number = record.pullRequestNumber, let url = record.pullRequestURL, seen.insert(url).inserted else { return nil }
            let name = URL(fileURLWithPath: record.repositoryPath).lastPathComponent
            return PullRequestLinkModel(
                number: number, url: url,
                repository: (worktreesPerRepository[record.repositoryPath] ?? 0) > 1 ? "\(name) (\(record.branch))" : name,
                state: record.pullRequestState ?? "open"
            )
        }.reversed())
    }

    /// The state's color: green while open, purple once merged, grey when closed.
    package var stateColor: String {
        switch state {
        case "merged": "purple"
        case "closed": "secondary"
        default: "green"
        }
    }
}

/// The task header's pull request links, composed only of plugin atoms: a
/// capsule per linked pull request, its merge icon colored by the state the
/// task last recorded, opening the pull request on GitHub.
package struct TaskHeaderPullRequestLinks: PHView {
    package let links: [PullRequestLinkModel]

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8)) {
            PHForEach(links, id: \.url) { link in
                AtomLink(
                    props: LinkProps(url: link.url),
                    common: AtomCommon(
                        testID: "task-header-pr-link-\(link.number)", label: "Pull request #\(link.number)", value: link.state,
                        help: "Open pull request #\(link.number) of \(link.repository) on GitHub · \(link.state)"
                    )
                ) {
                    AtomPanel(
                        props: PanelProps(fill: "primary", fillOpacity: 0.08, capsule: true, stroke: "primary", strokeOpacity: 0.14),
                        common: AtomCommon(padding: 7, paddingX: 10)
                    ) {
                        AtomStack(props: StackProps(axis: "h", spacing: 5)) {
                            AtomIcon(props: IconProps(name: PHIcon.arrowTriangleMerge.name, size: 11, weight: "semibold", color: link.stateColor))
                            AtomText(props: TextProps(text: "#\(link.number)", size: 13, weight: "semibold", design: "monospaced", color: "primary", lineLimit: 1))
                        }
                    }
                }
            }
        }
    }

    package init(links: [PullRequestLinkModel]) {
        self.links = links
    }
}
