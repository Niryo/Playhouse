import Foundation
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// Per-board archive state projected only by the overlaid panel.
@MainActor
@Observable
package final class DoneArchiveState {
    package var isPresented = false
    package var search = ""
    package var isSearching = false
    package var searchResults: [DoneArchiveModel.Row]?
    package var searchActionTasks: [UUID: BoardTask] = [:]
    package var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    package func updateSearch(_ value: String) {
        let previous = query
        search = value
        if query != previous {
            searchResults = nil
            isSearching = !query.isEmpty
        }
    }
    package var tasks: [BoardTask] = []
    package var offset = 0
    package var hasMore = true
    package var isLoadingPage = false
}

@MainActor
struct DoneArchiveOverlay<Panel: PHView>: PHViewModifier {
    let state: DoneArchiveState
    let boardIsVisible: Bool
    let refresh: () async -> Void
    @PHViewBuilder let panel: () -> Panel

    func body(content: Content) -> some PHView {
        content
            .atomSidePanel(
                SidePanelProps(isPresented: false, width: 340),
                common: AtomCommon(testID: "done-archive-panel"),
                presentation: { state.isPresented && boardIsVisible }
            ) {
                panel().task(id: state.query) {
                    await refresh()
                }
            }
    }
}

/// What the Done archive shows, already derived from the loaded or searched
/// completed tasks: plain values the native archive and the catalog's
/// JavaScript copy (catalog/DoneArchive.js, as `Playhouse.props.doneArchive`)
/// compose the same way. `prefix` is empty on the board; the catalog's native
/// copy sets one so the two sides never share accessibility identifiers.
package struct DoneArchiveModel: Codable, Equatable {
    /// A row's pull request actions: the Create button while a repository
    /// still awaits one, then a chip per linked pull request.
    package struct PullRequests: Codable, Equatable, Sendable {
        package struct Create: Codable, Equatable, Sendable {
            /// "PR", or "PRs" for several repositories.
            package var title: String
            package var busy: Bool
            package var label: String
            package var help: String

            package init(title: String, busy: Bool, label: String, help: String) {
                self.title = title
                self.busy = busy
                self.label = label
                self.help = help
            }
        }

        /// A chip per linked pull request, the task header's own links.
        package typealias Link = PullRequestLinkModel

        package var create: Create?
        package var links: [Link]

        package init(create: Create? = nil, links: [Link]) {
            self.create = create
            self.links = links
        }
    }

    package struct Row: Codable, Equatable, Sendable {
        /// The task's UUID.
        package var id: String
        package var title: String
        /// The task's creation date, formatted.
        package var date: String
        /// Only a task with repositories has pull request actions.
        package var pullRequests: PullRequests?

        package init(id: String, title: String, date: String, pullRequests: PullRequests? = nil) {
            self.id = id
            self.title = title
            self.date = date
            self.pullRequests = pullRequests
        }
    }

    package var prefix: String
    package var search: String
    package var rows: [Row]
    /// Shown instead of the list: No completed tasks, or No matching tasks.
    package var emptyMessage: String?
    /// A page is still loading.
    package var loading: Bool
    package var searching: Bool?
    /// "40 tasks loaded", the list's accessibility value.
    package var loadedValue: String
    /// The Done status color, as #RRGGBB.
    package var accent: String

    package init(prefix: String = "", search: String, rows: [Row], emptyMessage: String?, loading: Bool, loadedCount: Int, searching: Bool = false) {
        self.prefix = prefix
        self.search = search
        self.rows = rows
        self.emptyMessage = emptyMessage
        self.loading = loading
        self.searching = searching
        loadedValue = "\(loadedCount) tasks loaded"
        accent = AtomColor.hex(TaskStatus.done.accent)
    }

    /// A completed task's row, its pull request actions as the board offers them.
    package static func row(_ task: BoardTask, isCreatingPullRequests: Bool) -> Row {
        row(id: task.id, title: task.title, date: task.createdAt, repositories: task.repositoryWorktrees,
            past: task.pastRepositoryWorktrees, linked: task.linkedPullRequests, busy: isCreatingPullRequests)
    }

    package static func row(_ task: ArchiveTaskSummary, isCreatingPullRequests: Bool) -> Row {
        row(id: task.id, title: task.title, date: task.createdAt, repositories: task.repositoryWorktrees,
            past: task.pastRepositoryWorktrees, linked: task.linkedPullRequests, busy: isCreatingPullRequests)
    }

    private static func row(
        id: UUID, title: String, date: Date, repositories: [RepositoryWorktreeRecord],
        past: [RepositoryWorktreeRecord], linked: [LinkedPullRequestRecord], busy: Bool
    ) -> Row {
        Row(
            id: id.uuidString,
            title: title,
            date: date.playhouseFormatted(date: .long, time: .omitted),
            pullRequests: repositories.isEmpty ? nil : pullRequests(repositories, past: past, linked: linked, busy: busy)
        )
    }

    private static func pullRequests(
        _ repositories: [RepositoryWorktreeRecord], past: [RepositoryWorktreeRecord], linked: [LinkedPullRequestRecord], busy: Bool
    ) -> PullRequests {
        let linkedWorktrees = repositories.filter { $0.pullRequestNumber != nil && $0.pullRequestURL != nil }
        let awaiting = repositories.filter(\.awaitsPullRequest)
        let started = repositories.filter { !$0.isPending }
        let hasMultipleRepositories = (awaiting.isEmpty ? started : awaiting).count > 1
        let title = hasMultipleRepositories ? "PRs" : "PR"
        var create: PullRequests.Create?
        if linkedWorktrees.isEmpty {
            create = .init(
                title: title, busy: busy,
                label: hasMultipleRepositories ? "PRs. Create pull requests for each repository linked to this completed task" : "PR. Create a pull request for each repository linked to this completed task",
                help: "Create a pull request for each repository linked to this completed task"
            )
        } else if !awaiting.isEmpty {
            create = .init(
                title: title, busy: busy,
                label: hasMultipleRepositories ? "PRs. Create pull requests for repositories without a linked pull request" : "PR. Create a pull request for the repository without a linked pull request",
                help: "Create pull requests for repositories without a linked pull request"
            )
        }
        let links = PullRequestLinkModel.links(current: repositories, past: past)
            + PullRequestLinkModel.links(linkOnly: linked)
        return PullRequests(create: create, links: links)
    }
}

/// What the archive's controls do; the board, or the catalog's demo, owns the state.
package struct DoneArchiveActions {
    package var close: () -> Void
    package var search: (String) -> Void
    /// Opens the task with this id.
    package var open: (String) -> Void
    package var createPullRequests: (String) -> Void
    /// The end of the list scrolled into view.
    package var loadMore: () -> Void

    package init(close: @escaping () -> Void, search: @escaping (String) -> Void, open: @escaping (String) -> Void, createPullRequests: @escaping (String) -> Void, loadMore: @escaping () -> Void) {
        self.close = close
        self.search = search
        self.open = open
        self.createPullRequests = createPullRequests
        self.loadMore = loadMore
    }
}

/// The Done archive's content, composed only of plugin atoms (Plugins/Atoms),
/// so a plugin building it from the same atoms looks identical: the title and
/// close button, a divider, the search field on a rounded fill, then the empty
/// message or the lazy list of rows, each a button opening its task beside
/// its pull request actions. The board presents it in a SidePanel atom.
package struct DoneArchivePanel: PHView {
    package let model: DoneArchiveModel
    package let actions: DoneArchiveActions

    private var prefix: String { model.prefix }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "v", spacing: 0)) {
            AtomStack(props: StackProps(axis: "h"), common: AtomCommon(padding: 16)) {
                AtomText(props: TextProps(text: "Done tasks", size: 14, weight: "semibold"), common: AtomCommon(testID: "\(prefix)done-archive-title"))
                AtomSpacer()
                AtomButton(common: AtomCommon(testID: "\(prefix)close-done-archive-button", label: "Close done tasks", help: "Close done tasks"), action: actions.close) {
                    AtomIcon(props: IconProps(name: PHIcon.xmark.name))
                }
            }
            AtomDivider()
            AtomStack(props: StackProps(axis: "v"), common: AtomCommon(fillWidth: true, padding: 12)) {
                AtomStack(
                    props: StackProps(axis: "h", spacing: 8, fill: "primary", fillOpacity: 0.045, cornerRadius: 9),
                    common: AtomCommon(fillWidth: true, padding: 10)
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.magnifyingglass.name, color: "secondary"))
                    AtomTextField(
                        props: TextFieldProps(text: model.search, placeholder: "Search tasks and conversations", style: "plain"),
                        common: AtomCommon(testID: "\(prefix)done-archive-search"),
                        onChange: actions.search
                    )
                    if !model.search.isEmpty {
                        AtomButton(
                            common: AtomCommon(testID: "\(prefix)clear-archive-search-button", label: "Clear archive search", help: "Clear archive search"),
                            action: { actions.search("") }
                        ) {
                            AtomIcon(props: IconProps(name: PHIcon.xmarkCircleFill.name, color: "secondary"))
                        }
                    }
                }
            }
            if model.searching == true {
                AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(fillWidth: true, padding: 8)) {
                    AtomSpinner()
                    AtomText(
                        props: TextProps(text: "Searching conversations…", size: 12, color: "secondary"),
                        common: AtomCommon(testID: "\(prefix)done-archive-searching")
                    )
                }
            }
            if let message = model.emptyMessage {
                AtomStack(props: StackProps(axis: "v", align: "center", fillOpacity: 0), common: AtomCommon(fillWidth: true)) {
                    AtomSpacer()
                    AtomText(props: TextProps(text: message, size: 12, color: "secondary"), common: AtomCommon(testID: "\(prefix)done-archive-empty-state"))
                    AtomSpacer()
                }
            } else {
                AtomScroll(
                    props: ScrollProps(spacing: 5),
                    common: AtomCommon(testID: "\(prefix)done-archive-list", value: model.loadedValue),
                    onEndReached: actions.loadMore
                ) {
                    AtomStack(props: StackProps(spacing: 5, align: "leading", lazy: true)) {
                        PHForEach(model.rows, id: \.id) { row in
                            rowView(row)
                        }
                    }
                    if model.loading {
                        AtomStack(props: StackProps(axis: "h"), common: AtomCommon(fillWidth: true, padding: 12)) {
                            AtomSpacer()
                            AtomSpinner()
                            AtomSpacer()
                        }
                    }
                }
            }
        }
    }

    private func rowView(_ row: DoneArchiveModel.Row) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 0), common: AtomCommon(paddingX: 10)) {
            AtomButton(
                common: AtomCommon(testID: "\(prefix)done-archive-task-\(row.id)", help: "Open task: \(row.title)", fillWidth: true),
                action: { actions.open(row.id) }
            ) {
                AtomStack(props: StackProps(axis: "h", spacing: 10), common: AtomCommon(fillWidth: true, padding: 10)) {
                    AtomIcon(props: IconProps(name: PHIcon.checkmarkCircleFill.name, color: model.accent))
                    AtomStack(props: StackProps(axis: "v", spacing: 3, align: "leading")) {
                        AtomText(props: TextProps(text: row.title, size: 12, weight: "medium", lineLimit: 1))
                        AtomText(props: TextProps(text: row.date, size: 10, color: "secondary"))
                    }
                    AtomSpacer(props: SpacerProps(minLength: 0))
                }
            }
            if let pullRequests = row.pullRequests {
                pullRequestControl(row, pullRequests)
                AtomStack(common: AtomCommon(width: 10)) {}
            }
        }
    }

    /// The row's pull request actions, the same atoms as the task item's.
    /// Several pull requests keep their numbers whole; the title truncates instead.
    private func pullRequestControl(_ row: DoneArchiveModel.Row, _ pullRequests: DoneArchiveModel.PullRequests) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 5), common: AtomCommon(fixedSize: true)) {
            if let create = pullRequests.create {
                AtomButton(
                    props: ButtonProps(style: "borderless", emphasis: 4, disabled: create.busy),
                    common: AtomCommon(testID: "\(prefix)done-archive-create-pr-\(row.id)", label: create.label, help: create.help, width: 30, height: 30),
                    action: { actions.createPullRequests(row.id) }
                ) {
                    if create.busy {
                        AtomSpinner(props: SpinnerProps(size: "mini"))
                    } else {
                        AtomText(props: TextProps(text: create.title, size: 10, weight: "semibold"))
                    }
                }
            }
            PHForEach(pullRequests.links, id: \.url) { link in
                // The chip stays compact; the click target keeps the 30 pt minimum of its sibling actions.
                AtomLink(
                    props: LinkProps(url: link.url, emphasis: 5),
                    common: AtomCommon(testID: "\(prefix)done-archive-pr-link-\(row.id)-\(link.number)", value: link.state, help: "\(link.repository) · \(link.state)", minWidth: 30, minHeight: 30)
                ) {
                    AtomText(props: TextProps(text: "#\(link.number)", size: 10, weight: "semibold", design: "monospaced"))
                }
            }
        }
    }

    package init(model: DoneArchiveModel, actions: DoneArchiveActions) {
        self.model = model
        self.actions = actions
    }
}

/// The board header's Done archive button, the same Button atom the catalog's copy uses.
package struct DoneArchiveButton: PHView {
    package var testID = "done-archive-button"
    /// The board's; the catalog's copy takes none.
    package var shortcut: String? = nil
    package let action: () -> Void

    package var body: some PHView {
        AtomButton(
            props: ButtonProps(style: "bordered", shortcut: shortcut),
            common: AtomCommon(testID: testID, label: "Done tasks", help: "Browse completed tasks"),
            action: action
        ) {
            AtomIcon(props: IconProps(name: PHIcon.archivebox.name, size: 14, weight: "semibold"), common: AtomCommon(width: 30, height: 30))
        }
    }

    package init(testID: String = "done-archive-button", shortcut: String? = nil, action: @escaping () -> Void) {
        self.testID = testID
        self.shortcut = shortcut
        self.action = action
    }
}
