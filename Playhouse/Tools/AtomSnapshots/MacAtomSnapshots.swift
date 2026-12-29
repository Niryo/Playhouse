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
        // Before anything else creates the shared application as a plain NSApplication.
        _ = ActiveSnapshotApplication.shared
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 3 else {
            throw AtomSnapshotError(message: "Usage: playhouse-atom-snapshots <manifest.json> <PluginRuntime resources> <output directory>")
        }

        let resources = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let fixtures = try AtomSnapshotInputs.load(path: arguments[0]).fixtures
        NativeViews.factory = SnapshotNativeViews()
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
            atom = try catalogContent(page, fixture: fixture, resources: resources)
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
        let application = ActiveSnapshotApplication.shared
        // A regular app: AppKit draws an accessory app's switches and segmented controls inactive.
        application.setActivationPolicy(.regular)
        let size = CGSize(width: Int(fixture.width), height: Int(fixture.height))
        let frame = CGRect(origin: .zero, size: size)
        let window = KeySnapshotWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        if fixture.scaledArtwork == true { window.artworkScale = CGFloat(fixture.scale) }
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: content.environment(\.controlActiveState, .key))
        hosting.frame = frame
        window.contentView = hosting
        window.appearance = NSAppearance(named: fixture.theme == "dark" ? .darkAqua : .aqua)
        // The app's controls draw as in its active key window: an inactive window draws a
        // prominent button, an on switch and a selected segment gray instead of in the accent
        // color. The switch and segmented control also need the window made key and the app's
        // activation asked for, though under `tart exec` it never becomes active. No control has
        // the keyboard, as in a window nobody has clicked into yet.
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        defer { window.close() }
        let deadline = Date().addingTimeInterval(3)
        while !NSRunningApplication.current.isActive, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // Let work the atoms start on appearing finish first: an Image's picture loads asynchronously.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        hosting.layoutSubtreeIfNeeded()
        // A stopped indicator rests on the first frame of its animation, so every capture holds the
        // same phase, the one Electron's Spinner shows with its animation disabled.
        for indicator in progressIndicators(in: hosting) { indicator.stopAnimation(nil) }
        window.displayIfNeeded()
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(fixture.width * fixture.scale), pixelsHigh: Int(fixture.height * fixture.scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        bitmap.size = size
        // Drawing a view into a bitmap offsets its layers' shadows in the bitmap's own direction,
        // whichever way up the view is: upright, a card's shadow rises above it while its window
        // casts it below. So a fixture with offset shadows is drawn upside down and turned over.
        // The others stay upright, as AppKit's text views rasterize differently upside down.
        guard fixture.offsetShadows == true else {
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            return bitmap.cgImage
        }
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        context.cgContext.translateBy(x: 0, y: size.height)
        context.cgContext.scaleBy(x: 1, y: -1)
        hosting.displayIgnoringOpacity(hosting.bounds, in: context)
        context.flushGraphics()
        guard turnOver(bitmap) else { return nil }
        return bitmap.cgImage
    }

    @MainActor
    private static func progressIndicators(in view: NSView) -> [NSProgressIndicator] {
        if let indicator = view as? NSProgressIndicator { return [indicator] }
        return view.subviews.flatMap(progressIndicators)
    }

    /// Reverses the order of a bitmap's rows.
    private static func turnOver(_ bitmap: NSBitmapImageRep) -> Bool {
        guard let pixels = bitmap.bitmapData else { return false }
        let row = bitmap.bytesPerRow
        for upper in 0..<(bitmap.pixelsHigh / 2) {
            let lower = bitmap.pixelsHigh - 1 - upper
            for byte in 0..<row {
                let kept = pixels[upper * row + byte]
                pixels[upper * row + byte] = pixels[lower * row + byte]
                pixels[lower * row + byte] = kept
            }
        }
        return true
    }

    @MainActor
    private static func catalogContent(_ pageName: String, fixture: AtomSnapshotInputs.Fixture, resources: URL) throws -> AnyView {
        let (runtime, nodes) = try AtomSnapshotInputs.catalogNodes(fixture, pageName: pageName, resources: resources)
        return AnyView(VStack(alignment: .leading, spacing: 10) {
            ForEach(nodes) { node in
                PluginNodeView(node: node, events: runtime)
            }
        })
    }
}

/// The app, always active: AppKit draws a control inactive while its app isn't, even in a key
/// window. The first `shared` call creates this class.
private final class ActiveSnapshotApplication: NSApplication {
    override var isActive: Bool { true }
}

/// A window that draws as the active app's key window. The tool runs outside the login session
/// (`tart exec`), where it can't become the active app, so the window reports itself key, main
/// and active to the checks AppKit's and SwiftUI's controls make when they draw.
private final class KeySnapshotWindow: NSWindow {
    /// AppKit picks bitmap artwork (a progress indicator's frames) by its window's scale, and the VM's
    /// display has one pixel per point whatever the fixture asks for. Nil keeps the display's scale.
    var artworkScale: CGFloat?
    override var backingScaleFactor: CGFloat { artworkScale ?? super.backingScaleFactor }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    // AppKit's own checks of whether a window draws its controls active.
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc func _hasActiveControls() -> Bool { true }
    @objc func _hasKeyAppearance() -> Bool { true }
    @objc func _hasMainAppearance() -> Bool { true }
}

/// The app's AppKit text views, so an Editor, Markdown prose or a StepSlider draws as in the app.
/// The terminal, artifact preview, diff and Settings section are not atoms and draw nothing here.
@MainActor
private struct SnapshotNativeViews: MacTextNativeViews {
    func makeTerminalSession() -> any NativeTerminalSession { NoTerminalSession() }
    func terminalPanel(_ panel: PHNativeTerminalPanel) -> AnyView { AnyView(EmptyView()) }
    func artifactPreview(_ preview: PHNativeArtifactPreview) -> AnyView { AnyView(EmptyView()) }
    func diffEditor(_ editor: PHNativeDiffEditor) -> AnyView { AnyView(EmptyView()) }
    func resetDiffEditor() {}
    func settingsSection() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
private final class NoTerminalSession: NativeTerminalSession {
    func startIfNeeded(taskID: UUID, workspaceManager: WorkspaceManager) {}
    func terminate() {}
}
