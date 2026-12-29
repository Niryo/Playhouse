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
        package var events: [Event]?
        package var hosted: Bool?
        /// The atoms cast vertically offset shadows, which the macOS tool draws as their window does.
        package var offsetShadows: Bool?
        /// AppKit draws the atom from bitmap artwork, which the macOS tool takes at the fixture's scale.
        package var scaledArtwork: Bool?
        package var theme: String
        package var scale: Int32
        package var width: Int32
        package var height: Int32

        package var isValid: Bool {
            id.range(of: #"^[a-z0-9]+(?:[._-][a-z0-9]+)*$"#, options: .regularExpression) != nil &&
                [1, 2].contains(scale) && (1...2048).contains(width) && (1...2048).contains(height) &&
                ["light", "dark"].contains(theme) && ((page == nil) != (atom == nil)) &&
                (events == nil || page != nil) && (offsetShadows != true || hosted == true)
                && (scaledArtwork != true || hosted == true)
        }
    }

    /// An event sent to a Catalog element before the capture, to show a state the
    /// page reaches only through interaction (an open page, a collapsed section).
    package struct Event: Decodable, Sendable {
        package var testID: String
        package var event: String
        package var value: String?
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
    package static func catalogNodes(_ fixture: Fixture, pageName: String, resources: URL)
        throws -> (runtime: PluginRuntime, nodes: [PluginNode]) {
        let page = try PluginRenderCommand.catalogPage(pageName, resources: resources)
        let runtime = try PluginRuntime(source: page.source, sourceName: pageName + ".js",
                                        props: page.props, resources: resources, timers: .manual)
        guard runtime.errors.isEmpty, !runtime.tree.root.children.isEmpty else {
            throw AtomSnapshotError(message: "Catalog page \(pageName) did not render: \(runtime.errors.joined(separator: ", ")).")
        }
        for event in fixture.events ?? [] {
            guard let node = findNode(event.testID, in: runtime.tree.root.children),
                  runtime.dispatch(nodeID: node.id, event: event.event, value: event.value.map(PluginValue.string)),
                  runtime.errors.isEmpty else {
                throw AtomSnapshotError(message: "Catalog page \(pageName) did not take \(event.event) on \(event.testID).")
            }
        }
        let roots = runtime.tree.root.children
        let nodes = try fixture.nodeIDs.map { ids in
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
