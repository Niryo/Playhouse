#if os(Linux)
import CGtkPlayhouse
import Gtk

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
        .ph-input-button:focus-visible, .ph-input-menu > button:focus-visible,
        switch.ph-input-switch:focus-visible { outline: 2px solid #3584e4; outline-offset: 1px; }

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
            border-color: #3584e4; box-shadow: 0 0 0 1px #3584e4;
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
