import Foundation

/// `playhouse plugin render`: runs a plugin headlessly through the same
/// runtime and node tree the app renders, sends it events by the testID of
/// the atom that raises them, and reports every commit and the final tree.
/// The app's catalog pages run the same way with `page`.
package struct PluginRenderCommand: Sendable {
    /// One step after the first render, run in order.
    package enum Event: Sendable {
        /// `<testID>:<event>[:<value>]`: an atom's handler, as a click or an edit raises it.
        case atom(testID: String, name: String, value: String?)
        /// `@<name>[:<json payload>]`: an app event to the plugin's `Playhouse.on` listeners.
        case app(PluginEvent)
        /// `+<seconds>`: advances the clock, firing the timers that come due.
        case advance(Double)

        package init(parsing text: String) throws {
            if text.hasPrefix("@") {
                self = .app(try PluginEvent(parsing: String(text.dropFirst())))
                return
            }
            if text.hasPrefix("+") {
                guard let seconds = Double(text.dropFirst()), seconds >= 0 else {
                    throw PluginTreeError(message: "A clock step is +<seconds>, not \"\(text)\".")
                }
                self = .advance(seconds)
                return
            }
            let parts = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                throw PluginTreeError(message: "An event is <testID>:<event>[:<value>], @<app event>[:<json>] or +<seconds>, not \"\(text)\".")
            }
            self = .atom(testID: parts[0], name: parts[1], value: parts.count == 3 ? parts[2] : nil)
        }
    }

    package var file: String?
    package var page: String?
    /// Props under `propsJSON`, such as an installed plugin's placement context.
    package var baseProps: [String: PluginValue] = [:]
    package var propsJSON: String?
    /// Answers the plugin's `Playhouse.bridge` calls; without one they are
    /// rejected. `Playhouse.ui` calls are recorded and resolved with null, and
    /// those for the chat beside a page change `props.chat` as the window does;
    /// `fetch` calls reach the network as they do in the window.
    package var bridge: (@Sendable (String, PluginValue) async throws -> PluginValue)?
    /// Canned bridge answers, as `PluginServiceCommand.mocks`. `mcp.call`,
    /// `agent.run` and `agent.cancel` are `unavailable` here unless mocked.
    package var mocks: [String: PluginValue] = [:]
    /// An installed plugin's placement, which decides what its host refuses.
    package var placement: PluginPlacement?
    package var presentation: PluginPresentation?
    package var events: [Event] = []
    package var advance: Double = 0
    package var resources = PluginRuntime.bundledResources

    /// The catalog's pages, each `catalog/<page>.js` in the runtime folder.
    package static func catalogPages(resources: URL?) -> [String] {
        guard let folder = resources?.appendingPathComponent("catalog", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return files.filter { $0.hasSuffix(".js") }.map { String($0.dropLast(3)) }.sorted()
    }

    /// A catalog page's script and props: the sample data every page receives,
    /// the top-level fields of every `catalog/sample-*.json` in one object
    /// (the task item's `task`, the Agents info section's `agentsInfo`).
    package static func catalogPage(_ page: String, resources: URL?) throws -> (source: String, props: [String: PluginValue]) {
        guard let folder = resources?.appendingPathComponent("catalog", isDirectory: true) else {
            throw PluginTreeError(message: "This build has no bundled plugin runtime.")
        }
        guard catalogPages(resources: resources).contains(page) else {
            throw PluginTreeError(message: "Unknown catalog page \"\(page)\". Pages: \(catalogPages(resources: resources).joined(separator: ", ")).")
        }
        let source = try String(contentsOf: folder.appendingPathComponent("\(page).js"), encoding: .utf8)
        let samples = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("sample-") && $0.hasSuffix(".json") }
            .sorted()
        var props: [String: PluginValue] = [:]
        for sample in samples {
            let value = try JSONDecoder().decode(PluginValue.self, from: Data(contentsOf: folder.appendingPathComponent(sample)))
            for (key, field) in value.object ?? [:] {
                guard props[key] == nil else {
                    throw PluginTreeError(message: "Catalog sample \(sample) repeats the field \"\(key)\" of another sample.")
                }
                props[key] = field
            }
        }
        return (source, props)
    }

    package func run() async throws -> PluginValue {
        let source: String
        var props = baseProps
        let name: String
        if let page {
            let catalog = try Self.catalogPage(page, resources: resources)
            source = catalog.source
            props.merge(catalog.props) { _, new in new }
            name = "\(page).js"
        } else if let file {
            source = try String(contentsOf: URL(fileURLWithPath: file), encoding: .utf8)
            name = URL(fileURLWithPath: file).lastPathComponent
        } else {
            throw PluginTreeError(message: "Pass a plugin file or a catalog page.")
        }
        if let propsJSON {
            guard let object = try? JSONDecoder().decode(PluginValue.self, from: Data(propsJSON.utf8)).object else {
                throw PluginTreeError(message: "--props must be a JSON object.")
            }
            props.merge(object) { _, new in new }
        }

        let runtime = try PluginRuntime(source: source, sourceName: name, props: props, resources: resources, timers: .manual)
        var commits: [PluginValue] = []
        func noteCommit(_ step: String, since before: Int?) {
            guard let commit = runtime.tree.lastCommit, commit.number != before else { return }
            commits.append(.object([
                "step": .string(step),
                "number": .number(Double(commit.number)),
                "ops": .array(commit.ops.map(PluginValue.string)),
                "touchedNodes": .array(commit.touchedNodes.map { .number(Double($0)) })
            ]))
        }
        var hostCalls: [PluginValue] = []
        // Answers every pending host call, then runs the timers its answers
        // scheduled, until the plugin stops calling (bounded, for a loop).
        func settle() async {
            runtime.runDueTimers()
            for _ in 0..<50 {
                guard let call = runtime.pendingHostCalls.first else { return }
                var entry: [String: PluginValue] = ["kind": .string(call.kind), "name": .string(call.name), "arguments": call.arguments]
                let result: Result<PluginValue, PluginHostError>
                let mock = call.kind == "bridge" ? Self.mock(for: call, in: mocks) : nil
                if let refusal = PluginHostRules.refusal(kind: call.kind, name: call.name, placement: placement, presentation: presentation, arguments: call.arguments) {
                    result = .failure(refusal)
                } else if let mock {
                    if let error = mock.object?["error"]?.object, mock.object?.count == 1 {
                        result = .failure(PluginHostError(code: error["code"]?.string ?? "operation_failed", message: error["message"]?.string ?? "The mocked call failed."))
                    } else {
                        result = .success(mock)
                    }
                } else if call.kind == "bridge", PluginServiceCommand.providerCommands.contains(call.name) {
                    result = .failure(PluginHostError(code: "unavailable", message: "\(call.name) starts provider work, which plugin render only fakes: pass --mock \(call.name)=<json>."))
                } else if call.kind == "bridge", let bridge {
                    do {
                        result = .success(try await bridge(call.name, call.arguments))
                    } catch let error as PluginHostError {
                        result = .failure(error)
                    } catch {
                        result = .failure(PluginHostError(code: "operation_failed", message: error.localizedDescription))
                    }
                } else if call.kind == "bridge" {
                    result = .failure(PluginHostError(code: "unavailable", message: "Bridge calls are not available here."))
                } else if call.kind == "net" {
                    result = await PluginNetwork.fetch(call.arguments)
                } else if let bridge, let refusal = await PluginHostRules.missingTaskRefusal(kind: call.kind, name: call.name, arguments: call.arguments, bridge: { name, arguments in
                    do { return .success(try await bridge(name, arguments)) }
                    catch let error as PluginHostError { return .failure(error) }
                    catch { return .failure(PluginHostError(code: "operation_failed", message: error.localizedDescription)) }
                }) {
                    result = .failure(refusal)
                } else {
                    result = .success(.null)
                    if PluginHostRules.chatCalls.contains(call.name), let chat = PluginChatContext(props["chat"]) {
                        props["chat"] = chat.applying(call.name, call.arguments).value
                        runtime.updateProps(props)
                    }
                }
                switch result {
                case .success(let value): entry["ok"] = .bool(true); entry["result"] = value
                case .failure(let error): entry["ok"] = .bool(false); entry["error"] = .object(["code": .string(error.code), "message": .string(error.message)])
                }
                hostCalls.append(.object(entry))
                runtime.answerHostCall(call.id, result: result)
                runtime.runDueTimers()
            }
        }
        // Effects run from a zero-delay scheduler timer; flush them so the tree is settled.
        await settle()
        noteCommit("render", since: nil)
        var emitted: [PluginValue] = []
        for event in events where runtime.errors.isEmpty {
            let before = runtime.tree.lastCommit?.number
            switch event {
            case .atom(let testID, let name, let value):
                guard let node = Self.find(testID: testID, in: runtime.tree.root) else {
                    throw PluginTreeError(message: "No atom has testID \"\(testID)\".")
                }
                guard node.events.contains(name) else {
                    throw PluginTreeError(message: "<\(node.type)> \(testID) has no \(name) handler.")
                }
                runtime.dispatch(nodeID: node.id, event: name, value: value.map(PluginValue.string))
                await settle()
                noteCommit("\(testID):\(name)", since: before)
            case .app(let appEvent):
                let listeners = runtime.emit(appEvent)
                emitted.append(.object(["name": .string(appEvent.name), "listeners": .number(Double(listeners))]))
                await settle()
                noteCommit("@\(appEvent.name)", since: before)
            case .advance(let seconds):
                runtime.runDueTimers(advancing: seconds)
                await settle()
                noteCommit("+\(seconds)", since: before)
            }
        }
        if advance > 0, runtime.errors.isEmpty {
            let before = runtime.tree.lastCommit?.number
            runtime.runDueTimers(advancing: advance)
            await settle()
            noteCommit("advance", since: before)
        }
        return .object([
            "atoms": .array(AtomType.allCases.map { .string($0.rawValue) }),
            "containerAtoms": .array(AtomType.allCases.filter(\.isContainer).map { .string($0.rawValue) }),
            // Each atom's own props and events and the props every atom takes, as the catalog lists them.
            "atomSchema": .object(Dictionary(uniqueKeysWithValues: AtomType.allCases.map { atom in
                (atom.rawValue, PluginValue.object([
                    "props": .array(atom.propKeys.sorted().map(PluginValue.string)),
                    "events": .array(atom.events.sorted().map(PluginValue.string))
                ]))
            })),
            "commonProps": .array(AtomCommon.keys.sorted().map(PluginValue.string)),
            "commits": .array(commits),
            "tree": runtime.tree.snapshot(),
            "errors": .array(runtime.errors.map(PluginValue.string)),
            "hostCalls": .array(hostCalls),
            "emitted": .array(emitted),
            "log": .array(runtime.log.map { .string("\($0.level): \($0.message)") })
        ])
    }

    package static func mock(for call: PluginRuntime.HostCall, in mocks: [String: PluginValue]) -> PluginValue? {
        if call.name == "mcp.call", let tool = call.arguments.object?["tool"]?.string, let mock = mocks["mcp.call:\(tool)"] { return mock }
        return mocks[call.name]
    }

    package static func find(testID: String, in node: PluginNode) -> PluginNode? {
        if node.common?.testID == testID { return node }
        for child in node.children {
            if let found = find(testID: testID, in: child) { return found }
        }
        return nil
    }
}
