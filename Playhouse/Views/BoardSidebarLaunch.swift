import Foundation
import PlayhouseCore

/// The board sidebar's plugin rows at launch: as it launches, the app starts reading the plugins
/// (`PluginRegistry.startFirstLoad`) and the usage the Agents info section shows
/// (`AgentUsageModel.startFirstRead`), and the window waits for both before it builds the board.
/// The rows then come with the board's first frame instead of appearing after it, which on GTK
/// was a whole second pass over the board once the reads, queued behind its first build, came back.
package enum BoardSidebarLaunch {
    /// The longest the board waits for them. A running daemon answers in tens of milliseconds and
    /// one the launch starts within a few hundred; one that is slower than this delays the board
    /// by no more than this, and the rows then come when the reads do.
    package static let limit: Duration = .milliseconds(1500)

    @MainActor
    package static func prepare(registry: PluginRegistry, usage: AgentUsageModel) async {
        let started = ContinuousClock.now
        let deadline = started + limit
        // Both reads started as the app launched, side by side.
        await registry.waitForFirstLoad(until: deadline)
        if !registry.sectionPlugins(for: .mainSidebarBottom).isEmpty {
            await usage.waitForFirstRead(until: deadline)
        }
        // What the board's first build has, so a launch that showed the rows late can be told apart.
        let waited = started.duration(to: .now)
        PlayhouseDiagnostics.record("board.sidebar.prepared", fields: [
            "mainSidebarPlugins": registry.plugins(for: .mainSidebar).map(\.id).joined(separator: ","),
            "mainSidebarBottomSections": registry.sectionPlugins(for: .mainSidebarBottom).map(\.id).joined(separator: ","),
            "usageRead": usage.usage == nil ? "false" : "true",
            "waitedMilliseconds": String(waited.components.seconds * 1000 + waited.components.attoseconds / 1_000_000_000_000_000),
        ])
    }
}

extension Task where Success == Void, Failure == Never {
    /// Waits for the task to finish, until `deadline` at the latest; the task itself goes on.
    /// Whichever comes first resumes the wait: a task group would also wait for the losing side,
    /// and awaiting a task's value doesn't stop when the waiter is cancelled.
    @MainActor
    func wait(until deadline: ContinuousClock.Instant) async {
        let wait = LaunchWait()
        await withCheckedContinuation { continuation in
            wait.continuation = continuation
            wait.deadline = Task { @MainActor in
                try? await Task<Never, Never>.sleep(until: deadline, clock: .continuous)
                wait.resume()
            }
            Task { @MainActor in
                await self.value
                wait.resume()
            }
        }
    }
}

/// One wait of `Task.wait(until:)`, resumed once.
@MainActor
private final class LaunchWait {
    var continuation: CheckedContinuation<Void, Never>?
    var deadline: Task<Void, Never>?

    func resume() {
        continuation?.resume()
        continuation = nil
        deadline?.cancel()
        deadline = nil
    }
}
