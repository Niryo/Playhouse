#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

/// GTK has no backdrop sampling for a Stack, so tint the surface and let GTK draw its shadow.
struct GTKStackMaterial: GtkWidgetRepresentable {
    let props: StackProps

    func makeGtkWidget(context: Context) -> Surface {
        let widget = Surface()
        widget.installStyleProvider()
        widget.expandHorizontally = true
        widget.expandVertically = true
        gtk_widget_set_can_target(widget.widgetPointer, 0)
        return widget
    }

    func updateGtkWidget(_ widget: Surface, context: Context) {
        let tints: (light: String, dark: String)
        switch props.material {
        case "regular": tints = ("rgba(0,0,0,0.055)", "rgba(255,255,255,0.045)")
        case "ultraThin": tints = ("rgba(0,0,0,0.025)", "rgba(255,255,255,0.025)")
        case "bar": tints = ("rgba(0,0,0,0.075)", "rgba(255,255,255,0.065)")
        default: tints = ("transparent", "transparent")
        }
        let radius = props.capsule == true ? "100000px" : "\(max(0, props.cornerRadius ?? 0))px"
        let shadow = props.shadow.map { radius in
            "\(props.shadowX ?? 0)px \(props.shadowY ?? 0)px \(max(0, radius))px rgba(0,0,0,\(props.shadowOpacity ?? 0.33))"
        } ?? "none"
        let background = context.environment.colorScheme == .dark ? tints.dark : tints.light
        widget.setShadowOverflow(props.shadow != nil)
        widget.applyCSS("* { border-radius: \(radius); background-color: \(background); box-shadow: \(shadow); }")
    }

    final class Surface: Gtk.DrawingArea {
        private let provider = gtk_css_provider_new()!
        private var appliedCSS: String?
        private var shadowMapHandler: gulong?

        func installStyleProvider() {
            gtk_style_context_add_provider(gtk_widget_get_style_context(widgetPointer),
                                           OpaquePointer(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
        }

        deinit {
            g_object_unref(provider)
        }

        func setShadowOverflow(_ enabled: Bool) {
            if enabled {
                if shadowMapHandler == nil {
                    shadowMapHandler = playhouse_gtk_track_stack_shadow(widgetPointer)
                }
                playhouse_gtk_allow_stack_shadow(widgetPointer)
            } else if let shadowMapHandler {
                g_signal_handler_disconnect(widgetPointer, shadowMapHandler)
                self.shadowMapHandler = nil
            }
        }

        func applyCSS(_ css: String) {
            guard appliedCSS != css else { return }
            appliedCSS = css
            gtk_css_provider_load_from_string(provider, css)
        }
    }
}
#endif
