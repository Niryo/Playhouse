import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

struct MonitorsSidebar: PHView {
    let storeURL: URL
    @PHState private var client = DaemonClient()
    @PHState private var monitors: [MonitorRecord] = []
    @PHState private var isShowing = false
    @PHState private var sheet: Sheet?
    @PHState private var error: String?
    @PHState private var historyError: String?
    @PHState private var history: [MonitorNotification] = []

    private enum Sheet {
        case editor(MonitorRecord?)
        case history(MonitorRecord)
        case remove(MonitorRecord)

        var title: String {
            switch self {
            case .editor(nil): "New Monitor"
            case .editor: "Edit Monitor"
            case .history(let monitor): monitor.configuration.name
            case .remove: "Remove Monitor?"
            }
        }

        var height: Double {
            switch self {
            case .editor: 590
            case .history: 390
            case .remove: 155
            }
        }
    }

    var body: some PHView {
        AtomPopover(
            props: PopoverProps(isPresented: isShowing, arrowEdge: "trailing", width: 416, inset: 0),
            onDismiss: { isShowing = false },
            anchor: { sidebarButton },
            content: { popover }
        )
        .atomModal(
            ModalProps(isPresented: sheet != nil, width: 520, height: sheet?.height, title: sheet?.title),
            common: AtomCommon(testID: "monitor-modal"),
            onDismiss: dismiss
        ) { sheetContent }
        .task(id: storeURL) { await observeChanges() }
    }

    private var sidebarButton: some PHView {
        let unread = monitors.reduce(0) { $0 + $1.unreadCount }
        return AtomButton(
            common: AtomCommon(testID: "monitors-sidebar", label: unread > 0 ? "Monitors, \(unread) unread" : "Monitors",
                               help: "Set up recurring checks and jobs", fillWidth: true),
            action: { isShowing.toggle() }
        ) {
            AtomStack(props: StackProps(axis: "h", spacing: 8, align: "leading", fill: "accent",
                                       fillOpacity: isShowing ? 0.14 : 0, cornerRadius: 8),
                      common: AtomCommon(fillWidth: true, paddingX: 12, paddingY: 9)) {
                AtomLabel(props: LabelProps(text: "Monitors", icon: PHIcon.eye.name, size: 12, weight: "medium"))
                AtomSpacer()
                if unread > 0 {
                    AtomText(props: TextProps(text: "\(unread)", size: 11, weight: "semibold", color: "accent"),
                             common: AtomCommon(testID: "monitors-unread"))
                }
            }
        }
    }

    private var popover: some PHView {
        AtomStack(props: StackProps(spacing: 0, align: "leading")) {
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(paddingX: 16, paddingY: 12)) {
                AtomLabel(props: LabelProps(text: "Monitors", icon: PHIcon.eye.name, size: 15, weight: "semibold"))
                AtomSpacer()
                button("New Monitor", id: "monitor-new") { open(.editor(nil)) }
            }
            AtomDivider()
            if SchedulerAgent.requiresApproval {
                AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(padding: 12)) {
                    AtomText(props: TextProps(text: "Allow Playhouse in Login Items to run monitors while the app is closed.", size: 12))
                    button("Open Settings", id: "monitor-login-items") { Platform.services.openLoginItemSettings() }
                }
            }
            if let error {
                AtomText(props: TextProps(text: error, size: 12, color: "red"), common: AtomCommon(padding: 12))
            }
            if monitors.isEmpty {
                AtomText(props: TextProps(text: "No monitors", size: 13, color: "secondary"),
                         common: AtomCommon(testID: "monitors-empty", fillWidth: true, padding: 24))
            } else {
                AtomScroll(props: ScrollProps(spacing: 8, inset: 14, lazy: true), common: AtomCommon(height: 320)) {
                    PHForEach(monitors) { row($0) }
                }
            }
        }
    }

    private func row(_ monitor: MonitorRecord) -> some PHView {
        let id = monitor.id.uuidString
        let state = monitor.running ? "Running" : monitor.completed ? "Done" : monitor.enabled ? "Enabled" : "Disabled"
        let lastRun = monitor.lastRun?.playhouseFormatted(date: .abbreviated, time: .shortened) ?? "Never run"
        return AtomPanel(props: PanelProps(fill: "panel", cornerRadius: 10), common: AtomCommon(padding: 10)) {
            AtomStack(props: StackProps(axis: "h", spacing: 10)) {
                statusIndicator(monitor)
                AtomStack(props: StackProps(spacing: 5, align: "leading"), common: AtomCommon(fillWidth: true)) {
                    AtomPressArea(props: PressAreaProps(spacing: 3, pointer: true),
                                  common: AtomCommon(testID: "monitor-open-\(id)", fillWidth: true),
                                  onPress: { openHistory(monitor) }, onLongPress: { openHistory(monitor) }) {
                        AtomText(props: TextProps(text: monitor.configuration.name, size: 13, weight: "semibold"),
                                 common: AtomCommon(testID: "monitor-name-\(id)", fillWidth: true))
                        AtomText(props: TextProps(text: "\(state) · \(lastRun)", size: 11, color: "secondary"),
                                 common: AtomCommon(testID: "monitor-status-\(id)"))
                    }
                    #if !os(Linux)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { openHistory(monitor) }
                    #endif
                    if let error = monitor.error {
                        AtomText(props: TextProps(text: error, size: 11, color: "red", lineLimit: 2),
                                 common: AtomCommon(testID: "monitor-error-\(id)"))
                    }
                }
                if monitor.unreadCount > 0 {
                    AtomPanel(props: PanelProps(fill: "accent", fillOpacity: 0.14, capsule: true),
                              common: AtomCommon(padding: 0, paddingX: 7, paddingY: 3)) {
                        AtomText(props: TextProps(text: "\(monitor.unreadCount)", size: 11, weight: "semibold", color: "accent"),
                                 common: AtomCommon(testID: "monitor-unread-\(id)", help: "\(monitor.unreadCount) unread"))
                    }
                }
                actions(monitor)
            }
        }
    }

    @PHViewBuilder private func statusIndicator(_ monitor: MonitorRecord) -> some PHView {
        let id = monitor.id.uuidString
        if monitor.running && monitor.enabled {
            AtomSpinner(props: SpinnerProps(size: "mini"),
                        common: AtomCommon(testID: "monitor-indicator-running-\(id)", label: "Poll running", width: 16))
        } else {
            let status = indicatorStatus(monitor)
            AtomIcon(props: IconProps(name: PHIcon.circleFill.name, size: 8, color: status.color),
                     common: AtomCommon(testID: "monitor-indicator-\(status.id)-\(id)",
                                        label: status.label, help: status.label, width: 16))
        }
    }

    private func indicatorStatus(_ monitor: MonitorRecord) -> (id: String, label: String, color: String) {
        if !monitor.enabled && !monitor.completed { return ("idle", "Monitor disabled", "secondary") }
        if let error = monitor.error { return ("failed", error, "red") }
        if monitor.lastRun == nil { return ("idle", "No polls yet", "secondary") }
        return ("success", "No poll error", "green")
    }

    private func actions(_ monitor: MonitorRecord) -> some PHView {
        let id = monitor.id.uuidString
        return AtomMenu(
            props: MenuProps(icon: PHIcon.ellipsis.name, items: [[
                .init(id: "edit", title: "Edit", testID: "monitor-edit-\(id)"),
                .init(id: "run-now", title: "Run Now", testID: "monitor-run-\(id)", disabled: !monitor.enabled || monitor.running),
                .init(id: monitor.enabled ? "disable" : "enable", title: monitor.enabled ? "Disable" : "Enable",
                      testID: "monitor-toggle-\(id)")
            ], [.init(id: "remove", title: "Remove…", destructive: true, testID: "monitor-remove-\(id)")]]),
            common: AtomCommon(testID: "monitor-actions-\(id)", label: "More actions", width: 24, height: 24),
            onMenu: { action in
                switch action {
                case "edit": open(.editor(monitor))
                case "remove": open(.remove(monitor))
                default: change("monitor.\(action)", id: monitor.id)
                }
            }
        )
    }

    @PHViewBuilder private var sheetContent: some PHView {
        switch sheet {
        case .editor(let monitor):
            MonitorEditor(configuration: monitor?.configuration ?? MonitorConfiguration()) { configuration in
                try await save(configuration, id: monitor?.id)
            }
        case .history:
            MonitorNotificationHistory(messages: history, error: historyError)
        case .remove(let monitor):
            AtomText(props: TextProps(text: "Remove \(monitor.configuration.name) and its notification history?"))
            button("Remove Monitor", id: "monitor-confirm-remove") {
                change("monitor.remove", id: monitor.id, closeSheet: true)
            }
        case nil:
            PHEmptyView()
        }
    }

    private func button(_ title: String, id: String, action: @escaping () -> Void) -> some PHView {
        AtomButton(props: ButtonProps(style: "automatic"), common: AtomCommon(testID: id), action: action) {
            AtomText(props: TextProps(text: title, size: 12))
        }
    }

    private func observeChanges() async {
        let signal = MonitorChanges.signal(for: storeURL)
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        signal.observe { continuation.yield() }
        defer { withExtendedLifetime(signal) {} }
        continuation.yield()
        for await _ in stream { await refresh() }
    }

    private func refresh() async {
        do {
            let values: [MonitorRecord] = try await client.call("monitor.list").decoded()
            if monitors != values { monitors = values }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func open(_ presented: Sheet) {
        isShowing = false
        historyError = nil
        sheet = presented
    }

    private func dismiss() {
        sheet = nil
        history = []
    }

    private func arguments(_ id: UUID) -> [String: BridgeValue] {
        ["monitorID": .string(id.uuidString)]
    }

    private func openHistory(_ monitor: MonitorRecord) {
        open(.history(monitor))
        Task {
            do {
                let messages: [MonitorNotification] = try await client.call("monitor.history", arguments(monitor.id)).decoded()
                guard case .history(let current) = sheet, current.id == monitor.id else { return }
                history = messages
                if let readThrough = messages.first?.id {
                    var args = arguments(monitor.id)
                    args["through"] = .integer(readThrough)
                    try await client.call("monitor.mark-read", args)
                }
            } catch {
                historyError = error.localizedDescription
            }
        }
    }

    private func change(_ command: String, id: UUID, closeSheet: Bool = false) {
        Task {
            do {
                try await client.call(command, arguments(id))
                error = nil
                if closeSheet { dismiss() }
            } catch {
                self.error = error.localizedDescription
                if closeSheet { dismiss(); isShowing = true }
            }
        }
    }

    private func save(_ config: MonitorConfiguration, id: UUID?) async throws {
        var args = id.map(arguments) ?? [:]
        args["configuration"] = try BridgeValue.encoding(config)
        try await client.call(id == nil ? "monitor.create" : "monitor.edit", args)
        dismiss()
        isShowing = true
    }
}

private struct MonitorNotificationHistory: PHView {
    let messages: [MonitorNotification]
    let error: String?
    @PHState private var expanded: MonitorNotification?

    init(messages: [MonitorNotification], error: String?) {
        self.messages = messages
        self.error = error
    }

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 8, align: "leading")) {
            if let error {
                AtomText(props: TextProps(text: error, size: 12, color: "red"),
                         common: AtomCommon(testID: "monitor-history-error"))
            }
            if let expanded {
                notificationContent(expanded)
            } else {
                historyContent
            }
        }
    }

    @PHViewBuilder private var historyContent: some PHView {
        if messages.isEmpty {
            AtomText(props: TextProps(text: "No notifications", size: 13, color: "secondary"),
                     common: AtomCommon(fillWidth: true, paddingY: 24))
        } else {
            AtomScroll(props: ScrollProps(spacing: 8, inset: 2, lazy: true)) {
                PHForEach(messages) { message in
                    AtomPanel(props: PanelProps(spacing: 6, fill: "panel", cornerRadius: 10, align: "leading"),
                              common: AtomCommon(fillWidth: true, padding: 12)) {
                        notificationDate(message)
                        if message.message.count > 140 {
                            AtomButton(common: AtomCommon(testID: "monitor-notification-\(message.id)", help: "Read full notification"),
                                       action: { expanded = message }) {
                                AtomStack(props: StackProps(axis: "h", spacing: 10), common: AtomCommon(fillWidth: true)) {
                                    AtomText(props: TextProps(text: preview(message.message), size: 13, lineLimit: 2),
                                             common: AtomCommon(fillWidth: true))
                                    AtomIcon(props: IconProps(name: PHIcon.chevronRight.name, size: 10, color: "secondary"))
                                }
                            }
                        } else {
                            AtomText(props: TextProps(text: message.message, size: 13),
                                     common: AtomCommon(testID: "monitor-notification-\(message.id)"))
                        }
                    }
                }
            }
        }
    }

    @PHViewBuilder private func notificationContent(_ message: MonitorNotification) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 12)) {
            AtomButton(props: ButtonProps(style: "automatic"), common: AtomCommon(testID: "monitor-history-back"),
                       action: { expanded = nil }) {
                AtomText(props: TextProps(text: "Back to History", size: 12))
            }
            AtomSpacer()
            notificationDate(message)
        }
        AtomScroll(props: ScrollProps(inset: 2)) {
            AtomPanel(props: PanelProps(fill: "panel", cornerRadius: 10, align: "leading"),
                      common: AtomCommon(fillWidth: true, padding: 14)) {
                AtomText(props: TextProps(text: message.message, size: 13),
                         common: AtomCommon(testID: "monitor-notification-full", fillWidth: true))
            }
        }
    }

    private func notificationDate(_ message: MonitorNotification) -> some PHView {
        AtomLabel(props: LabelProps(text: message.createdAt.playhouseFormatted(date: .abbreviated, time: .shortened),
                                    icon: PHIcon.clock.name, size: 11, color: "secondary"))
    }

    private func preview(_ text: String) -> String {
        text.count > 140 ? String(text.prefix(140)) + "…" : text
    }
}
