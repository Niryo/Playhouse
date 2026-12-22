import AtomSnapshotInputs
import Foundation
import GtkBackend
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseGtkCapture
import PlayhouseLinuxNativeViews
import PlayhouseUI
import SwiftCrossUI

@MainActor
private struct CaptureArguments {
    var fixture: AtomSnapshotInputs.Fixture
    var output: String
    var catalog: (runtime: PluginRuntime, nodes: [PluginNode])?
    /// Whether the page draws an asset icon, whose image decodes after the tree mounts.
    var drawsAssets = false
}

private struct AtomCapture: App {
    var backend = GtkBackend()

    var body: some Scene {
        let arguments: CaptureArguments = LinuxAtomSnapshots.configuration
        let fixture = arguments.fixture
        let dark = fixture.theme == "dark"
        WindowGroup("Playhouse atom snapshot") {
            PHVStack(alignment: .leading, spacing: 10) {
                if fixture.atom == "Divider" {
                    AtomDivider(common: fixture.common ?? AtomCommon())
                } else if let catalog = arguments.catalog {
                    ForEach(catalog.nodes, id: \.id) { node in
                        PluginNodeView(node: node, events: catalog.runtime)
                    }
                }
            }
            .padding(12)
            .frame(width: Double(fixture.width), height: Double(fixture.height), alignment: .topLeading)
            .background(dark ? PHColor(white: 0.1) : PHColor.white)
            .colorScheme(dark ? .dark : .light)
            .inspect { widget in
                // Asset icons decode off the GTK thread once the tree mounts, so a page that draws
                // one is captured after its images are set rather than while they are still empty.
                precondition(playhouse_capture_widget(
                    widget.widgetPointer, arguments.output, fixture.width, fixture.height, fixture.scale,
                    arguments.drawsAssets ? 1 : 0
                ) != 0)
            }
        }
        .defaultSize(width: Int(fixture.width), height: Int(fixture.height))
    }
}

@main
enum LinuxAtomSnapshots {
    @MainActor fileprivate static var configuration: CaptureArguments!

    @MainActor
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 4 else {
            throw AtomSnapshotError(message: "Usage: playhouse-linux-atom-snapshots <manifest.json> <fixture-id> <plugin-runtime> <output.png>")
        }
        let manifest = try AtomSnapshotInputs.load(path: arguments[0])
        guard let fixture = manifest.fixtures.first(where: { $0.id == arguments[1] }) else {
            throw AtomSnapshotError(message: "The requested snapshot fixture is missing.")
        }
        let catalog: (runtime: PluginRuntime, nodes: [PluginNode])?
        if let page = fixture.page {
            let resources = URL(fileURLWithPath: arguments[2], isDirectory: true)
            let result = try AtomSnapshotInputs.catalogNodes(fixture, pageName: page, resources: resources)
            let unsupported = AtomRegistry.unsupportedTypes(in: result.nodes)
            guard unsupported.isEmpty else {
                throw AtomSnapshotError(message: "Fixture \(fixture.id) includes unsupported GTK atoms: \(unsupported.sorted().joined(separator: ", ")).")
            }
            // Resolve embedded pictures before mounting so the capture records their layout,
            // independent of when the first GTK frame arrives.
            try await prepareEmbeddedImages(in: result.nodes)
            catalog = result
        } else {
            guard fixture.atom == "Divider" else {
                throw AtomSnapshotError(message: "Unsupported Linux snapshot fixture \(fixture.id).")
            }
            catalog = nil
        }
        // The app's GTK text views, so an Editor, Markdown prose or a StepSlider draws as in the app.
        NativeViews.factory = LinuxNativeViews()
        // The app's bundled fonts, so text has the app's metrics.
        PHBundledFonts.install()
        configuration = CaptureArguments(fixture: fixture, output: arguments[3], catalog: catalog,
                                         drawsAssets: catalog.map { drawsAssets($0.nodes) } ?? false)
        AtomCapture.main()
    }

    private static func drawsAssets(_ nodes: [PluginNode]) -> Bool {
        nodes.contains { node in
            ((try? node.resolved.get())?.atom as? IconProps)?.asset != nil || drawsAssets(node.children)
        }
    }

    @MainActor
    private static func prepareEmbeddedImages(in nodes: [PluginNode]) async throws {
        for node in nodes {
            if let props = (try? node.resolved.get())?.atom as? ImageProps,
               let source = props.source, source.scheme == "data" {
                guard await AtomImageLoader.shared.load(source) != nil else {
                    throw AtomSnapshotError(message: "Could not decode the embedded image in node \(node.id).")
                }
            }
            try await prepareEmbeddedImages(in: node.children)
        }
    }
}
