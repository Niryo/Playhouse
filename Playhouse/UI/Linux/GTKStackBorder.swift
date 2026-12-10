#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import SwiftCrossUI

/// Draws the border inside the Stack bounds, like SwiftUI's strokeBorder.
struct GTKStackBorder: GtkWidgetRepresentable {
    let color: SwiftCrossUI.Color
    let lineWidth: Double
    let cornerRadius: Double
    let dash: [Double]

    func makeGtkWidget(context: Context) -> Gtk.DrawingArea {
        let widget = Gtk.DrawingArea()
        widget.expandHorizontally = true
        widget.expandVertically = true
        gtk_widget_set_can_target(widget.widgetPointer, 0)
        return widget
    }

    func updateGtkWidget(_ widget: Gtk.DrawingArea, context: Context) {
        let stroke = color.resolve(in: context.environment)
        let lineWidth = self.lineWidth
        let cornerRadius = self.cornerRadius
        let dash = self.dash
        widget.setDrawFunc { cairo, width, height in
            let lineWidth = min(lineWidth, Double(min(width, height)) / 2)
            let inset = lineWidth / 2
            let x = Double(width) - inset
            let y = Double(height) - inset
            guard min(x, y) > inset else { return }
            let radius = max(0, min(cornerRadius - inset, (x - inset) / 2, (y - inset) / 2))
            if radius == 0 {
                cairo_rectangle(cairo, inset, inset, x - inset, y - inset)
            } else {
                let rightAngle = Double.pi / 2
                cairo_arc(cairo, x - radius, inset + radius, radius, -rightAngle, 0)
                cairo_arc(cairo, x - radius, y - radius, radius, 0, rightAngle)
                cairo_arc(cairo, inset + radius, y - radius, radius, rightAngle, Double.pi)
                cairo_arc(cairo, inset + radius, inset + radius, radius, Double.pi, 3 * rightAngle)
                cairo_close_path(cairo)
            }
            cairo_set_source_rgba(cairo, Double(stroke.red), Double(stroke.green), Double(stroke.blue), Double(stroke.opacity))
            cairo_set_line_width(cairo, lineWidth)
            dash.withUnsafeBufferPointer { cairo_set_dash(cairo, $0.baseAddress, Int32($0.count), 0) }
            cairo_stroke(cairo)
        }
        gtk_widget_queue_draw(widget.widgetPointer)
    }
}
#endif
