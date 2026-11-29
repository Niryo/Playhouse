import AppKit
import AtomSnapshotInputs
import Foundation
import PlayhouseAtoms
import PlayhouseCore
import SwiftUI

@main
enum MacAtomSnapshots {
    @MainActor
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 3 else {
            throw AtomSnapshotError(message: "Usage: playhouse-atom-snapshots <manifest.json> <PluginRuntime resources> <output directory>")
        }

        let resources = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let fixtures = try AtomSnapshotInputs.load(path: arguments[0]).fixtures
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for fixture in fixtures {
            try capture(fixture, resources: resources, output: output)
        }
        let platform = ProcessInfo.processInfo
        let renderers = Set(fixtures.map { $0.hosted == true ? "AppKit NSHostingView" : "SwiftUI ImageRenderer" })
        let environment = ["platform": platform.operatingSystemVersionString, "renderer": renderers.sorted().joined(separator: ", ")]
        try JSONEncoder().encode(environment).write(to: output.appendingPathComponent("environment.json"), options: .atomic)
    }

    @MainActor
    private static func capture(_ fixture: AtomSnapshotInputs.Fixture, resources: URL, output: URL) throws {
        let atom: AnyView
        if fixture.atom == "Divider" {
            atom = AnyView(AtomDivider(common: fixture.common ?? AtomCommon()))
        } else if let page = fixture.page {
            atom = try catalogContent(page, nodeIDs: fixture.nodeIDs, resources: resources)
        } else {
            throw AtomSnapshotError(message: "Unsupported atom in fixture \(fixture.id).")
        }
        let dark = fixture.theme == "dark"
        let content = VStack(alignment: .leading, spacing: 10) {
            atom
        }
        .padding(12)
        .frame(width: CGFloat(fixture.width), height: CGFloat(fixture.height), alignment: .topLeading)
        .background(dark ? Color(white: 0.1) : Color.white)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.displayScale, CGFloat(fixture.scale))
        let image: CGImage?
        if fixture.hosted == true {
            image = hostedImage(content, fixture: fixture)
        } else {
            let renderer = ImageRenderer(content: content)
            renderer.scale = CGFloat(fixture.scale)
            renderer.isOpaque = true
            image = renderer.cgImage
        }
        guard let image,
              image.width == Int(fixture.width * fixture.scale), image.height == Int(fixture.height * fixture.scale),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw AtomSnapshotError(message: "Could not capture \(fixture.id) at the requested size.")
        }
        try png.write(to: output.appendingPathComponent(fixture.id + ".png"), options: .atomic)
    }

    @MainActor
    private static func hostedImage<Content: View>(_ content: Content, fixture: AtomSnapshotInputs.Fixture) -> CGImage? {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let size = CGSize(width: Int(fixture.width), height: Int(fixture.height))
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: content)
        hosting.frame = frame
        window.contentView = hosting
        window.appearance = NSAppearance(named: fixture.theme == "dark" ? .darkAqua : .aqua)
        window.orderBack(nil)
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(fixture.width * fixture.scale), pixelsHigh: Int(fixture.height * fixture.scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap.cgImage
    }

    @MainActor
    private static func catalogContent(_ pageName: String, nodeIDs: [String]?, resources: URL) throws -> AnyView {
        let (runtime, nodes) = try AtomSnapshotInputs.catalogNodes(pageName: pageName, nodeIDs: nodeIDs, resources: resources)
        return AnyView(VStack(alignment: .leading, spacing: 10) {
            ForEach(nodes) { node in
                PluginNodeView(node: node, events: runtime)
            }
        })
    }
}
