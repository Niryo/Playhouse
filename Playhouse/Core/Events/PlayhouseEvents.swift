import Foundation

package struct PlayhouseEvent: Codable, Equatable, Sendable {
    package let name: String
    package let payload: [String: BridgeValue]
    package let pluginID: String?

    package init(name: String, payload: [String: BridgeValue], pluginID: String? = nil) {
        self.name = name
        self.payload = payload
        self.pluginID = pluginID
    }

    init?(bridge value: BridgeValue) {
        guard let object = value.object, let name = object["name"]?.string,
              let payload = object["payload"]?.object else { return nil }
        self.init(name: name, payload: payload, pluginID: object["pluginID"]?.string)
    }

    var bridgeValue: BridgeValue {
        var object: [String: BridgeValue] = ["name": .string(name), "payload": .object(payload)]
        if let pluginID { object["pluginID"] = .string(pluginID) }
        return .object(object)
    }

    package static func statusChanged(taskID: String, from: String, to: String) -> Self {
        Self(name: PlayhouseEventName.taskStatusChanged, payload: ["taskID": .string(taskID), "from": .string(from), "to": .string(to)])
    }
}

/// The local domain event dispatcher. Transport endpoints receive without forwarding again.
@MainActor
package enum PlayhouseEvents {
    @TaskLocal package static var origin: BridgeRequest?
    private static var receivers: [UUID: (PlayhouseEvent, BridgeRequest?) -> Void] = [:]
    package static var forward: ((PlayhouseEvent) -> Void)?

    @discardableResult
    package static func subscribe(_ receiver: @escaping (PlayhouseEvent, BridgeRequest?) -> Void) -> UUID {
        let id = UUID()
        receivers[id] = receiver
        return id
    }

    package static func unsubscribe(_ id: UUID) {
        receivers[id] = nil
    }

    package static func publish(_ event: PlayhouseEvent) {
        receive(event)
        forward?(event)
    }

    package static func receive(_ event: PlayhouseEvent) {
        for receiver in Array(receivers.values) {
            receiver(event, origin)
        }
    }

    package static func stream(matching predicate: @escaping (PlayhouseEvent, BridgeRequest?) -> Bool) -> AsyncStream<PlayhouseEvent> {
        AsyncStream { continuation in
            let id = subscribe { event, request in
                if predicate(event, request) { continuation.yield(event) }
            }
            continuation.onTermination = { _ in
                Task { @MainActor in unsubscribe(id) }
            }
        }
    }
}
