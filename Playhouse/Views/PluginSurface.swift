import Foundation
import PlayhouseCore
import PlayhouseAtoms
import PlayhouseUI

/// Renders one plugin script: its runtime's node tree through the atom
/// registry, any errors, and what its last commit changed.
package struct PluginSurface: PHView {
    package let source: String
    package let name: String
    package var props: [String: PluginValue] = [:]
    @PHState private var runtime: PluginRuntime?
    @PHState private var loadError: String?

    package var body: some PHView {
        AtomStack(props: StackProps(spacing: 10, align: "leading")) {
            if let runtime {
                PHForEach(runtime.tree.root.children) { node in
                    PluginNodeView(node: node, events: runtime)
                }
                PluginErrors(errors: runtime.errors)
                PluginCommitReadout(tree: runtime.tree)
            } else if let loadError {
                PluginErrors(errors: [loadError])
            }
        }
        .phLoadPlugin(named: name, perform: load)
    }

    private func load() {
        do {
            runtime = try PluginRuntime(source: source, sourceName: name, props: props)
            loadError = nil
        } catch {
            runtime = nil
            loadError = error.localizedDescription
        }
    }

    package init(source: String, name: String, props: [String: PluginValue] = [:]) {
        self.source = source
        self.name = name
        self.props = props
    }
}

private struct PluginErrors: PHView {
    let errors: [String]

    var body: some PHView {
        PHForEach(Array(errors.enumerated()), id: \.offset) { _, error in
            AtomText(props: TextProps(text: error, size: 11, design: "monospaced", color: "red", selectable: true), common: AtomCommon(testID: "plugin-error"))
        }
    }
}

/// "Commit 3: text → node 36". It reads only `lastCommit`, so it updates once per commit.
private struct PluginCommitReadout: PHView {
    let tree: PluginNodeTree

    var body: some PHView {
        if let commit = tree.lastCommit {
            let summary = commit.number == 1
                ? "Commit 1: initial render, \(commit.ops.count) ops"
                : "Commit \(commit.number): \(commit.ops.joined(separator: ", ")) → \(commit.touchedNodes.count == 1 ? "node" : "nodes") \(commit.touchedNodes.map(String.init).joined(separator: ", "))"
            AtomText(props: TextProps(text: summary, size: 10, design: "monospaced", color: "tertiary"), common: AtomCommon(testID: "plugin-last-commit"))
        }
    }
}


private extension PHView {
    @MainActor
    func phLoadPlugin(named name: String, perform load: @escaping @MainActor () -> Void) -> some PHView {
        #if os(Linux)
        PHForEach([name], id: \.self) { _ in
            self.onAppear(perform: load)
        }
        #else
        self.task(id: name) { load() }
        #endif
    }
}
