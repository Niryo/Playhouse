import Foundation

/// The MCP status checks running in this process, one per provider and workspace.
/// A check starts the provider (a Claude Code process, Codex requests that wait
/// for servers to start), so a check asked for while the same one is running,
/// such as the MCP page reopened before its last check finished, joins that one:
/// it gets the answers that already arrived, then the rest as they arrive.
/// A caller that goes away leaves the check running for the others.
@MainActor
package enum McpStatusChecks {
    /// How many servers a provider probes at once: Codex's per-server requests run
    /// this many at a time, and Claude Code connects this many servers at a time.
    package static let concurrency = 4

    private final class Check {
        var answers: [McpProviderStatusUpdate] = []
        var listeners: [@MainActor (McpProviderStatusUpdate) -> Void] = []
        var task: Task<McpProviderStatusUpdate, Never>?
    }

    private static var running: [String: Check] = [:]
    /// Probes in flight per provider, across every check, and the probes waiting for a slot.
    private static var probesInFlight: [ConversationProvider: Int] = [:]
    private static var waitingProbes: [ConversationProvider: [CheckedContinuation<Void, Never>]] = [:]

    /// Runs one server's probe once fewer than `concurrency` of the provider's probes are
    /// running anywhere in this process, so two checks (a second task's page, a check
    /// started after an edit) share the limit rather than each probing four servers.
    package static func probe<Value>(_ provider: ConversationProvider, _ body: @MainActor () async -> Value) async -> Value {
        if probesInFlight[provider, default: 0] >= concurrency {
            await withCheckedContinuation { waitingProbes[provider, default: []].append($0) }
        } else {
            probesInFlight[provider, default: 0] += 1
        }
        defer {
            // A waiting probe takes over this slot; otherwise it is freed.
            if var waiting = waitingProbes[provider], !waiting.isEmpty {
                waiting.removeFirst().resume()
                waitingProbes[provider] = waiting
            } else {
                probesInFlight[provider, default: 1] -= 1
            }
        }
        return await body()
    }

    /// The same provider client asked about the same folders and MCP bridge.
    package static func key(provider: ConversationProvider, client: AnyObject, workspace: ConversationWorkspaceContext) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bridge = workspace.mcpBridge.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let roots = workspace.roots.map(\.path).joined(separator: "\n")
        return [provider.rawValue, String(describing: ObjectIdentifier(client)), workspace.cwd.path, roots, bridge].joined(separator: "|")
    }

    /// Runs `check`, or joins the same one already running. `onAnswer` gets each
    /// partial answer the check reports; the provider's complete answer is returned.
    package static func join(
        _ key: String,
        onAnswer: @escaping @MainActor (McpProviderStatusUpdate) -> Void,
        _ check: @escaping @MainActor (_ report: @escaping @MainActor (McpProviderStatusUpdate) -> Void) async -> McpProviderStatusUpdate
    ) async -> McpProviderStatusUpdate {
        if let current = running[key], let task = current.task {
            current.answers.forEach(onAnswer)
            current.listeners.append(onAnswer)
            return await task.value
        }
        let current = Check()
        current.listeners = [onAnswer]
        let task = Task { @MainActor in
            let complete = await check { answer in
                current.answers.append(answer)
                current.listeners.forEach { $0(answer) }
            }
            if running[key] === current { running[key] = nil }
            return complete
        }
        current.task = task
        running[key] = current
        return await task.value
    }

    /// Stops new callers joining the provider's running checks, which still finish
    /// for the callers already waiting.
    package static func forget(provider: ConversationProvider) {
        running = running.filter { !$0.key.hasPrefix(provider.rawValue + "|") }
    }

    /// Called when an MCP server is created, edited, deleted or linked, which changes
    /// what every provider reports.
    package static func forgetAll() {
        running.removeAll()
    }
}
