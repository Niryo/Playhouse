#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

private struct PHGtkFormRowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the view is a row of a grouped Form section. A labeled control there puts its
    /// label at the row's leading edge and itself at the trailing edge, as macOS's grouped
    /// form style lays out a labeled Toggle or Picker; elsewhere the two sit side by side.
    public var phGtkFormRow: Bool {
        get { self[PHGtkFormRowKey.self] }
        set { self[PHGtkFormRowKey.self] = newValue }
    }
}

/// A grouped Form section as macOS draws it: its title above a rounded, lightly filled group
/// whose children are rows, each inset from the group's sides with a hairline between them.
struct PHGtkFormSection<Content: PHView>: PHView {
    let title: String?
    let content: () -> Content
    @State private var separators = PHGtkFormSeparators()

    var body: some PHView {
        VStack(alignment: .leading, spacing: 9) {
            if let title {
                Text(title).font(.system(size: 13, weight: .bold)).padding(.leading, PHGtkFormRows.inset)
            }
            PHGtkFormRows(separators: separators) { content() }
                .environment(\.phGtkFormRow, true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PHGtkFormSeparatorLines(separators: separators).allowsHitTesting(false))
                .background(RoundedRectangle(cornerRadius: 6).fill(GTKAtomAppearance.color("primary").opacity(0.05)))
        }
    }
}

/// Where a section's hairlines go, set as its rows are placed and read as they are drawn.
@MainActor
final class PHGtkFormSeparators {
    fileprivate var offsets: [Double] = []
    fileprivate weak var area: Gtk.DrawingArea?

    fileprivate func update(_ next: [Double]) {
        guard next != offsets else { return }
        offsets = next
        if let area { gtk_widget_queue_draw(area.widgetPointer) }
    }
}

/// The rows of a grouped Form section: each child a row 10 points in from the group's sides, at
/// least a control's height tall with 8 points above and below, as macOS's grouped form style
/// spaces them. A child that draws nothing (an `if` that's false) takes no row.
struct PHGtkFormRows: PHLayout {
    static let inset: CGFloat = 10
    static let padding: CGFloat = 8
    static let minimumHeight: CGFloat = 21

    let separators: PHGtkFormSeparators

    private func rowProposal(_ width: CGFloat?) -> PHProposedViewSize {
        PHProposedViewSize(width: width.map { max(0, $0 - 2 * Self.inset) }, height: nil)
    }

    func sizeThatFits(proposal: PHProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        var height: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(rowProposal(width))
            guard size.height > 0 else { continue }
            height += max(size.height, Self.minimumHeight) + 2 * Self.padding
            widest = max(widest, size.width)
        }
        return CGSize(width: width ?? widest + 2 * Self.inset, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: PHProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rowProposal = rowProposal(bounds.width)
        var y = bounds.minY
        var lines: [Double] = []
        for subview in subviews {
            let size = subview.sizeThatFits(rowProposal)
            guard size.height > 0 else {
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: .zero)
                continue
            }
            if y > bounds.minY { lines.append(Double(y - bounds.minY)) }
            let content = max(size.height, Self.minimumHeight)
            subview.place(
                at: CGPoint(x: bounds.minX + Self.inset, y: y + Self.padding + (content - size.height) / 2),
                proposal: rowProposal
            )
            y += content + 2 * Self.padding
        }
        separators.update(lines)
    }
}

/// The hairlines between a section's rows, inset as the rows are.
private struct PHGtkFormSeparatorLines: GtkWidgetRepresentable {
    let separators: PHGtkFormSeparators

    func makeGtkWidget(context: Context) -> Gtk.DrawingArea {
        let widget = Gtk.DrawingArea()
        widget.expandHorizontally = true
        widget.expandVertically = true
        return widget
    }

    func updateGtkWidget(_ widget: Gtk.DrawingArea, context: Context) {
        separators.area = widget
        let color = GTKAtomAppearance.color("primary").opacity(0.1).resolve(in: context.environment)
        let separators = separators
        let inset = Double(PHGtkFormRows.inset)
        widget.setDrawFunc { cairo, width, _ in
            let offsets = MainActor.assumeIsolated { separators.offsets }
            guard Double(width) > 2 * inset else { return }
            cairo_set_source_rgba(cairo, Double(color.red), Double(color.green), Double(color.blue), Double(color.opacity))
            for offset in offsets {
                cairo_rectangle(cairo, inset, offset.rounded(.down), Double(width) - 2 * inset, 1)
            }
            cairo_fill(cairo)
        }
        gtk_widget_queue_draw(widget.widgetPointer)
    }
}
#endif
