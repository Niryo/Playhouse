#if os(Linux)
import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

struct LinuxUpdateStatusBar: PHView {
    let updates: LinuxUpdateController
    @PHState private var notes: UpdateInstallRecord?
    @PHState private var showingNotes = false

    var body: some PHView {
        if let status = updates.status, status.channel == PlayhouseRelease.stableChannel {
            AtomStack(props: StackProps(axis: "h", spacing: 6), common: AtomCommon(fillWidth: true, paddingX: 20, paddingY: 8)) {
                AtomSpacer()
                if let message = updates.error ?? status.error {
                    AtomText(props: TextProps(text: message, color: "red", wrap: true), common: AtomCommon(testID: "update-error"))
                }
                if let notice = status.lastInstall, notice.isNoticeShown, status.phase != "installing" {
                    noticeButton(notice)
                }
                switch status.phase {
                case "installing":
                    AtomText(props: TextProps(text: "Installing update…", size: 12), common: AtomCommon(testID: "update-installing"))
                case "waiting":
                    AtomText(props: TextProps(text: waitingReason(status), size: 12), common: AtomCommon(testID: "update-waiting"))
                    updateButton("Restart Now", id: "update-restart-now") { await updates.install(whenIdle: false) }
                case "ready":
                    updateButton("Restart When Idle", id: "update-install") { await updates.install(whenIdle: true) }
                    updateButton("Restart Now", id: "update-restart-now") { await updates.install(whenIdle: false) }
                case "downloading":
                    let percent = Int((status.progress ?? 0) * 100)
                    AtomText(props: TextProps(text: "Downloading update… \(percent)%", size: 12), common: AtomCommon(testID: "update-progress"))
                    updateButton("Cancel Download", id: "update-cancel-download") { await updates.cancel() }
                case "available":
                    if let release = status.available {
                        let help = release.publishedDay.map { "Playhouse \(release.version) was published \($0)." }
                        updateButton("Update to \(release.version)", id: "update-action", help: help,
                                     disabled: updates.isUpdating) { await updates.update() }
                    }
                default:
                    updateButton("Check for Updates", id: "update-check-now") { await updates.check() }
                }
            }
            .sheet(isPresented: $showingNotes) {
                if let notes {
                    AtomStack(
                        props: StackProps(spacing: 14, align: "leading"),
                        common: AtomCommon(testID: "update-release-notes", width: 420, padding: 20)
                    ) {
                        AtomText(props: TextProps(text: "What's New in Playhouse \(notes.toVersion)", size: 17, weight: "bold"))
                        AtomText(props: TextProps(text: notes.notes ?? "", wrap: true, selectable: true),
                                 common: AtomCommon(testID: "update-release-notes-body", fillWidth: true))
                        AtomButton(common: AtomCommon(testID: "update-close-notes"), action: { showingNotes = false }) {
                            AtomText(props: TextProps(text: "Close"))
                        }
                    }
                }
            }
        }
    }

    private func noticeButton(_ record: UpdateInstallRecord) -> some PHView {
        let installed = record.status == "installed"
        let title = installed ? record.message ?? "Updated to \(record.toVersion)" : "Update didn't install"
        let help = installed ? "Show the release notes." : record.message
        return updateButton(title, id: "update-notice", help: help) {
            if installed {
                notes = record
                showingNotes = true
            }
            await updates.dismissNotice()
        }
    }

    private func waitingReason(_ status: UpdateStatus) -> String {
        var reasons: [String] = []
        if (status.activeTurns ?? 0) > 0 { reasons.append("active conversations") }
        if (status.activePluginRuns ?? 0) > 0 { reasons.append("running plugin agents") }
        if (status.unsentDrafts ?? 0) > 0 { reasons.append("unsent drafts") }
        return reasons.isEmpty ? "Waiting to restart" : "Waiting for \(reasons.formatted(.list(type: .and)))"
    }

    private func updateButton(_ title: String, id: String, help: String? = nil, disabled: Bool = false,
                              action: @escaping @MainActor () async -> Void) -> some PHView {
        AtomButton(props: ButtonProps(disabled: disabled), common: AtomCommon(testID: id, label: title, help: help),
                   action: { Task { await action() } }) {
            AtomText(props: TextProps(text: title, size: 12, weight: "medium"))
        }
    }
}
#endif
