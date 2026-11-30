import Foundation
import PlayhouseCore

package struct AtomSnapshotInputs: Decodable {
    package var fixtures: [Fixture]

    package struct Fixture: Decodable, Sendable {
        package var id: String
        package var page: String?
        package var atom: String?
        package var common: AtomCommon?
        package var nodeIDs: [String]?
        package var hosted: Bool?
        package var theme: String
        package var scale: Int32
        package var width: Int32
        package var height: Int32

        package var isValid: Bool {
            id.range(of: #"^[a-z0-9]+(?:[._-][a-z0-9]+)*$"#, options: .regularExpression) != nil &&
                [1, 2].contains(scale) && (1...2048).contains(width) && (1...2048).contains(height) &&
                ["light", "dark"].contains(theme) && ((page == nil) != (atom == nil))
        }
    }

    package static func load(path: String) throws -> Self {
        let input = try JSONDecoder().decode(Self.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard !input.fixtures.isEmpty, input.fixtures.allSatisfy(\.isValid),
              Set(input.fixtures.map(\.id)).count == input.fixtures.count else {
            throw AtomSnapshotError(message: "The atom manifest contains an invalid or duplicate fixture.")
        }
        return input
    }

    @MainActor
    package static func catalogNodes(pageName: String, nodeIDs: [String]?, resources: URL)
        throws -> (runtime: PluginRuntime, nodes: [PluginNode]) {
        let page = try PluginRenderCommand.catalogPage(pageName, resources: resources)
        let runtime = try PluginRuntime(source: page.source, sourceName: pageName + ".js",
                                        props: page.props, resources: resources, timers: .manual)
        let roots = runtime.tree.root.children
        guard runtime.errors.isEmpty, !roots.isEmpty else {
            throw AtomSnapshotError(message: "Catalog page \(pageName) did not render: \(runtime.errors.joined(separator: ", ")).")
        }
        let nodes = try nodeIDs.map { ids in
            try ids.map { id in
                guard let node = findNode(id, in: roots) else {
                    throw AtomSnapshotError(message: "Catalog page \(pageName) has no element named \(id).")
                }
                return node
            }
        } ?? roots
        return (runtime, nodes)
    }

    @MainActor
    private static func findNode(_ id: String, in nodes: [PluginNode]) -> PluginNode? {
        for node in nodes {
            if (try? node.resolved.get().common.testID) == id { return node }
            if let child = findNode(id, in: node.children) { return child }
        }
        return nil
    }
}

package struct AtomSnapshotError: LocalizedError {
    package var message: String
    package var errorDescription: String? { message }

    package init(message: String) {
        self.message = message
    }
}
