import Foundation

/// One private OpenCode server per step. Monitor access is set on its fresh
/// session, with the same event and permission handling as an OpenCode turn.
enum MonitorOpenCodeStep {
    static func run(process: AgentProcessIdentity, output: URL, scratch: URL, cwd: String,
                    executable: String, password: String, prompt: String, model: String?,
                    effort: ConversationEffort?) async throws -> String {
        let port = try await listeningPort(process: process, output: output)
        let server = OpenCodeSharedServer(runDirectory: scratch, keyHash: "monitor", serviceName: AgentRunService.name)
        let manifest = OpenCodeServerManifest(
            serviceName: server.serviceName, keyHash: server.keyHash, state: "running",
            process: process, createdAt: .now, port: port, password: password,
            resolvedExecutablePath: executable
        )
        return try await send(server: server, manifest: manifest, cwd: cwd, prompt: prompt, model: model, effort: effort)
    }

    private static func listeningPort(process: AgentProcessIdentity, output: URL) async throws -> Int {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let port = OpenCodeSharedServer.listeningPort(in: output) { return port }
            guard process.isAlive else { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw MonitorStepRunner.Failure.step("The OpenCode monitor server did not start.")
    }

    @MainActor
    private static func send(server: OpenCodeSharedServer, manifest: OpenCodeServerManifest,
                             cwd: String, prompt: String, model: String?, effort: ConversationEffort?) async throws -> String {
        let connection = OpenCodeServerConnection(server: server, manifest: manifest, ownership: nil)
        let session = try await connection.data("POST", "api/session", body: [
            "location": ["directory": cwd],
            "permissions": [["action": "*", "resource": "*", "effect": "allow"]],
        ])
        guard let sessionID = session["id"] as? String, !sessionID.isEmpty else {
            throw MonitorStepRunner.Failure.step("OpenCode did not create the monitor session.")
        }
        let explicitModel = model == OpenCodeClient.defaultModelID ? nil : model
        if explicitModel != nil || effort != nil {
            let catalog = effort == nil ? nil : try await OpenCodeClient.readModelCatalog(connection: connection, cwd: cwd)
            let model = explicitModel ?? catalog?.models.first(where: \.isDefault)?.id
            guard let model, let slash = model.firstIndex(of: "/") else {
                throw MonitorStepRunner.Failure.step("OpenCode did not resolve the monitor model.")
            }
            var reference: [String: Any] = [
                "providerID": String(model[..<slash]), "id": String(model[model.index(after: slash)...])
            ]
            if let effort {
                guard let variant = OpenCodeClient.variant(for: effort, among: catalog?.variants[model] ?? []) else {
                    throw MonitorStepRunner.Failure.step("OpenCode model \(model) does not support \(effort.title) effort.")
                }
                reference["variant"] = variant
            }
            try await connection.request("POST", "api/session/\(sessionID)/model", body: ["model": reference])
        }

        var answer = ""
        let turn = OpenCodeTurn(
            sessionID: sessionID, connection: connection, owner: nil, mode: .code, readOnly: false,
            callbacks: ConversationTurnCallbacks(
                onDelta: { _ in }, onFinalMessage: { answer = $0 }, onActivity: { _ in },
                onDiff: { _ in }, onHistory: { _ in }, onActionRequest: {}, onUserInput: { _ in },
                onSteerMessage: { _, _ in }, onProgressMessage: { _ in }, onMessageTimestamp: { _, _ in },
                onTurnStarted: { _ in }, onTokenUsage: { _ in }
            )
        )
        // Every form on this private server belongs to this step, including global MCP input.
        let subscription = try await connection.subscribe { [weak turn] event in
            if event["type"] as? String == "form.created" {
                turn?.finish(.failure(MonitorStepRunner.Failure.inputRequired))
            }
        }
        defer { connection.unsubscribe(subscription) }
        do {
            try await turn.run(text: prompt, imageDataURLs: [], cwd: cwd)
            _ = try? await connection.request("DELETE", "api/session/\(sessionID)", timeout: 5)
            return answer.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            // Killing the private process also stops tools and subprocesses initiated by its session.
            turn.finish(.failure(error))
            throw error
        }
    }
}
