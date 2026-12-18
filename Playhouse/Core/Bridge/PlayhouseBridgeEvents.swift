import Foundation

extension PlayhouseEvents {
    package static func relayToDaemon(using client: DaemonClient) {
        forward = { event in
            Task { @MainActor in
                do {
                    try await client.call("events.receive", ["event": try BridgeValue.encoding(event)])
                } catch {
                    PlayhouseDiagnostics.record("event.forward.failed", fields: ["name": event.name, "error": "\(error)"])
                }
            }
        }
        Task { @MainActor in
            while !Task.isCancelled {
                do {
                    try await client.call("events.subscribe") { frame in
                        guard let event = try? frame.payload.decoded(PlayhouseEvent.self) else { return }
                        receive(event)
                    }
                } catch {
                    PlayhouseDiagnostics.record("event.subscription.failed", fields: PlayhouseDiagnostics.errorFields(error))
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
