import AppKit
import AVKit
import PDFKit
import WebKit
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseViews
import PlayhouseUI
import SwiftUI

/// The native views on macOS: AppKit text views (`MacTextNativeViews`), SwiftTerm's terminal,
/// Monaco in a web view, and the updater's Settings section. Installed as `NativeViews.factory` at launch.
@MainActor
struct MacNativeViews: MacTextNativeViews {
    func makeTerminalSession() -> any NativeTerminalSession {
        TaskTerminalSession()
    }

    func terminalPanel(_ panel: PHNativeTerminalPanel) -> AnyView {
        guard let session = panel.session as? TaskTerminalSession else { return AnyView(EmptyView()) }
        let workspaceManager = panel.workspaceManager
        return AnyView(TaskTerminalPanel(
            session: session,
            onRestart: { session.restart(workspaceManager: workspaceManager) },
            onRestartPane: { session.restart($0, workspaceManager: workspaceManager) },
            onClose: panel.onClose
        ))
    }

    func artifactPreview(_ preview: PHNativeArtifactPreview) -> AnyView {
        AnyView(MacArtifactPreview(preview: preview))
    }

    func diffEditor(_ editor: PHNativeDiffEditor) -> AnyView {
        AnyView(MonacoDiffEditor(
            diff: editor.diff, theme: editor.theme, isReady: editor.$isReady, loadError: editor.$loadError,
            diffChangeCount: editor.$diffChangeCount, presentation: editor.$presentation
        ))
    }

    func resetDiffEditor() {
        MonacoDiffWebViewHost.shared.reset()
    }

    func settingsSection() -> AnyView {
        AnyView(UpdateSettingsSection())
    }
}

extension TaskTerminalSession: NativeTerminalSession {}

private struct MacArtifactPreview: View {
    let preview: PHNativeArtifactPreview
    @State private var html: String?
    @State private var failed = false

    var body: some View {
        Group {
            switch preview.format {
            case .pdf:
                MacArtifactPDFPreview(url: preview.url)
            case .html:
                if let html {
                    MacArtifactHTML(document: html)
                } else if failed {
                    Text("Preview unavailable")
                } else {
                    ProgressView()
                }
            case .mp4:
                MacArtifactVideo(url: preview.url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("artifact-preview-\(preview.format.rawValue)")
        .task(id: preview.url) {
            guard preview.format == .html else { return }
            let url = preview.url
            let document = try? await PlayhouseBackgroundOperation.run { try ArtifactHTMLPreview.document(at: url) }
            guard !Task.isCancelled else { return }
            html = document
            failed = document == nil
        }
    }
}

private struct MacArtifactPDFPreview: View {
    let url: URL
    @State private var pdf: PDFDocument?
    @State private var failed = false

    // The loader creates and opens its own document, then hands sole ownership to the UI.
    private struct LoadedDocument: @unchecked Sendable {
        let document: PDFDocument?
    }

    var body: some View {
        Group {
            if let pdf {
                MacArtifactPDF(document: pdf)
            } else if failed {
                Text("Preview unavailable")
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            let loaded = try? await PlayhouseBackgroundOperation.run {
                let document = PDFDocument(url: url)
                return LoadedDocument(document: (document?.pageCount ?? 0) > 0 ? document : nil)
            }
            guard !Task.isCancelled else { return }
            pdf = loaded?.document
            failed = pdf == nil
        }
    }
}

private struct MacArtifactPDF: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}

private struct MacArtifactVideo: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

private struct MacArtifactHTML: NSViewRepresentable {
    let document: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var allowsInitialLoad = true

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let allowed = allowsInitialLoad && navigationAction.targetFrame?.isMainFrame == true
                && navigationAction.request.url?.absoluteString == "about:blank"
            allowsInitialLoad = false
            decisionHandler(allowed ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.loadHTMLString(document, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
