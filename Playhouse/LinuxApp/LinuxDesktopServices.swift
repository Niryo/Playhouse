import CGtkPlayhouse
import Foundation
import PlayhouseCore
import PlayhouseUI

/// The desktop app's platform services: the GTK clipboard, the desktop's handlers for files and
/// URLs, modal GTK alerts and file choosers. Sounds and the scheduler's systemd timer come from
/// Core's Linux services, which the daemon and CLI use on their own.
final class LinuxDesktopServices: PlatformServices {
    private let system = Platform.services

    func copyToClipboard(_ text: String) {
        playhouse_clipboard_set_text(text)
    }

    func copyImageToClipboard(_ png: Data) {
        png.withUnsafeBytes { playhouse_clipboard_set_png($0.baseAddress, gsize($0.count)) }
    }

    func clipboardText() -> String? {
        guard let text = playhouse_clipboard_text() else { return nil }
        defer { g_free(text) }
        return String(cString: text)
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        playhouse_open_uri(url.absoluteString) != 0
    }

    func revealInFileBrowser(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let items = urls.map { "'\($0.absoluteString.replacingOccurrences(of: "'", with: "%27"))'" }.joined(separator: ",")
        let shown = run("/usr/bin/gdbus", ["call", "--session", "--dest", "org.freedesktop.FileManager1",
                                           "--object-path", "/org/freedesktop/FileManager1",
                                           "--method", "org.freedesktop.FileManager1.ShowItems", "[\(items)]", ""])
        if !shown { open(urls[0].deletingLastPathComponent()) }
    }

    @discardableResult
    func open(_ url: URL, withApplicationAt application: URL) -> Bool {
        run(application.path, [url.path], wait: false)
    }

    func applicationURL(bundleIdentifier: String) -> URL? {
        let candidates: [String: [String]] = [
            "com.microsoft.VSCode": ["code"],
            "com.todesktop.230313mzl4w4u92": ["cursor"],
            "dev.zed.Zed": ["zed", "zeditor"],
            "com.apple.Terminal": ["gnome-terminal", "kgx", "x-terminal-emulator"],
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        for name in candidates[bundleIdentifier] ?? [] {
            for directory in path.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            }
        }
        return nil
    }

    func playSystemSound(named name: String, muted: Bool) -> (played: Bool, muted: Bool) {
        system.playSystemSound(named: name, muted: muted)
    }

    func pushCursor(_ cursor: PlatformCursor) {}
    func popCursor() {}
    var keyWindowFrame: CGRect? { nil }
    /// The active window's monitor, which caps how wide the standalone chat may grow.
    var activeScreenVisibleFrame: CGRect? {
        var x: Int32 = 0, y: Int32 = 0, width: Int32 = 0, height: Int32 = 0
        guard playhouse_active_monitor_geometry(&x, &y, &width, &height) != 0 else { return nil }
        return CGRect(x: Int(x), y: Int(y), width: Int(width), height: Int(height))
    }
    var mainScreenVisibleFrame: CGRect? { nil }

    /// SwiftCrossUI raises a GTK window's minimum size only at its next window-level update,
    /// which a view inside it growing its minimum doesn't start, so the window is widened here.
    /// A workaround for the fork's `WindowReference`, which skips same-size invalidations to keep
    /// chat turns fast; once it re-reads the minimum when the content outgrows the window, this can go.
    func growActiveWindow(toMinimumWidth width: CGFloat) {
        playhouse_grow_active_window(Int32(width.rounded(.up)))
    }
    var isPrimaryMouseButtonDown: Bool { playhouse_primary_button_down() != 0 }

    func showErrorAlert(_ error: Error) {
        _ = playhouse_alert(error.localizedDescription, nil, "OK", nil)
    }

    func confirmAlert(title: String, message: String, confirmTitle: String, destructive: Bool) -> Bool {
        let confirmed = playhouse_alert(title, message, "Cancel", confirmTitle) == 1

        Task { @MainActor in
            PlayhouseDiagnostics.interaction("native.confirmation", source: "system_dialog", fields: [
                "confirmed": String(confirmed), "destructive": String(destructive)
            ]) {}
        }
        return confirmed
    }

    @discardableResult
    func chooseFiles(_ request: FileChooserRequest, completion: @escaping ([URL]?) -> Void) -> any FileChooserPanel {
        let panel = LinuxFileChooserPanel(completion: completion)
        let mode: Int32 = request.choosesDirectories && !request.choosesFiles ? 1 : (request.allowsMultipleSelection ? 2 : 0)
        let context = Unmanaged.passRetained(panel).toOpaque()
        playhouse_choose_files(request.title, request.prompt, mode, request.imagesOnly ? 1 : 0, request.startingDirectory?.path, context) { context, paths, count, cancelled in
            let panel = Unmanaged<LinuxFileChooserPanel>.fromOpaque(context!).takeRetainedValue()
            let urls = (0..<Int(count)).compactMap { index in paths?[index].map { URL(fileURLWithPath: String(cString: $0)) } }
            MainActor.assumeIsolated { panel.finish(cancelled != 0 || urls.isEmpty ? nil : urls) }
        }
        return panel
    }

    func isImageFile(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "tif"].contains(url.pathExtension.lowercased())
    }

    func attachmentImage(from data: Data) -> AttachmentImage? {
        // A picture too large to send as it is is decoded at a bounded size and sent as JPEG.
        guard data.count <= Self.attachmentLimit else { return Self.compressedAttachment(data) }
        guard let image = PHPlatformImage(data: data), image.isValid,
              let preview = image.pngData else { return nil }
        let mimeType: String
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { mimeType = "image/png" }
        else if data.starts(with: [0xFF, 0xD8]) { mimeType = "image/jpeg" }
        else if data.starts(with: [0x47, 0x49, 0x46]) { mimeType = "image/gif" }
        else if data.count > 12, data[8..<12].elementsEqual("WEBP".utf8) { mimeType = "image/webp" }
        else { return AttachmentImage(data: preview, mimeType: "image/png", previewData: preview) }
        return AttachmentImage(data: data, mimeType: mimeType, previewData: preview)
    }

    private static let attachmentLimit = 10_000_000

    /// The picture as JPEG, at most 1600 pixels on its longer side, then smaller and at lower
    /// qualities until it fits the limit, as macOS's `encodedImage` shrinks it.
    private static func compressedAttachment(_ data: Data) -> AttachmentImage? {
        func jpeg(maxSide: Int, quality: Int) -> Data? {
            data.withUnsafeBytes { raw -> Data? in
                guard let bytes = playhouse_image_encode_jpeg(raw.baseAddress, gsize(raw.count), Int32(maxSide), Int32(quality)) else { return nil }
                defer { g_bytes_unref(bytes) }
                var length: gsize = 0
                guard let start = g_bytes_get_data(bytes, &length) else { return nil }
                return Data(bytes: start, count: Int(length))
            }
        }
        guard var encoded = jpeg(maxSide: 1600, quality: 80) else { return nil }
        var side = 1600
        search: while encoded.count > attachmentLimit {
            for quality in stride(from: 85, through: 35, by: -10) {
                guard let smaller = jpeg(maxSide: side, quality: quality) else { return nil }
                encoded = smaller
                if encoded.count <= attachmentLimit { break search }
            }
            guard side > 1 else { return nil }
            side = max(1, Int(Double(side) * 0.85))
        }
        guard let preview = PHPlatformImage(data: encoded)?.pngData else { return nil }
        return AttachmentImage(data: encoded, mimeType: "image/jpeg", previewData: preview)
    }

    func activateApp() {
        playhouse_present_active_window()
    }

    func terminateApp() {
        playhouse_quit_application()
    }

    var schedulerAgentStatus: SchedulerAgentStatus { system.schedulerAgentStatus }
    func registerSchedulerAgent() throws { try system.registerSchedulerAgent() }
    func unregisterSchedulerAgent() throws { try system.unregisterSchedulerAgent() }
    func openLoginItemSettings() {}

    @discardableResult
    private func run(_ executable: String, _ arguments: [String], wait: Bool = true) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            guard wait else { return true }
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

/// A GTK file dialog on screen; it reports its choice once.
private final class LinuxFileChooserPanel: FileChooserPanel {
    private var completion: (([URL]?) -> Void)?
    private(set) var isVisible = true

    init(completion: @escaping ([URL]?) -> Void) {
        self.completion = completion
    }

    func finish(_ urls: [URL]?) {
        isVisible = false
        completion?(urls)
        completion = nil
    }

    func bringToFront() {
        playhouse_present_active_window()
    }
}
