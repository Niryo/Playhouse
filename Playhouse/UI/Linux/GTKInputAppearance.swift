#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import SwiftCrossUI

/// Style the native input widgets while retaining GTK keyboard and accessibility behavior.
@MainActor
package enum GTKInputAppearance {
    private static var provider: Gtk.CSSProvider?

    package static func apply(_ name: String, dark: Bool, to widget: UnsafeMutablePointer<GtkWidget>) {
        if provider == nil {
            // The backend installs per-widget CSS at application priority.
            let styles = Gtk.CSSProvider(priority: UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER))
            styles.loadCss(from: css)
            provider = styles
        }
        gtk_widget_add_css_class(widget, name)
        if dark {
            gtk_widget_add_css_class(widget, "ph-input-dark")
        } else {
            gtk_widget_remove_css_class(widget, "ph-input-dark")
        }
    }

    private static var tintProviders: [String: Gtk.CSSProvider] = [:]

    /// Draws the control's selected state in `tint` (a prominent button's bezel, an on switch), as
    /// AppKit draws them in the window's tint; nil leaves it untinted. Each tint is a CSS class
    /// whose rules are added the first time a control uses it.
    package static func applyTint(_ tint: SwiftCrossUI.Color.Resolved?, to widget: UnsafeMutablePointer<GtkWidget>) {
        let name = tint.map(tintClass)
        if let classes = gtk_widget_get_css_classes(widget) {
            var index = 0
            while let pointer = classes[index] {
                let existing = String(cString: pointer)
                if existing.hasPrefix("ph-tint-"), existing != name { gtk_widget_remove_css_class(widget, existing) }
                index += 1
            }
            g_strfreev(classes)
        }
        guard let tint, let name else { return }
        if tintProviders[name] == nil {
            let styles = Gtk.CSSProvider(priority: UInt32(GTK_STYLE_PROVIDER_PRIORITY_USER))
            styles.loadCss(from: tintCSS(name, color: hex(tint)))
            tintProviders[name] = styles
        }
        gtk_widget_add_css_class(widget, name)
    }

    private static func channel(_ value: Float) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }

    private static func hex(_ color: SwiftCrossUI.Color.Resolved) -> String {
        String(format: "#%02x%02x%02x", channel(color.red), channel(color.green), channel(color.blue))
    }

    private static func tintClass(_ color: SwiftCrossUI.Color.Resolved) -> String {
        "ph-tint-" + hex(color).dropFirst()
    }

    /// AppKit's tinted states: a prominent bezel darkens while pressed, and a disabled on switch
    /// keeps its tint at half strength.
    private static func tintCSS(_ name: String, color: String) -> String {
        """
        button.ph-input-button.suggested-action.\(name),
        button.ph-input-button.suggested-action.\(name):hover { background: \(color); }
        button.ph-input-button.suggested-action.\(name):active { background: shade(\(color), 0.85); }
        switch.ph-input-switch.\(name):checked { background: \(color); }
        switch.ph-input-switch.\(name):checked:disabled { background: alpha(\(color), 0.5); }
        """
    }

    private static let css = """
        button.ph-input-button {
            border: none; border-radius: 6px; box-shadow: none; background: #e9e9e9;
        }
        button.ph-input-button.ph-input-dark { background: #2c2c2c; }
        button.ph-input-button.ph-input-large { border-radius: 14px; }
        button.ph-input-button:hover { background: #dedede; }
        button.ph-input-button.ph-input-dark:hover { background: #383838; }
        button.ph-input-button:active { background: #cecece; }
        button.ph-input-button.ph-input-dark:active { background: #484848; }
        button.ph-input-button:disabled { opacity: 0.5; }
        /* AppKit's keyboard focus ring: three points of the system accent at about half strength
           (measured on the Settings pop-up), not GNOME's blue. */
        .ph-input-button:focus-visible, .ph-input-menu > button:focus-visible,
        switch.ph-input-switch:focus-visible { outline: 3px solid alpha(#007aff, 0.55); outline-offset: 0; }
        .ph-input-button.ph-input-dark:focus-visible, .ph-input-menu.ph-input-dark > button:focus-visible,
        switch.ph-input-switch.ph-input-dark:focus-visible { outline-color: #22729f; }

        entry.ph-input-entry, textview.ph-multiline-input {
            min-height: 0; padding: 3px 5px; border-radius: 6px;
            border: 1px solid #e4e4e4; background: #fdfdfd; box-shadow: none;
        }
        entry.ph-input-entry.ph-input-dark, textview.ph-multiline-input.ph-input-dark {
            border-color: #323232; background: #1e1e1e;
        }
        entry.ph-input-entry.ph-input-dark.ph-input-date { background: #2e2e2e; }
        entry.ph-input-entry.ph-input-small { padding-top: 1px; padding-bottom: 1px; }
        entry.ph-input-entry.ph-input-large { padding-top: 5px; padding-bottom: 5px; }
        entry.ph-input-entry:focus-within, textview.ph-multiline-input:focus-within {
            border-color: alpha(#007aff, 0.55); box-shadow: 0 0 0 2px alpha(#007aff, 0.55);
        }
        entry.ph-input-entry.ph-input-plain, textview.ph-multiline-input.ph-input-plain {
            padding: 0; border: none; background: none; box-shadow: none; outline: none;
        }
        textview.ph-multiline-input text, textview.ph-editor text, textview.ph-editor {
            background: transparent;
        }
        textview.ph-editor { color: #202020; }
        textview.ph-editor.ph-input-dark { color: #ededed; }

        switch.ph-input-switch {
            min-width: 54px; min-height: 24px; padding: 0; border: none;
            border-radius: 999px; background: #e2e2e2; box-shadow: none;
        }
        switch.ph-input-switch:checked { background: #d7d7d7; }
        switch.ph-input-switch:disabled { background: #efefef; opacity: 1; }
        switch.ph-input-switch.ph-input-dark { background: #333; }
        switch.ph-input-switch.ph-input-dark:checked { background: #3d3d3d; }
        switch.ph-input-switch.ph-input-dark:disabled { background: #252525; }
        switch.ph-input-switch:hover { box-shadow: inset 0 0 0 1px alpha(currentColor, 0.12); }
        switch.ph-input-switch slider {
            min-width: 23px; min-height: 20px; margin: 2px; border: none; border-radius: 999px;
            background: white; box-shadow: 0 0 1px alpha(black, 0.15);
        }
        switch.ph-input-switch.ph-input-dark slider { background: #e3e3e3; }
        switch.ph-input-switch image { opacity: 0; min-width: 0; min-height: 0; -gtk-icon-size: 1px; }
        switch.ph-input-switch.ph-input-small { min-width: 44px; min-height: 20px; }
        switch.ph-input-switch.ph-input-small slider { min-width: 19px; min-height: 16px; }
        switch.ph-input-switch.ph-input-mini { min-width: 36px; min-height: 16px; }
        switch.ph-input-switch.ph-input-mini slider { min-width: 16px; min-height: 14px; margin: 1px; }

        .ph-input-menu > button {
            min-height: 24px; min-width: 0; padding: 0 4px;
            color: #262626; border: none; box-shadow: none; border-radius: 5px;
        }
        .ph-input-menu.ph-input-dark > button { color: #ededed; }
        .ph-input-menu.ph-input-bordered > button { min-width: 68px; padding: 0 12px; background: #e9e9e9; }
        .ph-input-menu.ph-input-dark.ph-input-bordered > button { background: #2c2c2c; }
        .ph-input-menu.ph-input-bordered > button:hover { background: #dedede; }
        .ph-input-menu.ph-input-dark.ph-input-bordered > button:hover { background: #383838; }
        """
}
#endif
