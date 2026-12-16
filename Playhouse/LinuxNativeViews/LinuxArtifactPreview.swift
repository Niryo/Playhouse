import CGtkPlayhouse
import CPopplerArtifact
import CWebKitArtifact
import Foundation
import Gtk
import GtkBackend
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI
@_spi(Backends) import SwiftCrossUI

struct LinuxArtifactPreview: PHView {
    let preview: PHNativeArtifactPreview
    @PHState private var html: String?
    @PHState private var failed = false

    var body: some PHView {
        PHGroup {
            if preview.format != .html || html != nil {
                LinuxArtifactWidget(format: preview.format, url: preview.url, html: html)
            } else if failed {
                PHText("Preview unavailable")
            } else {
                AtomSpinner()
            }
        }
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

private struct LinuxArtifactWidget: GtkWidgetRepresentable {
    let format: ConversationArtifactFormat
    let url: URL
    let html: String?

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        switch format {
        case .pdf:
            Gtk.Widget(ph_artifact_pdf_view(url.absoluteString))
        case .html:
            Gtk.Widget(ph_artifact_html_view(html ?? ""))
        case .mp4:
            Gtk.Widget(gtk_video_new_for_filename(url.path))
        }
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        ViewSize(proposal.width ?? 380, proposal.height ?? 300)
    }
}
