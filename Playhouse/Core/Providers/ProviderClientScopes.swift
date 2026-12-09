import Foundation

/// The shared provider clients each serve one data directory. Production has only one (the
/// default, with no scope); a test daemon serves a new one for every case. A client whose
/// directory's store was removed has nothing left to serve, but its handlers keep that case's
/// conversation, board manager and store alive, and its app-server can keep running.
@MainActor
package enum ProviderClientScopes {
    /// Shuts down and drops the clients whose data directory no longer has a store. Called when
    /// the store releases removed containers, which happens only as a new store opens.
    package static func releaseRemoved() {
        func isRemoved(_ scope: String?) -> Bool {
            guard let scope else { return false }
            let store = URL(fileURLWithPath: scope, isDirectory: true).appendingPathComponent(PlayhouseStore.storeFileName)
            return !FileManager.default.fileExists(atPath: store.path)
        }
        for (key, client) in CodexAppServerClient.sharedClients where isRemoved(client.runtimeScope) {
            CodexAppServerClient.sharedClients[key] = nil
            CodexAppServerClient.activeClientsByThreadID = CodexAppServerClient.activeClientsByThreadID.filter { $0.value !== client }
            client.removeConversationHandlers()
            client.shutdown()
        }
        for (key, client) in ClaudeCodeClient.sharedPrimaryClients where isRemoved(client.runtimeScope) {
            ClaudeCodeClient.sharedPrimaryClients[key] = nil
            client.shutdown()
        }
        for (key, client) in OpenCodeClient.sharedPrimaryClients where isRemoved(client.runtimeScope) {
            OpenCodeClient.sharedPrimaryClients[key] = nil
            client.shutdown()
        }
    }
}
