/// Queued and running work that must outlive its bridge request, such as a delayed
/// plugin poll or a turn launched by a schedule tick. The daemon installs the hooks;
/// in any other process they're no-ops.
package enum BridgeBackgroundWork {
    package nonisolated(unsafe) static var onBegin: (() -> Void)?
    package nonisolated(unsafe) static var onEnd: (() -> Void)?
    #if os(Linux)
    package nonisolated(unsafe) static var onBeginInstallWork: (() -> Void)?
    package nonisolated(unsafe) static var onEndInstallWork: (() -> Void)?
    #endif

    @MainActor
    package static func start(countsAsWorkForUpdate: Bool = true, _ operation: @escaping @MainActor () async -> Void) {
        onBegin?()
        #if os(Linux)
        if countsAsWorkForUpdate { onBeginInstallWork?() }
        #endif
        Task { @MainActor in
            await operation()
            #if os(Linux)
            if countsAsWorkForUpdate { onEndInstallWork?() }
            #endif
            onEnd?()
        }
    }
}
