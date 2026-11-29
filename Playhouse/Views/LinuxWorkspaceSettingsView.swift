#if os(Linux)
import Foundation
import Observation
import PlayhouseCore
import PlayhouseUI
import PlayhouseAtoms

@MainActor @Observable
final class LinuxWorkspaceSettingsPresentation {
    private let client = DaemonClient()
    private let storeURL: URL

    init(storeURL: URL) {
        self.storeURL = storeURL
    }
    private(set) var sounds: Bool?
    private(set) var changing = false
    private(set) var error: String?

    func observe() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let changes = WorkspaceSettings.changeSignal(storeURL: storeURL)
        changes.observe { continuation.yield(()) }
        defer { withExtendedLifetime(changes) { continuation.finish() } }
        await refresh()
        for await _ in stream { await refresh() }
    }

    private func refresh() async {
        guard !changing else { return }
        do {
            let value = try await client.call("settings.get").object?["statusSounds"]?.bool
            if !changing && !Task.isCancelled { sounds = value }
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }

    func changeSounds(_ enabled: Bool) {
        guard !changing, let previous = sounds else { return }
        changing = true
        sounds = enabled
        error = nil
        Task {
            defer { changing = false }
            do {
                sounds = try await client.call("settings.set-status-sounds", ["enabled": .boolean(enabled)])
                    .object?["statusSounds"]?.bool
            } catch {
                sounds = previous
                self.error = error.localizedDescription
            }
        }
    }

}

package struct LinuxWorkspaceSettingsView: PHView {
    @PHState private var settings: LinuxWorkspaceSettingsPresentation
    private let onClose: () -> Void

    package init(storeURL: URL, onClose: @escaping () -> Void) {
        _settings = PHState(wrappedValue: LinuxWorkspaceSettingsPresentation(storeURL: storeURL))
        self.onClose = onClose
    }

    package var body: some PHView {
        let sounds = settings.sounds
        let changing = settings.changing
        let error = settings.error
        AtomStack(props: StackProps(spacing: 16, align: "leading"),
                  common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "topLeading", padding: 24)) {
            AtomButton(common: AtomCommon(testID: "close-workspace-settings", label: "Back"), action: onClose) {
                AtomLabel(props: LabelProps(text: "Back", icon: PHIcon.chevronBackward.name, size: 12))
            }
            AtomText(props: TextProps(text: "Workspace Settings", size: 19, weight: "semibold"))
            AtomPanel(common: AtomCommon(width: 440, padding: 16)) {
                AtomText(props: TextProps(text: "Sounds", weight: "semibold"))
                if let sounds {
                    AtomToggle(
                        props: ToggleProps(isOn: sounds, disabled: changing, showsLabel: true),
                        common: AtomCommon(testID: "status-sounds-toggle", label: "Play a sound when a task needs attention"),
                        onToggle: { settings.changeSounds(!sounds) }
                    )
                }
                AtomText(props: TextProps(text: "A sound plays when a task moves to Review or Waiting Response.",
                                          size: 12, color: "secondary", wrap: true))
            }
            if let error {
                AtomText(props: TextProps(text: error, color: "red"))
            }
        }
        .task { await settings.observe() }
    }
}
#endif
