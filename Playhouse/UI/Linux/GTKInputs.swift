#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

/// A horizontal GTK scale with one step per option, reporting the chosen step.
package struct PHGtkStepSlider: GtkWidgetRepresentable {
    private let count: Int
    private let index: Int
    private let common: AtomCommon
    private let onChange: (Int) -> Void

    package init(count: Int, index: Int, common: AtomCommon, onChange: @escaping (Int) -> Void) {
        self.count = count
        self.index = index
        self.common = common
        self.onChange = onChange
    }

    package func makeGtkWidget(context: Context) -> Gtk.Scale {
        let scale = Gtk.Scale(range: GTK_ORIENTATION_HORIZONTAL, min: 0, max: 1, step: 1)
        scale.drawValue = false
        scale.roundDigits = 0
        Self.installStyle()
        gtk_widget_add_css_class(scale.widgetPointer, "playhouse-step-slider")
        return scale
    }

    /// As macOS's effort slider: an opaque white knob over a 6-point accent track, with no focus
    /// ring, in a control only a little taller than the knob.
    private static var styleInstalled = false
    private static func installStyle() {
        guard !styleInstalled else { return }
        styleInstalled = true
        playhouse_gtk_add_app_css("""
            scale.playhouse-step-slider { padding: 7px 12px; outline: none; }
            scale.playhouse-step-slider trough { min-height: 6px; outline: none; }
            scale.playhouse-step-slider slider {
                min-width: 20px; min-height: 20px; margin: -7px;
                background-color: #ffffff; background-image: none; outline: none;
                box-shadow: 0 1px 2px rgba(0, 0, 0, 0.35);
            }
            """)
    }

    package func updateGtkWidget(_ scale: Gtk.Scale, context: Context) {
        scale.valueChanged = nil
        scale.maximum = Double(max(count - 1, 1))
        if Int(scale.value.rounded()) != index { scale.value = Double(index) }
        gtk_widget_set_sensitive(scale.widgetPointer, count > 1 ? 1 : 0)
        applyGTKAccessibility(common, to: scale)
        if let value = common.value {
            gtk_accessible_update_property_value_text(OpaquePointer(scale.widgetPointer), value)
        }
        playhouse_set_tooltip_text(scale.widgetPointer, common.help)
        let report = onChange
        scale.valueChanged = { range in
            let step = Int(range.value.rounded())
            if abs(range.value - Double(step)) > 0.001 { range.value = Double(step) }
            report(step)
        }
    }

    /// Takes the width offered, as SwiftUI's `Slider` does: GTK's natural width for a scale is
    /// only its knob, so the track would otherwise never show.
    package func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Scale, context: Context) -> ViewSize {
        let natural = Double(playhouse_widget_natural_width(gtkWidget.widgetPointer))
        let width = proposal.width.flatMap { $0.isFinite ? max($0, natural) : nil } ?? natural
        let height = Double(playhouse_widget_height_for_width(gtkWidget.widgetPointer, Int32(max(1, width.rounded(.up)))))
        return ViewSize(width, height)
    }
}

/// An empty strip whose drags report their offset along one axis, with the resize cursor over it.
package struct PHGtkDragStrip: GtkWidgetRepresentable {
    private let vertical: Bool
    private let onDrag: (Double) -> Void
    private let onDragEnd: () -> Void

    package init(vertical: Bool, onDrag: @escaping (Double) -> Void, onDragEnd: @escaping () -> Void) {
        self.vertical = vertical
        self.onDrag = onDrag
        self.onDragEnd = onDragEnd
    }

    package func makeGtkWidget(context: Context) -> DragStripWidget {
        let widget = DragStripWidget()
        let box = Unmanaged.passRetained(widget.handlers).toOpaque()
        playhouse_gtk_add_drag(widget.widgetPointer, box, { context, x, y in
            let handlers = Unmanaged<DragStripHandlers>.fromOpaque(context!).takeUnretainedValue()
            handlers.onDrag(handlers.vertical ? y : x)
        }, { context in
            Unmanaged<DragStripHandlers>.fromOpaque(context!).takeUnretainedValue().onDragEnd()
        }, { context in
            Unmanaged<DragStripHandlers>.fromOpaque(context!).release()
        })
        return widget
    }

    package func updateGtkWidget(_ widget: DragStripWidget, context: Context) {
        widget.handlers.vertical = vertical
        widget.handlers.onDrag = onDrag
        widget.handlers.onDragEnd = onDragEnd
        gtk_widget_set_cursor_from_name(widget.widgetPointer, vertical ? "row-resize" : "col-resize")
    }

    /// Takes all the room offered: a drawing area asks for none, so a strip framed only on its
    /// thickness (a resize handle laid over a border) would otherwise be drawn, and grabbed, at 0×0.
    package func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: DragStripWidget, context: Context) -> ViewSize {
        func finite(_ value: Double?) -> Double { value.flatMap { $0.isFinite ? $0 : nil } ?? 1 }
        return ViewSize(finite(proposal.width), finite(proposal.height))
    }
}

package final class DragStripHandlers {
    var vertical = false
    var onDrag: (Double) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
}

package final class DragStripWidget: Gtk.Widget {
    let handlers = DragStripHandlers()

    convenience init() {
        self.init(gtk_drawing_area_new())
    }
}
#endif
