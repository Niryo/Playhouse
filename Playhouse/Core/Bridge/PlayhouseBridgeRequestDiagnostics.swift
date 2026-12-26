import Foundation

extension PlayhouseBridgeRuntime {
    package static func diagnosticRequestFields(_ request: BridgeRequest) -> [String: String] {
        var fields = [
            "requestID": request.id,
            "command": request.command,
            "argumentCount": String(request.arguments.count),
            "argumentNames": request.arguments.keys.sorted().joined(separator: ",")
        ]
        for key in ["taskID", "pageID", "page", "threadID", "confirmationID"] {
            if let value = request.arguments[key]?.string, let id = UUID(uuidString: value) {
                fields["argument.\(key)"] = id.uuidString
            }
        }
        fields["argument.__guiRuntime"] = String(request.arguments["__guiRuntime"]?.bool == true)
        for key in ["message", "text", "prompt", "body", "summary", "answers", "images", "content"] {
            switch request.arguments[key] {
            case .string(let text): fields["argument.\(key).utf8Bytes"] = String(text.utf8.count)
            case .array(let values): fields["argument.\(key).itemCount"] = String(values.count)
            case .object(let values): fields["argument.\(key).itemCount"] = String(values.count)
            default: break
            }
        }
        if let depth = request.arguments["__pluginEventDepth"]?.int {
            fields["argument.__pluginEventDepth"] = String(depth)
        }
        if case .array(let repositories) = request.arguments["repositories"] {
            for (index, repository) in repositories.enumerated() {
                if let path = repository.object?["repositoryPath"]?.string {
                    fields["argument.repositories.\(index).repositoryPath"] = path
                }
            }
        }
        if case .array(let images) = request.arguments["images"] {
            for (index, image) in images.enumerated() {
                guard let dataURL = image.string, let separator = dataURL.utf8.prefix(64).firstIndex(of: 44) else { continue }
                let header = dataURL[..<separator]
                let supportedTypes = ["image/png", "image/jpeg", "image/webp", "image/gif", "image/heic"]
                guard let mime = supportedTypes.first(where: { header == "data:\($0);base64" }) else { continue }
                fields["argument.images.\(index).mime"] = mime
                fields["argument.images.\(index).encodedCharacterCount"] = String(dataURL[dataURL.index(after: separator)...].utf8.count)
            }
        }
        return fields
    }

    package static func diagnosticResultFields(_ result: BridgeValue) -> [String: String] {
        switch result {
        case .object(let values):
            var fields = ["resultKind": "object", "resultFieldCount": String(values.count)]
            if let interrupted = values["interrupted"]?.bool {
                fields["result.interrupted"] = String(interrupted)
                fields["result.confirmationRequired"] = String(values["confirmationID"]?.string != nil)
                if let confirmation = values["confirmationID"]?.string.flatMap(UUID.init(uuidString:)) {
                    fields["result.confirmationID"] = confirmation.uuidString
                }
            }
            for key in ["id", "status", "taskStatus", "command", "count"] {
                if let value = values[key]?.string { fields["result.\(key)"] = value }
                else if let value = values[key] {
                    switch value {
                    case .integer(let number): fields["result.\(key)"] = String(number)
                    case .boolean(let boolean): fields["result.\(key)"] = String(boolean)
                    default: break
                    }
                }
            }
            return fields
        case .array(let values):
            return ["resultKind": "array", "resultItemCount": String(values.count)]
        case .string(let value):
            return ["resultKind": "string", "resultUTF8Bytes": String(value.utf8.count)]
        case .integer, .decimal, .boolean:
            return ["resultKind": "scalar"]
        case .null:
            return ["resultKind": "null"]
        }
    }

    package static func elapsedMilliseconds(since start: UInt64) -> String {
        String((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    /// A standalone chat owns no repositories or worktree roots. It is not a task, so these
    /// commands could only ever fail for it; rejecting by chat identity reports why, instead
    /// of the bare "task not found" the `BoardTask` lookup would otherwise produce.
    package static func rejectStandaloneChat(_ taskManager: BoardTaskManager, _ taskID: UUID) throws {
        guard try taskManager.standaloneChatModel(taskID) != nil else { return }
        throw BridgeCommandError(code: "invalid_argument", message: "Standalone chat does not support repositories or worktree roots.")
    }

    package static func decode<T: Decodable>(_ value: BridgeValue?) throws -> T {
        guard let value else {
            throw BridgeCommandError(code: "invalid_argument", message: "A required argument is missing.")
        }
        return try value.decoded(T.self)
    }

    package nonisolated static func value<T: Encodable>(_ value: T) throws -> BridgeValue {
        let data = try JSONEncoder.bridge.encode(value)
        return try JSONDecoder().decode(BridgeValue.self, from: data)
    }

    /// A history read's messages with what the transcript shows for each (`display`: its text,
    /// and the automatic sender of a message Playhouse or the provider's runtime sent itself).
    package nonisolated static func presentingMessages(_ history: BridgeValue, _ messages: [ConversationMessage]) -> BridgeValue {
        guard case .object(var object) = history, case .array(let encoded)? = object["messages"], encoded.count == messages.count else {
            return history
        }
        object["messages"] = .array(zip(encoded, messages).map { value, message in
            guard case .object(var fields) = value else { return value }
            let shown = ConversationDisplayText.presentation(of: message)
            var display: [String: BridgeValue] = ["text": .string(shown.text)]
            if let sender = shown.automaticSender { display["automaticSender"] = .string(sender) }
            fields["display"] = .object(display)
            return .object(fields)
        })
        return .object(object)
    }

    package static func autoCompactionValue(_ settings: ContextCompactionSettings) -> BridgeValue {
        .object([
            "enabled": .boolean(settings.enabled),
            "idleMinutes": .integer(settings.idleMinutes),
            "minimumTokens": .integer(settings.minimumTokens),
        ])
    }
}
