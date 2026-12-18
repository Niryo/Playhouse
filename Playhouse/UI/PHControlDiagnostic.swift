import Foundation
import PlayhouseCore

private struct PHDiagnosticTaskKey: PHEnvironmentKey {
    static let defaultValue: UUID? = nil
}

private struct PHDiagnosticChatPageKey: PHEnvironmentKey {
    static let defaultValue: String? = nil
}

private struct PHDiagnosticComposerKey: PHEnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension PHEnvironmentValues {
    package var diagnosticComposerID: UUID? {
        get { self[PHDiagnosticComposerKey.self] }
        set { self[PHDiagnosticComposerKey.self] = newValue }
    }

    package var diagnosticChatPageID: String? {
        get { self[PHDiagnosticChatPageKey.self] }
        set { self[PHDiagnosticChatPageKey.self] = newValue }
    }


    package var diagnosticTaskID: UUID? {
        get { self[PHDiagnosticTaskKey.self] }
        set { self[PHDiagnosticTaskKey.self] = newValue }
    }
}

/// Keep display text out of identifiers when the control has a stable test ID.
package struct PHControlDiagnostic {
    package var control: String?
    package var taskID: UUID?
    package var chatPageID: String?
    package var state: [String: String]

    package init(control: String? = nil, taskID: UUID? = nil, chatPageID: String? = nil, state: [String: String] = [:]) {
        self.control = control
        self.taskID = taskID
        self.chatPageID = chatPageID
        self.state = state
    }

    @MainActor
    @discardableResult
    package func activate<T>(
        source: String? = nil,
        file: StaticString = #fileID, line: UInt = #line,
        perform: () -> T
    ) -> T {
        var fields = state
        fields["view"] = String(describing: file)
        fields["taskID"] = taskID?.uuidString
        fields["chatPageID"] = chatPageID
        if let window = phDiagnosticWindow() { fields["window"] = window }
        return PlayhouseDiagnostics.interaction(control ?? "\(file):\(line)",
                                                source: source ?? phInputSource(),
                                                fields: fields, perform: perform)
    }
}
