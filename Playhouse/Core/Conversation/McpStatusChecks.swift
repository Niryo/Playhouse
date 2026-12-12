import Foundation

/// The MCP status checks running in this process, one per provider and workspace.
/// A check starts the provider (a Claude Code process, a Codex request that waits
/// for every server to start), so a check asked for while the same one is running,
/// such as the MCP page reopened before its last check finished, joins that one.
/// A caller that goes away leaves the check running for the others.
@MainActor
package enum McpStatusChecks {
    private struct Running {
        let id: UUID
        let task: Task<McpProviderStatusUpdate, Never>
    }

    private static var running: [String: Running] = [:]

    /// The same provider client asked about the same folders and MCP bridge.
    package static func key(provider: ConversationProvider, client: AnyObject, workspace: ConversationWorkspaceContext) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bridge = workspace.mcpBridge.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let roots = workspace.roots.map(\.path).joined(separator: "\n")
        return [provider.rawValue, String(describing: ObjectIdentifier(client)), workspace.cwd.path, roots, bridge].joined(separator: "|")
    }

    package static func join(_ key: String, _ check: @escaping @MainActor () async -> McpProviderStatusUpdate) async -> McpProviderStatusUpdate {
        if let current = running[key] { return await current.task.value }
        let id = UUID()
        let task = Task { @MainActor in
            let update = await check()
            if running[key]?.id == id { running[key] = nil }
            return update
        }
        running[key] = Running(id: id, task: task)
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
