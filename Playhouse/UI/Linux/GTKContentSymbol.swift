#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import SwiftCrossUI

/// Small symbolic drawings for UI concepts whose GTK theme glyphs have a different meaning or silhouette.
enum GTKContentSymbol {
    case hammer, clock, checkmark, checkmarkCircle, chart, sparkle, profile, eye, code, documentCopy

    init?(_ name: PHIcon) {
        switch name {
        case .hammer: self = .hammer
        case .clock: self = .clock
        case .checkmark: self = .checkmark
        case .checkmarkCircle: self = .checkmarkCircle
        case .chartBar: self = .chart
        case .sparkle: self = .sparkle
        case .personCropCircle: self = .profile
        case .eye: self = .eye
        case .chevronLeftForwardslashChevronRight: self = .code
        case .docOnDoc: self = .documentCopy
        default: return nil
        }
    }

    @MainActor
    func view(pixels: Double, color: SwiftCrossUI.Color) -> some PHView {
        let aspect: Double = switch self {
        case .hammer, .chart: 1.25
        case .code: 1.4
        case .eye: 1.3
        case .checkmark: 0.95
        case .clock, .checkmarkCircle, .sparkle, .profile, .documentCopy: 1
        }
        let height = self == .hammer ? pixels + 3 : pixels
        return Drawing(symbol: self, color: color, size: ViewSize((pixels * aspect).rounded(), height))
    }

    private func draw(_ cairo: OpaquePointer) {
        cairo_set_line_width(cairo, 1.5)
        cairo_set_line_cap(cairo, CAIRO_LINE_CAP_ROUND)
        cairo_set_line_join(cairo, CAIRO_LINE_JOIN_ROUND)
        switch self {
        case .hammer:
            cairo_set_line_width(cairo, 1.15)
            cairo_move_to(cairo, 1, 13)
            cairo_line_to(cairo, 7.3, 6.7)
            cairo_line_to(cairo, 6.1, 5.5)
            cairo_line_to(cairo, 8.8, 2.8)
            cairo_curve_to(cairo, 11, 2.7, 12, 3.7, 15, 7)
            cairo_line_to(cairo, 13.3, 8.7)
            cairo_line_to(cairo, 10.3, 5.8)
            cairo_line_to(cairo, 2.9, 14.8)
            cairo_close_path(cairo)
        case .checkmark:
            cairo_set_line_width(cairo, 2.6)
            cairo_move_to(cairo, 2, 8.5)
            cairo_line_to(cairo, 6, 12.5)
            cairo_line_to(cairo, 14, 3.5)
        case .clock, .checkmarkCircle:
            cairo_arc(cairo, 8, 8, 7, 0, 2 * .pi)
            cairo_new_sub_path(cairo)
            if self == .clock {
                cairo_move_to(cairo, 8, 4)
                cairo_line_to(cairo, 8, 8)
                cairo_line_to(cairo, 5.8, 10)
            } else {
                cairo_move_to(cairo, 4.5, 8)
                cairo_line_to(cairo, 7, 10.5)
                cairo_line_to(cairo, 11.5, 5.5)
            }
        case .chart:
            cairo_set_line_width(cairo, 1)
            for (index, height) in [7.0, 10.0, 13.0].enumerated() {
                cairo_rectangle(cairo, 0.8 + Double(index) * 5.1, 14.5 - height, 3.4, height)
            }
        case .sparkle:
            cairo_move_to(cairo, 8, 0)
            cairo_curve_to(cairo, 9.5, 6.3, 9.7, 6.5, 16, 8)
            cairo_curve_to(cairo, 9.7, 9.5, 9.5, 9.7, 8, 16)
            cairo_curve_to(cairo, 6.5, 9.7, 6.3, 9.5, 0, 8)
            cairo_curve_to(cairo, 6.3, 6.5, 6.5, 6.3, 8, 0)
            cairo_fill(cairo)
        case .profile:
            cairo_arc(cairo, 8, 8, 7, 0, 2 * .pi)
            cairo_stroke(cairo)
            cairo_arc(cairo, 8, 8, 7, 0, 2 * .pi)
            cairo_clip(cairo)
            cairo_arc(cairo, 8, 6.2, 2.5, 0, 2 * .pi)
            cairo_fill(cairo)
            cairo_arc(cairo, 8, 16, 5.6, 0, 2 * .pi)
            cairo_fill(cairo)
        case .eye:
            cairo_set_line_width(cairo, 1.15)
            cairo_move_to(cairo, 0.8, 8)
            cairo_curve_to(cairo, 4, 0.5, 12, 0.5, 15.2, 8)
            cairo_curve_to(cairo, 12, 15.5, 4, 15.5, 0.8, 8)
            cairo_close_path(cairo)
            cairo_new_sub_path(cairo)
            cairo_arc(cairo, 8, 8, 3.1, 0, 2 * .pi)
        case .code:
            cairo_set_line_width(cairo, 1.75)
            cairo_move_to(cairo, 5, 4.1)
            cairo_line_to(cairo, 1.2, 8)
            cairo_line_to(cairo, 5, 11.9)
            cairo_move_to(cairo, 9.5, 2.3)
            cairo_line_to(cairo, 6.5, 13.7)
            cairo_move_to(cairo, 11, 4.1)
            cairo_line_to(cairo, 14.8, 8)
            cairo_line_to(cairo, 11, 11.9)
        case .documentCopy:
            cairo_set_line_width(cairo, 1.25)
            // Back sheet, visible above and to the right of the front sheet.
            cairo_move_to(cairo, 5.3, 4)
            cairo_line_to(cairo, 5.3, 1)
            cairo_line_to(cairo, 10.7, 1)
            cairo_line_to(cairo, 14.7, 5)
            cairo_line_to(cairo, 14.7, 11.8)
            cairo_line_to(cairo, 11.3, 11.8)
            cairo_move_to(cairo, 10.7, 1)
            cairo_line_to(cairo, 10.7, 5)
            cairo_line_to(cairo, 14.7, 5)
            // Front sheet and its folded corner.
            cairo_move_to(cairo, 1.3, 4)
            cairo_line_to(cairo, 7, 4)
            cairo_line_to(cairo, 11.3, 8.3)
            cairo_line_to(cairo, 11.3, 15)
            cairo_line_to(cairo, 1.3, 15)
            cairo_close_path(cairo)
            cairo_move_to(cairo, 7, 4)
            cairo_line_to(cairo, 7, 8.3)
            cairo_line_to(cairo, 11.3, 8.3)
        }
        cairo_stroke(cairo)
    }

    private struct Drawing: GtkWidgetRepresentable {
        let symbol: GTKContentSymbol
        let color: SwiftCrossUI.Color
        let size: ViewSize

        func makeGtkWidget(context: Context) -> Gtk.DrawingArea {
            let widget = Gtk.DrawingArea()
            widget.expandHorizontally = true
            widget.expandVertically = true
            return widget
        }

        func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.DrawingArea, context: Context) -> ViewSize {
            size
        }

        func updateGtkWidget(_ widget: Gtk.DrawingArea, context: Context) {
            let rgba = color.resolve(in: context.environment)
            widget.setDrawFunc { cairo, width, height in
                cairo_scale(cairo, Double(width) / 16, Double(height) / 16)
                cairo_set_source_rgba(cairo, Double(rgba.red), Double(rgba.green), Double(rgba.blue), Double(rgba.opacity))
                symbol.draw(cairo)
            }
            gtk_widget_queue_draw(widget.widgetPointer)
        }
    }
}
#endif
