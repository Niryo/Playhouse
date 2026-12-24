import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

/// What a board card shows, already derived from its task: plain values a
/// native card and a plugin (as `Playhouse.props.task`) compose the same way.
package struct TaskItemModel: Codable, Equatable {
    package struct Progress: Codable, Equatable {
        package var label: String
        package var detail: String?
        package var symbol: String

        package init(label: String, detail: String? = nil, symbol: String) {
            self.label = label
            self.detail = detail
            self.symbol = symbol
        }
    }

    package struct Tokens: Codable, Equatable {
        package var compact: String
        /// #RRGGBB on the token heatmap.
        package var color: String
        package var description: String

        package init(compact: String, color: String, description: String) {
            self.compact = compact
            self.color = color
            self.description = description
        }
    }

    package struct CPU: Codable, Equatable {
        package var fraction: Double
        package var label: String

        package init(fraction: Double, label: String) {
            self.fraction = fraction
            self.label = label
        }
    }

    package var id: String
    package var title: String
    package var titleSpinner: Bool
    package var progress: Progress?
    package var schedule: String?
    package var statusMessage: String?
    package var statusIsBlocked: Bool
    /// In progress: the time row counts up from `workingSince` (seconds since
    /// 1970) plus `workedSeconds`; otherwise it shows `createdText`.
    package var isWorking: Bool
    package var workingSince: Double?
    package var workedSeconds: Double
    package var createdText: String
    package var tokens: Tokens?
    package var cpu: CPU?
    /// Whether the card keeps a bottom row for its task card plugins (the
    /// built-in pull request controls and mode pill among them): once the task
    /// has started and has a repository.
    package var hasPluginRow: Bool
    package var canMoveToDone: Bool
    package var canMoveToReview: Bool
    /// Shows the Send arrow that starts a Backlog task with its saved description.
    package var canStart = false
    /// Lays the task card plugins on the time row, before the Send arrow, instead of on a row of
    /// their own: set on a Backlog card that can start when only built-in plugins (the mode pill)
    /// would show, so an installed plugin or Add Plugin mode's placeholder keeps its room.
    package var pluginsInline = false
    /// Shows Add to Epic in the card's menu.
    package var canMoveToEpic = false
    /// The epic the task belongs to, tagged on the card in the epic's color wherever the card is.
    package var epic: EpicTag?
    /// Shows Labels in the card's menu.
    package var canEditLabels = false
    /// The task's labels, each with its name and color as every card with the label shows it,
    /// tagged on the card's top row after its epic's tag.
    package var labels: [LabelTag] = []

    /// An epic's name and color (#RRGGBB) as its tasks' cards show them.
    package struct EpicTag: Codable, Equatable {
        package var title: String
        package var color: String

        package init(title: String, color: String) {
            self.title = title
            self.color = color
        }
    }

    /// A board label's name and color (#RRGGBB) as the cards of the tasks it tags show them.
    package struct LabelTag: Codable, Equatable {
        package var name: String
        package var color: String

        package init(name: String, color: String) {
            self.name = name
            self.color = color
        }
    }

    package func workingDuration(at date: Date) -> String {
        let active = workingSince.map { max(0, date.timeIntervalSince1970 - $0) } ?? 0
        let activeText = Self.shortDuration(active)
        guard workedSeconds > 0 else { return activeText }
        return "\(activeText) (\(Self.shortDuration(workedSeconds + active)) total)"
    }

    /// Outside In Progress the row keeps the total time the task has run, after its date.
    package var idleTimeText: String {
        workedSeconds > 0 ? "\(createdText) · \(Self.shortDuration(workedSeconds)) total" : createdText
    }

    package static func shortDuration(_ seconds: TimeInterval) -> String {
        WorkingDuration.short(seconds)
    }

    package init(id: String, title: String, titleSpinner: Bool, progress: Progress? = nil, schedule: String? = nil, statusMessage: String? = nil, statusIsBlocked: Bool, isWorking: Bool, workingSince: Double? = nil, workedSeconds: Double, createdText: String, tokens: Tokens? = nil, cpu: CPU? = nil, hasPluginRow: Bool, canMoveToDone: Bool, canMoveToReview: Bool) {
        self.id = id
        self.title = title
        self.titleSpinner = titleSpinner
        self.progress = progress
        self.schedule = schedule
        self.statusMessage = statusMessage
        self.statusIsBlocked = statusIsBlocked
        self.isWorking = isWorking
        self.workingSince = workingSince
        self.workedSeconds = workedSeconds
        self.createdText = createdText
        self.tokens = tokens
        self.cpu = cpu
        self.hasPluginRow = hasPluginRow
        self.canMoveToDone = canMoveToDone
        self.canMoveToReview = canMoveToReview
    }
}

extension TaskItemModel {
    package init(
        task: BoardTask,
        cpuPercent: Double?,
        cpuUsageColorMax: Int,
        tokenUsageColorMax: Int,
        canMoveToDone: Bool,
        canMoveToReview: Bool
    ) {
        let taskID = task.id.uuidString
        id = taskID
        title = task.title
        titleSpinner = task.title == "Generating title…"
        if let label = task.progressLabel, !label.isEmpty {
            progress = Progress(
                label: label,
                detail: task.progressDetail.flatMap { $0.isEmpty ? nil : $0 },
                symbol: (TaskProgressType(rawValue: task.progressTypeRawValue ?? "")?.icon ?? .sparkle).name
            )
        }
        if task.scheduleKind == .once, let scheduledAt = task.scheduledAt {
            schedule = ScheduleFormatting.relativeTime(scheduledAt)
        }
        statusMessage = task.statusMessage.flatMap { $0.isEmpty ? nil : $0 }
        statusIsBlocked = task.status == .blocked
        isWorking = task.status == .inProgress
        workingSince = task.inProgressStartedAt?.timeIntervalSince1970
        workedSeconds = task.totalInProgressSeconds
        createdText = task.createdAt.playhouseFormatted(date: .abbreviated, time: .omitted)
        // A zero counter says nothing yet, so it stays hidden until the task has sent tokens.
        if task.counterTokens > 0 {
            let description = task.hasCallUsage
                ? "\(TokenUsageHeatmap.compact(task.totalSentTokens)) tokens sent · \(task.totalCalls) \(task.totalCalls == 1 ? "call" : "calls") · \(TokenUsageHeatmap.compact(task.finalTranscriptTokens)) final transcript"
                : TokenUsageHeatmap.label(totalTokens: task.totalTokens)
            tokens = Tokens(
                compact: TokenUsageHeatmap.compact(task.counterTokens),
                color: AtomColor.hex(TokenUsageHeatmap.color(totalTokens: task.counterTokens, max: tokenUsageColorMax)),
                description: description
            )
        }
        cpu = cpuPercent.map { CPU(fraction: CPUUsageHeatmap.fraction(percent: $0, max: cpuUsageColorMax), label: CPUUsageHeatmap.label(percent: $0)) }
        self.canMoveToDone = canMoveToDone
        self.canMoveToReview = canMoveToReview

        // A task in a repository has the mode pill, a Backlog one too so its
        // mode can be chosen before it starts. A pull request linked by URL
        // alone shows on the card whatever its repositories.
        hasPluginRow = !task.repositoryWorktrees.isEmpty || task.linkedPullRequestsData != nil
    }
}

/// What a card's controls do. Menu ids: done, review, epic, labels, rename, stats, delete.
package struct TaskItemActions {
    package var open: () -> Void = {}
    package var menu: (String) -> Void = { _ in }
    package var showTokenStats: () -> Void = {}
    package var start: () -> Void = {}

    package init(open: @escaping () -> Void = {}, menu: @escaping (String) -> Void = { _ in }, showTokenStats: @escaping () -> Void = {}, start: @escaping () -> Void = {}) {
        self.open = open
        self.menu = menu
        self.showTokenStats = showTokenStats
        self.start = start
    }
}

/// The board's task item, composed only of plugin atoms (Plugins/Atoms), so a
/// plugin building the same item from the same atoms looks identical.
/// Rows, top to bottom: the tags (the epic's, then the task's labels), the title, the live progress report, the schedule,
/// the status message, the time with the token counter (and, on a Backlog card
/// that hasn't started, its Send arrow on the right while the pointer is over the card, after
/// the mode pill, also shown only then, when only built-in plugins show there, `pluginsInline`), then the row of
/// task card plugins (`PluginPlacement.taskItem`) on the right, among them
/// the built-in pull request controls and mode pill.
package struct TaskItemView: PHView {
    package let model: TaskItemModel
    package var actions = TaskItemActions()
    /// The bottom row's plugins; the board passes its `TaskItemPluginRow`.
    package var pluginRow: PHAnyView?

    private var id: String { model.id }
    /// The pointer is over the card; a Backlog card's Send arrow shows only then.
    @PHState private var hovering = false

    package var body: some PHView {
        // The card tracks the pointer itself, padding included: a hover handler on its content
        // would make the content take the clicks that open the task.
        AtomCard(props: cardProps, common: AtomCommon(testID: "task-card-\(id)", label: model.title, hint: "Open task", fillWidth: true, padding: 14), onPress: actions.open, onMenu: actions.menu, onHover: model.canStart ? { inside in
            phWithAnimation(.easeOut(duration: 0.12)) { hovering = inside }
        } : nil) {
            AtomStack(props: StackProps(axis: "v", spacing: 10, align: "leading")) {
                // Every row but the token counter and the plugin row
                // lets clicks through to the card.
                if model.epic != nil || !model.labels.isEmpty {
                    tagRow
                }
                AtomStack(props: StackProps(axis: "h", spacing: 6), common: AtomCommon(testID: "task-title-\(id)", passThrough: true)) {
                    if model.titleSpinner { AtomSpinner() }
                    AtomText(props: TextProps(text: model.title, size: 13, weight: "semibold", color: "text", tracking: 0.35, lineSpacing: 2, wrap: true))
                }

                if let progress = model.progress {
                    AtomStack(
                        props: StackProps(axis: "h", spacing: 6, align: "top", group: true),
                        common: AtomCommon(
                            testID: "task-progress-report-\(id)",
                            label: [progress.label, progress.detail].compactMap { $0 }.joined(separator: ", "),
                            value: "Progress icon: \(progress.symbol)",
                            fillWidth: true,
                            passThrough: true
                        )
                    ) {
                        AtomIcon(props: IconProps(name: progress.symbol, size: 10, weight: "semibold", color: "accent"), common: AtomCommon(testID: "task-progress-icon-\(id)", label: progress.symbol))
                        AtomStack(props: StackProps(axis: "v", spacing: 2, align: "leading")) {
                            AtomText(props: TextProps(text: progress.label, size: 10, weight: "semibold", color: "text"), common: AtomCommon(testID: "task-progress-label-\(id)"))
                            if let detail = progress.detail {
                                AtomText(props: TextProps(text: detail, size: 10, color: "secondary", lineLimit: 2), common: AtomCommon(testID: "task-progress-detail-\(id)"))
                            }
                        }
                    }
                }

                if let schedule = model.schedule {
                    AtomLabel(props: LabelProps(text: schedule, icon: PHIcon.clock.name, size: 10, weight: "medium", color: "accent"), common: AtomCommon(testID: "task-schedule-badge-\(id)", passThrough: true))
                }

                if let statusMessage = model.statusMessage {
                    AtomText(
                        props: TextProps(text: statusMessage, size: 10, color: model.statusIsBlocked ? "red" : "secondary", lineLimit: 3),
                        common: AtomCommon(testID: "task-status-message-\(id)", fillWidth: true, passThrough: true)
                    )
                }

                timeRow

                // A Backlog card with only the mode pill keeps it on the time row, beside the Send arrow.
                if !model.pluginsInline, let pluginRow {
                    pluginRow
                }
            }
        }
    }

    private var cardProps: CardProps {
        var menu: [CardProps.MenuItem] = []
        if model.canMoveToDone { menu.append(.init(id: "done", title: "Move to Done", icon: PHIcon.checkmarkCircle.name, testID: "move-task-to-done-menu-item")) }
        if model.canMoveToReview { menu.append(.init(id: "review", title: "Move to Review", icon: PHIcon.eye.name, testID: "move-task-to-review-menu-item")) }
        if model.canMoveToEpic { menu.append(.init(id: "epic", title: "Add to Epic", icon: PHIcon.squareStack3dUpFill.name, testID: "move-task-to-epic-menu-item")) }
        if model.canEditLabels { menu.append(.init(id: "labels", title: "Labels", icon: PHIcon.tagFill.name, testID: "edit-task-labels-menu-item")) }
        menu.append(.init(id: "rename", title: "Rename", icon: PHIcon.pencil.name, testID: "rename-task-menu-item"))
        menu.append(.init(id: "stats", title: "Token Stats", icon: PHIcon.chartBar.name, testID: "token-stats-task-menu-item"))
        menu.append(.init(id: "delete", title: "Delete", icon: PHIcon.trash.name, destructive: true, testID: "delete-task-menu-item"))
        return CardProps(menu: menu, meter: model.cpu?.fraction, meterLabel: model.cpu?.label, meterTestID: "task-cpu-usage-bar-\(id)")
    }

    /// One row of tags: the epic's, then each label's, each in its own color.
    private var tagRow: some PHView {
        // No testID here: a container's identifier would replace its tags' own on macOS.
        AtomStack(props: StackProps(axis: "h", spacing: 5, align: "center"), common: AtomCommon(passThrough: true)) {
            if let epic = model.epic {
                TaskTag(epic: epic, testID: "task-epic-tag-\(id)")
            }
            PHForEach(Array(model.labels.enumerated()), id: \.offset) { index, label in
                TaskTag(label: label, testID: "task-label-tag-\(id)-\(index)")
            }
        }
    }

    private var timeRow: some PHView {
        // One row of clock, time and counter, as the card had before the atoms.
        AtomStack(props: StackProps(axis: "h", spacing: 6)) {
            AtomIcon(props: IconProps(name: PHIcon.clock.name, size: 10, color: "tertiary"), common: AtomCommon(passThrough: true))
            if model.isWorking {
                // The clock only drives the string; the view is the Text atom. It ticks only
                // when the string changes (once a minute past the first), so an idle board
                // with running cards does no work between changes.
                let since = model.workingSince, worked = model.workedSeconds
                PHTimelineView(.changes(next: { WorkingDuration.nextChange(after: $0, workingSince: since, workedSeconds: worked) })) { context in
                    AtomText(props: TextProps(text: model.workingDuration(at: context.date), size: 10, color: "tertiary"), common: AtomCommon(testID: "task-working-duration-\(id)", passThrough: true))
                }
            } else {
                AtomText(props: TextProps(text: model.idleTimeText, size: 10, color: "tertiary"), common: AtomCommon(testID: "task-created-time-\(id)", passThrough: true))
            }
            if let tokens = model.tokens {
                TokenCounterButton(tokens: tokens, testID: "task-token-usage-counter-\(id)", action: actions.showTokenStats)
            }
            if model.canStart {
                AtomSpacer(props: SpacerProps(minLength: 8))
                if model.pluginsInline, let pluginRow {
                    // The Send arrow's target overhangs its 10 pt arrow by 8 points on each side, so
                    // the plugins keep 12 points from the arrow to stay clear of its hover capsule.
                    AtomStack(props: StackProps(axis: "h", spacing: 12)) {
                        // Like the Send arrow, the mode pill shows only while the pointer is over the
                        // card; it keeps its place hidden, taking no clicks and not announced.
                        AtomStack(props: StackProps(axis: "h"), common: AtomCommon(opacity: hovering ? 1 : 0, passThrough: !hovering, decorative: !hovering)) {
                            pluginRow
                        }
                        sendButton
                    }
                } else {
                    sendButton
                }
            }
        }
    }

    /// A Backlog card's Send arrow, shown while the pointer is over the card. Its place is always
    /// kept by a hidden copy of the same size that takes no clicks and isn't announced, so showing
    /// it never moves the row. Its `emphasis` pads the 10 pt arrow to a target about 26 points
    /// square, and `overhang` lets that target spill past the row rather than heighten it.
    /// The Plugin Catalog's TaskItem.js builds the same.
    @PHViewBuilder
    private var sendButton: some PHView {
        if hovering {
            AtomButton(
                props: ButtonProps(emphasis: 8, overhang: true),
                common: AtomCommon(testID: "task-start-button-\(id)", label: "Send", hint: "Start this task with its description", help: "Send for implementation"),
                action: actions.start
            ) {
                sendArrow
            }
        } else {
            AtomButton(props: ButtonProps(emphasis: 8, overhang: true, disabled: true), common: AtomCommon(opacity: 0, passThrough: true, decorative: true), action: {}) {
                sendArrow
            }
        }
    }

    private var sendArrow: some PHView {
        AtomIcon(props: IconProps(name: PHIcon.arrowRight.name, size: 10, weight: "semibold", color: "text"))
    }

    package init(model: TaskItemModel, actions: TaskItemActions = TaskItemActions(), pluginRow: PHAnyView? = nil) {
        self.model = model
        self.actions = actions
        self.pluginRow = pluginRow
    }
}
