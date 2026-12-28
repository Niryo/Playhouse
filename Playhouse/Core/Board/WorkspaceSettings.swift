import Foundation

package enum WorkspaceSettings {
    package static let defaultParentFolderKey = "defaultWorkspaceParentFolderPath"
    package static let lastSelectedRepositoriesKey = "lastSelectedRepositories"
    package static let recentRepositoriesKey = "recentRepositories"
    /// How many recently selected repositories are remembered and offered by the repository picker.
    package static let recentRepositoryHistoryLimit = 20
    package static let appearanceKey = "appearance"
    /// Whether the task view's sidebar is hidden to a narrow rail; one value shared by every task.
    package static let taskSidebarCollapsedKey = "taskSidebarCollapsed"
    /// Whether the standalone chat's page labels are locked open beside its transcript by a click
    /// on their handle, rather than sliding out from it only while hovered.
    package static let chatPageAnchorsPinnedKey = "chatPageAnchorsPinned"
    /// Whether the Changes section inside the task sidebar was collapsed, before the
    /// built-in Changes plugin kept it in its plugin state; read once to carry it over.
    package static let workspaceChangesSectionCollapsedKey = "workspaceChangesSectionCollapsed"
    /// Whether the Agents info section at the bottom of the board sidebar was minimized; the
    /// built-in Agents info plugin keeps it in its plugin state; read once to carry it over.
    package static let agentsInfoSectionCollapsedKey = "agentsInfoSectionCollapsed"
    package static let defaultConversationProviderKey = "defaultConversationProvider"
    package static let tokenUsageColorMaxKey = "tokenUsageColorMax"
    package static let defaultTokenUsageColorMax = TokenUsageHeatmap.defaultColorMax
    package static let cpuUsageColorMaxKey = "cpuUsageColorMax"
    package static let defaultCPUUsageColorMax = CPUUsageHeatmap.defaultColorMax
    /// Posted by the daemon after a request changes a setting. A window that reads its settings
    /// from the bridge follows it with `storeChanges`, as the native views follow the preferences.
    package static func changeSignal(storeURL: URL) -> StoreChangeSignal {
        StoreChangeSignal(storeURL: storeURL.deletingLastPathComponent().appendingPathComponent("WorkspaceSettings"))
    }

    #if os(Linux)
    /// Linux Foundation keeps this process's copy of the preferences in memory and, unlike
    /// cfprefsd on macOS, never reloads what another Playhouse process wrote. On the daemon's
    /// signal this reloads its changes and tells defaults observers (the preferences store
    /// writes this process's own changes through, see `WriteThroughDefaults`). Keep the
    /// returned signal alive.
    package static func followPreferenceWrites(storeURL: URL) -> StoreChangeSignal {
        let signal = changeSignal(storeURL: storeURL)
        signal.observe {
            let preferences = preferencesStore
            _ = preferences.synchronize()
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: preferences)
        }
        return signal
    }

    /// Preferences that go to disk as each is set. Linux Foundation otherwise keeps a write in
    /// this process until something synchronizes, and the daemon, which reads the file, would
    /// not see a setting the window just changed. `synchronize` merges by key, so it keeps
    /// what another process wrote to other keys. Linux Foundation posts no change notification
    /// for a write either, so defaults observers would see one made outside a view's own storage
    /// (Add here leaving Add Plugin mode through the settings manager) only at the next
    /// reconciliation, seconds later; each write posts it.
    private final class WriteThroughDefaults: UserDefaults {
        override func set(_ value: Any?, forKey defaultName: String) {
            super.set(value, forKey: defaultName)
            _ = synchronize()
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
        }

        override func removeObject(forKey defaultName: String) {
            super.removeObject(forKey: defaultName)
            _ = synchronize()
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
        }
    }

    /// A test launch's suite, one instance per name as the app's own preferences are. Each
    /// instance keeps its own copy in memory, so with a new one on every read a window kept
    /// showing a setting a manager had just changed through another (Add Plugin mode, for seconds).
    private static let testSuites = TestSuites()

    private final class TestSuites: @unchecked Sendable {
        private let lock = NSLock()
        private var suites: [String: UserDefaults] = [:]

        func named(_ name: String) -> UserDefaults? {
            lock.lock()
            defer { lock.unlock() }
            if let suite = suites[name] { return suite }
            let suite = WriteThroughDefaults(suiteName: name)
            suites[name] = suite
            return suite
        }
    }
    #endif

    /// Whether two preference snapshots hold the same values. Linux Foundation's `NSDictionary`
    /// compares the Swift values it boxes by identity, so it never finds two snapshots equal.
    package static func samePreferences(_ lhs: Any, _ rhs: Any) -> Bool {
        #if !os(Linux)
        return (lhs as AnyObject).isEqual(rhs)
        #else
        switch (lhs, rhs) {
        case let (lhs as [String: Any], rhs as [String: Any]):
            return lhs.count == rhs.count && lhs.allSatisfy { key, value in rhs[key].map { samePreferences(value, $0) } ?? false }
        case let (lhs as [Any], rhs as [Any]):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { samePreferences($0, $1) }
        case let (lhs as AnyHashable, rhs as AnyHashable):
            return lhs == rhs
        default:
            return false
        }
        #endif
    }

    /// Whether a task moving to Review or Waiting Response plays its sound; on unless turned off.
    package static let statusSoundsEnabledKey = "statusSoundsEnabled"

    package static func statusSoundsEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: statusSoundsEnabledKey) as? Bool ?? true
    }

    /// Whether Playhouse suggests a next prompt after each turn (`PromptSuggestions`). On by default.
    package static let promptSuggestionsEnabledKey = "promptSuggestionsEnabled"

    package static func promptSuggestionsEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: promptSuggestionsEnabledKey) as? Bool ?? true
    }
    /// The Optimized context choice last made in any board task's composer (full or
    /// optimized), which every new board task starts with. Unset until first chosen.
    package static let conversationContextModeKey = "conversationContextMode"
    /// Playhouse's own context compaction triggers, shared by Claude and Codex task
    /// sessions. A threshold saved by earlier builds under "autoCompactionThresholdTokens"
    /// is no longer read: each provider's native auto-compaction owns that decision.
    package static let autoCompactionEnabledKey = "autoCompactionEnabled"
    package static let autoCompactionIdleMinutesKey = "autoCompactionIdleMinutes"
    package static let autoCompactionMinimumKey = "autoCompactionMinimumTokens"
    /// Add Plugin mode: the window shows "Add here" placeholders at every plugin placement.
    package static let pluginAddModeKey = "pluginAddMode"
    /// Bumped whenever the plugins folder changes (`plugin refresh`, `plugin delete`), so
    /// the window reloads its installed plugins.
    package static let pluginsRevisionKey = "pluginsRevision"
    /// The ids of the plugins, built-in or installed, the user disabled.
    package static let disabledPluginIDsKey = "disabledPluginIDs"
    /// Each plugin's own saved values (`plugin state`), as JSON keyed by plugin id.
    package static let pluginStatesKey = "pluginStates"
    /// Set once the tasks' pull request modes, from before the `pull-request-mode`
    /// plugin kept them in its state, were carried into that state.
    package static let legacyPullRequestModesImportedKey = "legacyPullRequestModesImported"
    /// Set once the tasks saved while PR was the default pull request mode got
    /// PR saved as their own, before Manual became the default.
    package static let existingTaskPullRequestModesPinnedKey = "existingTaskPullRequestModesPinned"

    #if DEBUG
    /// A test launch's preferences suite. On Linux it is one instance per name, so the daemon's
    /// store for a request and the managers that read `preferencesStore` share one copy of it.
    package static func testSuite(named name: String) -> UserDefaults? {
        #if os(Linux)
        testSuites.named(name)
        #else
        UserDefaults(suiteName: name)
        #endif
    }
    #endif

    package static var preferencesStore: UserDefaults {
        #if DEBUG
        if let suiteName = PlayhouseProcessEnvironment.current["PLAYHOUSE_E2E_DEFAULTS_SUITE"],
           let suite = testSuite(named: suiteName) {
            return suite
        }
        #endif
        return applicationPreferences
    }

    /// The app's own preferences domain, which `@AppStorage` uses when it names no store.
    #if os(Linux)
    /// Linux Foundation names `.standard` after the process, which would give the app and the
    /// daemon separate files. Both use the suite the daemon opens, the app's identifier, which
    /// is what `.standard` is in the macOS app.
    package static let applicationPreferences: UserDefaults = WriteThroughDefaults(
        suiteName: PlayhouseAppIdentity.preferencesSuiteName
    ) ?? .standard
    #else
    package static var applicationPreferences: UserDefaults { .standard }
    #endif

    /// Where a provider runs for a task with no repository or folder: the repository root
    /// that repository suggestions come from, so an agent's searches stay among the user's
    /// repositories instead of walking the home folder into other apps' data (which macOS
    /// guards with an "access data from other apps" prompt). Home only while no root is set.
    package static var rootlessWorkingDirectoryURL: URL {
        validDirectoryURL(for: preferencesStore.string(forKey: defaultParentFolderKey) ?? "")
            ?? FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    package static func validDirectoryURL(for path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return url
    }
}

package struct ConversationWorkspaceContext {
    package let roots: [URL]
    package let cwd: URL
    /// The skill folders each provider needs passed so it sees the whole
    /// gallery. Only a turn's own launch sets it.
    package var skillBridge: SkillBridgeLaunch?
    /// The rule files each provider is handed or told to skip. Only a turn's own launch sets it.
    package var ruleBridge: RuleBridgeLaunch?
    /// The MCP servers each provider is passed or told to skip. Only a turn's own launch sets it.
    package var mcpBridge: McpBridgeLaunch?
    /// A side chat's turns may read the workspace and run the Playhouse CLI but never
    /// change files (see `SideChatReadOnlyPolicy`): Codex runs them in its read-only sandbox,
    /// whose CLI calls the daemon limits to board requests, and Claude Code, which has no
    /// sandbox, checks every tool call in a hook that runs before the user's own allow rules.
    /// MCP tools stay available on both providers, as Codex's sandbox does not cover them.
    package var isReadOnly = false
    /// Whether the turn's provider is launched asking for its own next-prompt suggestions
    /// (`PromptSuggestions.requestsNative`). Only a task or chat turn's own launch sets it.
    package var requestsPromptSuggestions = false
    /// Set for a one-shot helper turn, such as naming a task, whose whole context is this
    /// system prompt and its message: the provider's own system prompt, rule files, skills,
    /// MCP servers, plugins, hooks and tools are left out, as far as each provider allows
    /// (see `CodexAppServerClient.bareHelperThreadConfig`). See `bareHelper(systemPrompt:)`.
    package private(set) var bareSystemPrompt: String?

    /// This workspace for a bare helper turn: what a turn's launch adds is dropped, and the
    /// providers launch with `systemPrompt` as everything besides the message.
    package func bareHelper(systemPrompt: String) -> ConversationWorkspaceContext {
        var bare = self
        bare.skillBridge = nil
        bare.ruleBridge = nil
        bare.mcpBridge = nil
        bare.bareSystemPrompt = systemPrompt
        return bare
    }

    /// One Codex thread config joining what skills and MCP servers each need.
    package var codexThreadConfig: [String: Any]? {
        var config = skillBridge?.codexThreadConfig ?? [:]
        if let servers = mcpBridge?.codexServers { config["mcp_servers"] = servers }
        return config.isEmpty ? nil : config
    }

    /// With no roots the provider runs in `rootlessDirectory`, else in the configured
    /// repository root (`WorkspaceSettings.rootlessWorkingDirectoryURL`).
    package init(roots: [URL], rootlessDirectory: URL? = nil) throws {
        let normalized = roots.map(\.standardizedFileURL)
        guard normalized.allSatisfy({ WorkspaceSettings.validDirectoryURL(for: $0.path) != nil }) else {
            throw WorkspaceError.unavailableRoot
        }
        let uniqueRoots = Array(NSOrderedSet(array: normalized.map(\.path))).compactMap {
            ($0 as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        self.roots = uniqueRoots
        cwd = uniqueRoots.first ?? rootlessDirectory?.standardizedFileURL ?? WorkspaceSettings.rootlessWorkingDirectoryURL
    }
}

package enum WorkspaceError: LocalizedError {
    case unavailableRoot

    package var errorDescription: String? {
        switch self {
        case .unavailableRoot:
            "One or more working folders are unavailable. Edit the task folders and try again."
        }
    }
}


package enum RepositoryScanner {
    package static func scan(parent: URL) async -> [URL] {
        await Task.detached(priority: .utility) {
            scanSynchronously(parent: parent)
        }.value
    }

    package static func scanSynchronously(parent: URL) -> [URL] {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let enumerator = manager.enumerator(
                at: parent,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [],
                errorHandler: { _, _ in true }
              ) else { return [] }

        let markerAtParent = parent.appendingPathComponent(".git", isDirectory: false)
        if manager.fileExists(atPath: markerAtParent.path) {
            return [parent.standardizedFileURL]
        }

        var repositories: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values?.isDirectory == true else { continue }

            let marker = url.appendingPathComponent(".git", isDirectory: false)
            if manager.fileExists(atPath: marker.path) {
                repositories.append(url.standardizedFileURL)
                enumerator.skipDescendants()
            }
        }
        return repositories.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }
}

/// The environment work should run with. The bridge daemon scopes each request
/// to its caller's environment (`BridgeRequest.environment`) for the life of
/// that request's task, including across suspension points while other requests
/// interleave on the main actor. Outside a request, such as in the GUI app, this
/// is simply this process's own environment.
package enum PlayhouseProcessEnvironment {
    @TaskLocal package static var requestEnvironment: [String: String]?

    package static var current: [String: String] {
        requestEnvironment ?? ProcessInfo.processInfo.environment
    }
}

/// One bridge request's diagnostics routing. A single daemon process serves
/// requests for different stores, so each request keeps its own store-directory
/// selection (as each XPC service process once had), and records it makes
/// before choosing that directory wait for it instead of landing elsewhere.
/// Only touched on the main actor.
package final class PlayhouseDiagnosticsScope: @unchecked Sendable {
    package let id = UUID()
    package var directoryOverride: URL?
    package var awaitingDirectory = true

    package init() {}
}

/// What a request's background work needs to keep behaving as part of that
/// request after the request has returned: its environment, its diagnostics
/// scope, and the request itself, whose isolation the plugin services' commands
/// reuse when a change it made raises an event (`PlayhouseEvents.origin`).
/// `Task.detached` doesn't inherit task-local values.
package struct PlayhouseRequestContext: Sendable {
    @TaskLocal package static var diagnosticsScope: PlayhouseDiagnosticsScope?

    package let environment: [String: String]?
    package let scope: PlayhouseDiagnosticsScope?
    package var origin: BridgeRequest? = nil

    @MainActor package static func capture() -> PlayhouseRequestContext {
        PlayhouseRequestContext(environment: PlayhouseProcessEnvironment.requestEnvironment, scope: diagnosticsScope, origin: PlayhouseEvents.origin)
    }

    package func run<T>(_ operation: () async throws -> T) async rethrows -> T {
        try await PlayhouseProcessEnvironment.$requestEnvironment.withValue(environment) {
            try await Self.$diagnosticsScope.withValue(scope) {
                try await PlayhouseEvents.$origin.withValue(origin) {
                    try await operation()
                }
            }
        }
    }

    /// The values of `run` for synchronous work on a thread of its own, outside any task; a value
    /// added to one belongs in the other. `origin` is left out: only main-actor code reads it, and
    /// work on this thread can't reach that synchronously.
    package func runSynchronously<T>(_ operation: () throws -> T) rethrows -> T {
        try PlayhouseProcessEnvironment.$requestEnvironment.withValue(environment) {
            try Self.$diagnosticsScope.withValue(scope) {
                try operation()
            }
        }
    }

    package init(environment: [String: String]?, scope: PlayhouseDiagnosticsScope?, origin: BridgeRequest? = nil) {
        self.environment = environment
        self.scope = scope
        self.origin = origin
    }
}

package enum PlayhouseAppIdentity {
    /// The main window's title on both platforms: `PLAYHOUSE_WINDOW_TITLE` when set, otherwise
    /// "Playhouse — <label>" for a worktree build that scripts/run.sh launches with
    /// `PLAYHOUSE_WORKTREE_LABEL`, and "Playhouse" for the primary app.
    package static func windowTitle(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let configured = environment["PLAYHOUSE_WINDOW_TITLE"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configured, !configured.isEmpty { return configured }
        let label = environment["PLAYHOUSE_WORKTREE_LABEL"].flatMap { $0.isEmpty ? nil : $0 }
        return label.map { "Playhouse — \($0)" } ?? "Playhouse"
    }

    package static func siblingExecutable(_ name: String) -> URL? {
        #if os(Linux)
        let executable = POSIX.currentExecutablePath().map { URL(fileURLWithPath: $0) }
        #else
        let executable = Bundle.main.executableURL
        #endif
        return executable?.deletingLastPathComponent().appendingPathComponent(name)
    }

    #if os(Linux)
    /// The identity scripts/app-profile.sh gives a Linux dev build in `playhouse-identity.json`
    /// beside its binaries, the counterpart of the Info.plist keys a macOS build carries. The app,
    /// CLI and daemon each read it at startup. A build without one, such as the installed package,
    /// is the primary app.
    package struct LinuxBuildIdentity: Decodable, Equatable {
        package static let fileName = "playhouse-identity.json"
        package var applicationIdentifier: String
        package var bridgeIdentifier: String
        package var worktreeKey: String?
        package var dataDirectory: String
        package var sourceWorktree: String
        package var storeCompatibilityVersion: String
    }

    package static let linuxBuildIdentity: LinuxBuildIdentity? = {
        guard let url = siblingExecutable(LinuxBuildIdentity.fileName),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        // A build whose identity can't be read must not fall back to the primary app's store.
        guard let data = try? Data(contentsOf: url),
              let identity = try? JSONDecoder().decode(LinuxBuildIdentity.self, from: data),
              identity.storeCompatibilityVersion == "2",
              identity.dataDirectory.hasPrefix("/"), identity.sourceWorktree.hasPrefix("/"),
              identity.worktreeKey == worktreeKey(for: identity.applicationIdentifier),
              identity.applicationIdentifier == "com.playhouse.app"
                || BridgeContract.isTestBundle(identity.applicationIdentifier)
                || identity.worktreeKey != nil,
              identity.bridgeIdentifier == BridgeContract.serviceName(forApplication: identity.applicationIdentifier) else {
            FileHandle.standardError.write(Data("Playhouse cannot read its build identity at \(url.path). Rebuild it with scripts/run.sh.\n".utf8))
            exit(78)
        }
        return identity
    }()
    #endif

    package static var applicationIdentifier: String {
        #if os(Linux)
        linuxBuildIdentity?.applicationIdentifier ?? "com.playhouse.app"
        #else
        Bundle.main.infoDictionary?["PlayhouseApplicationBundleIdentifier"] as? String
            ?? Bundle.main.bundleIdentifier ?? ""
        #endif
    }

    /// The preferences domain the app and its daemon share: the app's identifier, so each
    /// worktree's app keeps its own settings.
    package static var preferencesSuiteName: String {
        #if os(Linux)
        applicationIdentifier
        #else
        Bundle.main.infoDictionary?["PlayhouseApplicationBundleIdentifier"] as? String ?? "com.playhouse.app"
        #endif
    }

    package static var isTestBundle: Bool {
        BridgeContract.isTestBundle(applicationIdentifier)
    }

    package static var worktreeKey: String? {
        worktreeKey(for: applicationIdentifier)
    }

    private static func worktreeKey(for applicationIdentifier: String) -> String? {
        let prefix = "com.playhouse.app.worktree."
        guard applicationIdentifier.hasPrefix(prefix) else { return nil }
        let remainder = String(applicationIdentifier.dropFirst(prefix.count))
        let key = String(remainder.prefix(17))
        guard key.count == 17, key.first == "w",
              key.dropFirst().allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        let suffix = remainder.dropFirst(key.count)
        guard suffix.isEmpty || (BridgeContract.isTestBundle(applicationIdentifier) && suffix.hasPrefix(".e2e.")) else { return nil }
        return key
    }

    package static func defaultDataDirectory() throws -> URL {
        #if os(Linux)
        let base = linuxDataDirectory(dataHome: ProcessInfo.processInfo.environment["XDG_DATA_HOME"])
        guard let worktreeKey else { return base }
        return base.appendingPathComponent("Worktrees", isDirectory: true)
            .appendingPathComponent(worktreeKey, isDirectory: true)
        #else
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("Playhouse", isDirectory: true)
        guard let worktreeKey else { return support }
        return support.appendingPathComponent("Worktrees", isDirectory: true)
            .appendingPathComponent(worktreeKey, isDirectory: true)
        #endif
    }

    #if os(Linux)
    package static func linuxDataDirectory(dataHome: String?) -> URL {
        let base = dataHome.flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share", isDirectory: true)
        return base.appendingPathComponent("playhouse", isDirectory: true)
    }
    #endif
}
