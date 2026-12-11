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
            let compact = commit.number > 1 && commit.ops.count > 8
            let text = summary(for: commit, compact: compact)
            #if os(Linux)
            // Keep the inline readout narrow and expose the full details through accessibility.
            AtomText(
                props: TextProps(text: text, size: 10, design: "monospaced", color: "tertiary", lineLimit: 1),
                common: AtomCommon(testID: "plugin-last-commit", value: compact ? summary(for: commit, compact: false) : nil, maxWidth: 430)
            )
            #else
            AtomText(props: TextProps(text: text, size: 10, design: "monospaced", color: "tertiary"),
                     common: AtomCommon(testID: "plugin-last-commit"))
            #endif
        }
    }

    private func summary(for commit: PluginCommitSummary, compact: Bool) -> String {
        if commit.number == 1 {
            return "Commit 1: initial render, \(commit.ops.count) ops"
        }
        // An unbounded list of operations and node IDs makes a large update resize the catalog.
        let nodeLabel = commit.touchedNodes.count == 1 ? "node" : "nodes"
        if compact {
            return "Commit \(commit.number): \(commit.ops.count) ops, \(commit.touchedNodes.count) \(nodeLabel)"
        }
        let operations = commit.ops.joined(separator: ", ")
        let nodes = commit.touchedNodes.map(String.init).joined(separator: ", ")
        return "Commit \(commit.number): \(operations) → \(nodeLabel) \(nodes)"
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
