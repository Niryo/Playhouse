import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI
@_spi(Backends) import SwiftCrossUI

/// The GTK views behind the `PHNative…` stand-ins: a GtkTextView for the composer and the
/// skill/rule editors, and selectable GtkLabels drawing rich text as Pango markup for the
/// transcript and code blocks. The macOS app installs `MacNativeViews` instead.
@MainActor
package struct LinuxNativeViews: NativeViewFactory {
    package init() {}

    package func chatEditor(_ editor: PHNativeChatEditor) -> PHAnyView { PHAnyView(LinuxChatEditorHost(editor: editor)) }

    package func effortSlider(_ slider: PHNativeEffortSlider) -> PHAnyView {
        PHAnyView(PHGtkStepSlider(count: slider.choices.count, index: slider.choices.firstIndex(of: slider.selection) ?? 0,
                                  common: AtomCommon(), onChange: { index in
            if slider.choices.indices.contains(index) { slider.selection = slider.choices[index] }
        }))
    }

    package func selectableText(_ text: PHNativeSelectableText) -> PHAnyView { PHAnyView(LinuxRichLabel(text: text)) }

    package func codeBlockText(_ text: PHNativeCodeBlockText) -> PHAnyView {
        PHAnyView(LinuxRichLabel(text: PHNativeSelectableText(
            text: text.attributedText.string, highlightedRanges: [], onSelection: { _, _, _ in },
            formattedText: text.attributedText, font: .monospacedSystemFont(ofSize: 12)
        )))
    }

    package func textEditor(_ editor: PHNativeTextEditor) -> PHAnyView { PHAnyView(LinuxPlainTextEditor(editor: editor)) }

    package func makeTerminalSession() -> any NativeTerminalSession { LinuxTerminalSession() }

    package func terminalPanel(_ panel: PHNativeTerminalPanel) -> PHAnyView {
        guard let session = panel.session as? LinuxTerminalSession else { return PHAnyView(PHEmptyView()) }
        let workspaceManager = panel.workspaceManager
        return PHAnyView(LinuxTaskTerminalPanel(
            session: session,
            onRestart: { session.restart(workspaceManager: workspaceManager) },
            onRestartPane: { session.restart($0, workspaceManager: workspaceManager) },
            onClose: panel.onClose
        ))
    }

    package func diffEditor(_ editor: PHNativeDiffEditor) -> PHAnyView { PHAnyView(LinuxDiffText(editor: editor)) }

    package func resetDiffEditor() {}

    package func settingsSection() -> PHAnyView { PHAnyView(PHEmptyView()) }
}

// MARK: - Text conversion

/// UTF-16 offsets (NSString's) to and from character offsets (GTK's).
enum LinuxTextOffsets {
    static func characterOffset(_ utf16Offset: Int, in text: String) -> Int {
        let utf16 = text.utf16
        guard let index = utf16.index(utf16.startIndex, offsetBy: max(0, min(utf16Offset, utf16.count)), limitedBy: utf16.endIndex),
              let scalar = index.samePosition(in: text.unicodeScalars) else { return text.unicodeScalars.count }
        return text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: scalar)
    }

    static func utf16Offset(_ characterOffset: Int, in text: String) -> Int {
        let scalars = text.unicodeScalars
        let index = scalars.index(scalars.startIndex, offsetBy: max(0, min(characterOffset, scalars.count)))
        return text.utf16.distance(from: text.utf16.startIndex, to: index.samePosition(in: text.utf16) ?? text.utf16.endIndex)
    }
}

/// Pango markup for an attributed string, with its colors resolved for `environment`.
@MainActor
enum LinuxPangoMarkup {
    static func markup(_ text: NSAttributedString, baseFont: PHPlatformFont, baseColor: PHPlatformColor,
                       highlights: [(NSRange, String)], foregrounds: [(NSRange, String)] = [], environment: EnvironmentValues) -> String {
        let string = text.string as NSString
        var boundaries = Set([0, string.length])
        text.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { _, range, _ in
            boundaries.insert(range.location)
            boundaries.insert(NSMaxRange(range))
        }
        for (range, _) in highlights + foregrounds {
            boundaries.insert(max(0, min(range.location, string.length)))
            boundaries.insert(max(0, min(NSMaxRange(range), string.length)))
        }
        let points = boundaries.sorted()
        var result = "<span font_size=\"\(Int(baseFont.pointSize * 1024))\" foreground=\"\(baseColor.hex(in: environment))\">"
        for (start, end) in zip(points, points.dropFirst()) where end > start {
            let range = NSRange(location: start, length: end - start)
            let attributes = text.attributes(at: start, effectiveRange: nil)
            var span: [String] = []
            if let font = attributes[.font] as? PHPlatformFont {
                span.append("font_size=\"\(Int(font.pointSize * 1024))\"")
                span.append("weight=\"\(font.pangoWeight)\"")
                if font.isItalic { span.append("style=\"italic\"") }
                if font.isMonospaced { span.append("font_family=\"monospace\"") }
            }
            if let foreground = foregrounds.last(where: { NSIntersectionRange($0.0, range).length > 0 }) {
                span.append("foreground=\"\(foreground.1)\"")
            } else if let color = attributes[.foregroundColor] as? PHPlatformColor {
                span.append("foreground=\"\(color.hex(in: environment))\"")
            }
            if let background = (attributes[InlineCodeStyle.attribute] ?? attributes[.backgroundColor]) as? PHPlatformColor {
                span.append("background=\"\(background.hex(in: environment))\"")
            }
            if let highlight = highlights.last(where: { NSIntersectionRange($0.0, range).length > 0 }) {
                span.append("background=\"\(highlight.1)\"")
            }
            if attributes[.link] != nil {
                // A link in the link color and underlined, as GTK draws an `<a>` link.
                span.removeAll { $0.hasPrefix("foreground=") }
                span.append("foreground=\"\(PHPlatformColor.linkColor.hex(in: environment))\"")
            }
            if attributes[.strikethroughStyle] != nil { span.append("strikethrough=\"true\"") }
            if attributes[.underlineStyle] != nil || attributes[.link] != nil { span.append("underline=\"single\"") }
            var piece = escape(string.substring(with: range))
            if !span.isEmpty { piece = "<span \(span.joined(separator: " "))>\(piece)</span>" }
            // A link is drawn by the span above and opened by `RichLabelCoordinator`, not with
            // `<a>`: GTK aborts when an accessibility client reads the cache after a label whose
            // links it listed is gone (the links' accessibles outlive the label, even when the
            // label clears its markup first).
            result += piece
        }
        return result + "</span>"
    }

    static func escape(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "'": escaped += "&apos;"
            default: escaped.append(character)
            }
        }
        return escaped
    }
}

// MARK: - Selectable rich text

/// Selectable rich text: a wrapping GtkLabel. A selection made with the pointer is reported to
/// `onSelection`, as the transcript's comments and side chats need.
private struct LinuxRichLabel: GtkWidgetRepresentable {
    let text: PHNativeSelectableText

    func makeCoordinator() -> RichLabelCoordinator { RichLabelCoordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let widget = Gtk.Widget(gtk_label_new(nil))
        let label = OpaquePointer(widget.widgetPointer)
        gtk_label_set_wrap(label, 1)
        gtk_label_set_wrap_mode(label, PANGO_WRAP_WORD_CHAR)
        gtk_label_set_xalign(label, 0)
        gtk_label_set_yalign(label, 0)
        gtk_widget_set_halign(widget.widgetPointer, GTK_ALIGN_FILL)
        context.coordinator.attach(widget)
        return widget
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        context.coordinator.text = text
        let label = OpaquePointer(widget.widgetPointer)
        let highlightColor = "#FF950055"
        let chatColor = "#AF52DE44"
        let highlights = text.chatRanges.map { ($0, chatColor) } + text.highlightedRanges.map { ($0, highlightColor) }
        let formatted = text.formattedText ?? NSAttributedString(string: text.text)
        // `@` mentions in the accent color, as macOS draws them.
        let length = (formatted.string as NSString).length
        let mentions = text.mentionRanges.filter { $0.location >= 0 && $0.length > 0 && NSMaxRange($0) <= length }
        let accent = PHPlatformColor.controlAccentColor.hex(in: context.environment)
        let markup = LinuxPangoMarkup.markup(formatted, baseFont: text.font, baseColor: text.textColor,
                                             highlights: highlights, foregrounds: mentions.map { ($0, accent) },
                                             environment: context.environment)
        if context.coordinator.markup != markup {
            context.coordinator.markup = markup
            gtk_label_set_markup(label, markup)
            // The mentions drawn in the accent color, as macOS's text view titles them.
            let drawn = mentions.map { (formatted.string as NSString).substring(with: $0) }
            playhouse_gtk_set_accessible_help(widget.widgetPointer, drawn.isEmpty ? "" : "Mentions " + drawn.joined(separator: ", "))
        }
        gtk_label_set_selectable(label, text.allowsSelection ? 1 : 0)
        if let identifier = text.accessibilityIdentifier {
            playhouse_gtk_set_accessible_id(widget.widgetPointer, identifier)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        let natural = Double(playhouse_widget_natural_width(gtkWidget.widgetPointer))
        let width = proposal.width.map { $0.isFinite ? min($0, natural) : natural } ?? natural
        let height = Double(playhouse_widget_height_for_width(gtkWidget.widgetPointer, Int32(max(1, width.rounded(.up)))))
        return ViewSize(width, height)
    }
}

@MainActor
private final class RichLabelCoordinator {
    var text: PHNativeSelectableText?
    var markup = ""
    /// Whether the label last reported a selection, so a click that clears it reports that once.
    private var hasReportedSelection = false
    private var reportedRange: (Int32, Int32)?

    /// GtkLabel claims the pointer for its own selection gesture (so a click gesture beside it is
    /// cancelled) and has no selection-changed signal, so a capture-phase controller sees each
    /// button and key release and the selection is read once the label has handled it: a
    /// selection dragged out with the pointer or made with the keyboard (Ctrl-A, Shift-arrows)
    /// is reported, as macOS's text view reports every selection change.
    func attach(_ widget: Gtk.Widget) {
        self.widget = widget
        guard let legacy = gtk_event_controller_legacy_new() else { return }
        gtk_event_controller_set_propagation_phase(legacy, GTK_PHASE_CAPTURE)
        let handler: @convention(c) (UnsafeMutableRawPointer?, OpaquePointer?, UnsafeMutableRawPointer?) -> gboolean = { _, event, context in
            let type = gdk_event_get_event_type(event)
            guard let context, type == GDK_BUTTON_RELEASE || type == GDK_KEY_RELEASE || type == GDK_MOTION_NOTIFY else { return 0 }
            let coordinator = Unmanaged<RichLabelCoordinator>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                let point = coordinator.labelPoint(of: event)
                if type == GDK_MOTION_NOTIFY {
                    coordinator.updateLinkCursor(at: point)
                } else {
                    coordinator.scheduleReport(clearing: type == GDK_BUTTON_RELEASE, click: type == GDK_BUTTON_RELEASE ? point : nil)
                }
            }
            return 0
        }
        _ = g_signal_connect_data(UnsafeMutableRawPointer(legacy), "event", unsafeBitCast(handler, to: GCallback.self),
                                  Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
        gtk_widget_add_controller(widget.widgetPointer, legacy)
    }

    private weak var widget: Gtk.Widget?

    private func scheduleReport(clearing: Bool, click: (Double, Double)? = nil) {
        Task { @MainActor [weak self] in
            guard let self, let widget = self.widget else { return }
            self.reportSelection(widget, clearing: clearing)
            if let click { self.openLink(at: click) }
        }
    }

    /// An event's pointer position in the label's coordinates.
    fileprivate func labelPoint(of event: OpaquePointer?) -> (Double, Double)? {
        guard let widget, let native = gtk_widget_get_native(widget.widgetPointer) else { return nil }
        var x = 0.0, y = 0.0, surfaceX = 0.0, surfaceY = 0.0, labelX = 0.0, labelY = 0.0
        guard gdk_event_get_position(event, &x, &y) != 0 else { return nil }
        gtk_native_get_surface_transform(native, &surfaceX, &surfaceY)
        let nativeWidget = UnsafeMutablePointer<GtkWidget>(native)
        guard gtk_widget_translate_coordinates(nativeWidget, widget.widgetPointer, x - surfaceX, y - surfaceY, &labelX, &labelY) != 0 else { return nil }
        return (labelX, labelY)
    }

    /// The link drawn under a point in the label's coordinates.
    private func link(at point: (Double, Double)) -> URL? {
        guard let widget, let text, let formatted = text.formattedText else { return nil }
        let label = OpaquePointer(widget.widgetPointer)
        guard let layout = gtk_label_get_layout(label), let characters = gtk_label_get_text(label) else { return nil }
        var offsetX: Int32 = 0, offsetY: Int32 = 0, index: Int32 = 0, trailing: Int32 = 0
        gtk_label_get_layout_offsets(label, &offsetX, &offsetY)
        guard pango_layout_xy_to_index(layout, Int32((point.0 - Double(offsetX)) * Double(PANGO_SCALE)),
                                       Int32((point.1 - Double(offsetY)) * Double(PANGO_SCALE)), &index, &trailing) != 0 else { return nil }
        let character = Int(g_utf8_pointer_to_offset(characters, characters + Int(index)))
        let location = LinuxTextOffsets.utf16Offset(character, in: formatted.string)
        guard location < formatted.length, let link = formatted.attribute(.link, at: location, effectiveRange: nil) else { return nil }
        return link as? URL ?? (link as? String).flatMap(URL.init(string:))
    }

    /// Opens the link a click (with no selection made) landed on; a restricted label opens only
    /// web and mail links, as macOS's text view does.
    private func openLink(at point: (Double, Double)) {
        guard let widget, let text, let url = link(at: point) else { return }
        var start: Int32 = 0, end: Int32 = 0
        if gtk_label_get_selection_bounds(OpaquePointer(widget.widgetPointer), &start, &end) != 0, end > start { return }
        guard !text.restrictsLinks || MarkdownDocument.opensLink(url) else {
            PlayhouseDiagnostics.record("rich_text.link.refused", fields: ["url": url.absoluteString])
            return
        }
        let opened = Platform.services.open(url)
        PlayhouseDiagnostics.record("rich_text.link.opened", fields: ["url": url.absoluteString, "opened": String(opened)])
    }

    /// The pointing hand over a link, as GTK draws over `<a>` links.
    fileprivate func updateLinkCursor(at point: (Double, Double)?) {
        guard let widget else { return }
        let overLink = point.flatMap { link(at: $0) } != nil
        guard overLink != showsLinkCursor else { return }
        showsLinkCursor = overLink
        gtk_widget_set_cursor_from_name(widget.widgetPointer, overLink ? "pointer" : nil)
    }

    private var showsLinkCursor = false

    private func reportSelection(_ widget: Gtk.Widget, clearing: Bool) {
        guard let text else { return }
        let label = OpaquePointer(widget.widgetPointer)
        var start: Int32 = 0
        var end: Int32 = 0
        guard gtk_label_get_selection_bounds(label, &start, &end) != 0, end > start else {
            if clearing && hasReportedSelection {
                hasReportedSelection = false
                reportedRange = nil
                text.onSelection(NSRange(location: 0, length: 0), "", .zero)
            }
            return
        }
        // The same selection reported again (a click releasing over it) keeps its open bubble.
        if let reported = reportedRange, reported == (start, end) { return }
        reportedRange = (start, end)
        let shown = text.formattedText?.string ?? text.text
        let location = LinuxTextOffsets.utf16Offset(Int(start), in: shown)
        let range = NSRange(location: location, length: LinuxTextOffsets.utf16Offset(Int(end), in: shown) - location)
        let selected = (shown as NSString).substring(with: range)
        hasReportedSelection = true
        text.onSelection(range, selected, Self.selectionBounds(label, start: start, end: end))
    }

    /// The selected lines' rectangle in the label's own coordinates, as macOS reports the
    /// selection's rect in its text view: from the start's line to the end's, the full layout
    /// width when the selection spans lines.
    private static func selectionBounds(_ label: OpaquePointer?, start: Int32, end: Int32) -> CGRect {
        guard let layout = gtk_label_get_layout(label), let characters = gtk_label_get_text(label) else { return .zero }
        var offsetX: Int32 = 0
        var offsetY: Int32 = 0
        gtk_label_get_layout_offsets(label, &offsetX, &offsetY)
        func byteIndex(_ offset: Int32) -> Int32 {
            Int32(UnsafeRawPointer(g_utf8_offset_to_pointer(characters, glong(offset))) - UnsafeRawPointer(characters))
        }
        var first = PangoRectangle()
        var last = PangoRectangle()
        pango_layout_index_to_pos(layout, byteIndex(start), &first)
        // The end's own position starts the next character; the last selected character ends the selection.
        pango_layout_index_to_pos(layout, byteIndex(end - 1), &last)
        let scale = Double(PANGO_SCALE)
        let top = Double(min(first.y, last.y)) / scale
        let bottom = Double(max(first.y + first.height, last.y + last.height)) / scale
        var minX = Double(min(first.x, last.x)) / scale
        var maxX = Double(max(first.x, last.x + last.width)) / scale
        if last.y != first.y {
            var ink = PangoRectangle()
            var logical = PangoRectangle()
            pango_layout_get_extents(layout, &ink, &logical)
            minX = Double(logical.x) / scale
            maxX = Double(logical.x + logical.width) / scale
        }
        return CGRect(x: Double(offsetX) + minX, y: Double(offsetY) + top, width: max(1, maxX - minX), height: max(1, bottom - top))
    }
}

// MARK: - Chat editor

/// The latest editor value its host rendered.
@MainActor
private final class LatestChatEditor {
    var editor: PHNativeChatEditor?
}

/// SwiftCrossUI's GTK representable keeps the value it was first created with: later renders
/// reach it only through its bindings, so a plain value such as `focusRequest` or `isEnabled`
/// would stay at its first value. The host hands each rendered editor to the representable
/// through a box it keeps across renders.
private struct LinuxChatEditorHost: View {
    let editor: PHNativeChatEditor
    @State private var latest = LatestChatEditor()

    var body: some View {
        let _ = { latest.editor = editor }()
        LinuxChatEditor(rendered: editor, latest: latest)
    }
}

/// The composer's editor: a wrapping GtkTextView in a scrolled window. Return sends, Shift-Return
/// adds a line and Ctrl-Return steers, as on macOS (with Ctrl in place of Command).
private struct LinuxChatEditor: GtkWidgetRepresentable {
    let rendered: PHNativeChatEditor
    let latest: LatestChatEditor
    /// The editor its host rendered last.
    var editor: PHNativeChatEditor { latest.editor ?? rendered }

    func makeCoordinator() -> ChatEditorCoordinator { ChatEditorCoordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let scroll = Gtk.Widget(gtk_scrolled_window_new())
        let textView = gtk_text_view_new()!
        gtk_text_view_set_wrap_mode(asTextView(textView), GTK_WRAP_WORD_CHAR)
        gtk_text_view_set_top_margin(asTextView(textView), 4)
        gtk_text_view_set_left_margin(asTextView(textView), 4)
        gtk_text_view_set_right_margin(asTextView(textView), 4)
        gtk_scrolled_window_set_child(OpaquePointer(scroll.widgetPointer), textView)
        // The vertical scrollbar shows once the text outgrows the editor (see `updateHeight`).
        gtk_scrolled_window_set_policy(OpaquePointer(scroll.widgetPointer), GTK_POLICY_NEVER, GTK_POLICY_EXTERNAL)
        gtk_widget_add_css_class(textView, "playhouse-chat-editor")
        context.coordinator.attach(textView: textView, editor: editor)
        return scroll
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        context.coordinator.update(editor, width: Int(gtk_widget_get_width(widget.widgetPointer)))
    }

    /// As wide as offered, so the text wraps at the composer's width rather than the scrolled
    /// window's tiny natural width, and as tall as the text the coordinator measured.
    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 200
        return ViewSize(width, Double(max(editor.height, 28)))
    }
}

/// The paste handler a clipboard image read hands its PNG to.
private final class PastedImageHandler {
    let paste: (Data) -> Void
    init(_ paste: @escaping (Data) -> Void) { self.paste = paste }
}

@MainActor
private final class ChatEditorCoordinator {
    private var editor: PHNativeChatEditor?
    private var textView: UnsafeMutablePointer<GtkWidget>?
    private var buffer: UnsafeMutablePointer<GtkTextBuffer>?
    private var applying = false
    /// The binding's text when the editor last read it, and the texts typed into the binding
    /// since: a binding still reporting one of these lags the buffer rather than changing it.
    private var boundText: String?
    private var pushedTexts: [String] = []
    private var lastFocusRequest = 0
    private var didAutofocus = false
    private var lastHeight: CGFloat = 0
    private var scrollbarShown = false
    private var handledEditID: Int?
    private var coloredHandles: Set<String> = []
    private var mentionsTitle = ""

    func attach(textView: UnsafeMutablePointer<GtkWidget>, editor: PHNativeChatEditor) {
        self.textView = textView
        self.editor = editor
        lastFocusRequest = editor.focusRequest
        // An edit made before this editor existed is not replayed into it.
        handledEditID = editor.mentions.edit?.id
        let buffer = gtk_text_view_get_buffer(asTextView(textView))
        self.buffer = buffer
        let context = Unmanaged.passRetained(self).toOpaque()
        _ = playhouse_connect_simple(UnsafeMutableRawPointer(buffer), "changed", Unmanaged.passUnretained(self).toOpaque()) { context in
            MainActor.assumeIsolated { Unmanaged<ChatEditorCoordinator>.fromOpaque(context!).takeUnretainedValue().textChanged() }
        }
        _ = playhouse_connect_selection(buffer, Unmanaged.passUnretained(self).toOpaque()) { context in
            MainActor.assumeIsolated { Unmanaged<ChatEditorCoordinator>.fromOpaque(context!).takeUnretainedValue().selectionChanged() }
        }
        playhouse_gtk_add_key_handler(textView, context, { context, keyval, state in
            MainActor.assumeIsolated {
                Unmanaged<ChatEditorCoordinator>.fromOpaque(context!).takeUnretainedValue().keyPressed(keyval, state: state)
            } ? 1 : 0
        }, { context in
            Unmanaged<ChatEditorCoordinator>.fromOpaque(context!).release()
        })
        playhouse_gtk_add_focus_handler(textView, Unmanaged.passUnretained(self).toOpaque(), { context in
            MainActor.assumeIsolated { Unmanaged<ChatEditorCoordinator>.fromOpaque(context!).takeUnretainedValue().focusChanged(true) }
        }, { context in
            MainActor.assumeIsolated { Unmanaged<ChatEditorCoordinator>.fromOpaque(context!).takeUnretainedValue().focusChanged(false) }
        })
    }

    func update(_ editor: PHNativeChatEditor, width: Int) {
        self.editor = editor
        guard let textView, let buffer else { return }
        if currentText() == editor.text {
            boundText = editor.text
            pushedTexts.removeAll()
        } else if editor.text == boundText || pushedTexts.contains(editor.text) {
            // A binding that stores asynchronously (the plugin preview's) still reports text this
            // editor has since typed past; writing it back would drop the keystrokes typed after.
            // macOS's editor likewise never takes the binding's text while it owns the editing.
            boundText = editor.text
            if let index = pushedTexts.firstIndex(of: editor.text) { pushedTexts.removeFirst(index + 1) }
        } else {
            boundText = editor.text
            pushedTexts.removeAll()
            applying = true
            gtk_text_buffer_set_text(buffer, editor.text, -1)
            applying = false
            updateHeight()
            colorMentions()
        }
        if coloredHandles != editor.mentions.handles {
            coloredHandles = editor.mentions.handles
            colorMentions()
        }
        if let edit = editor.mentions.edit, edit.id != handledEditID {
            handledEditID = edit.id
            apply(edit)
        }
        // Disabled, it stops taking text but keeps the keyboard focus, as macOS's text view stays
        // first responder while a send disables it: GTK would take the focus from an insensitive
        // widget, losing what the user types next. Assistive tech still reads it as disabled.
        gtk_text_view_set_editable(asTextView(textView), editor.isEnabled ? 1 : 0)
        gtk_text_view_set_cursor_visible(asTextView(textView), editor.isEnabled ? 1 : 0)
        playhouse_gtk_set_accessible_disabled(textView, editor.isEnabled ? 0 : 1)
        if editor.isEnabled { gtk_widget_remove_css_class(textView, "dim-label") } else { gtk_widget_add_css_class(textView, "dim-label") }
        playhouse_gtk_set_accessible_id(textView, editor.inputTestID ?? "conversation-composer-input")
        if let label = editor.inputLabel { playhouse_gtk_set_accessible_label(textView, label) }
        // Cleared once the help no longer applies (the history finished loading).
        playhouse_gtk_set_accessible_description(textView, editor.accessibilityHelp)
        if editor.focusRequest != lastFocusRequest {
            lastFocusRequest = editor.focusRequest
            focusAtEnd()
        } else if editor.autofocusOnAppear, !didAutofocus {
            didAutofocus = true
            DispatchQueue.main.async { [weak self] in self?.focusAtEnd() }
        }
        if width > 0 { updateHeight() }
    }

    private func focusAtEnd() {
        guard let textView, let buffer else { return }
        playhouse_text_buffer_place_cursor_at_end(buffer)
        gtk_widget_grab_focus(textView)
    }

    private func currentText() -> String {
        guard let buffer, let text = playhouse_text_buffer_text(buffer) else { return "" }
        defer { g_free(text) }
        return String(cString: text)
    }

    private func textChanged() {
        guard !applying, let editor else { return }
        colorMentions()
        let text = currentText()
        if editor.text != text {
            pushedTexts.append(text)
            editor.text = text
        }
        updateHeight()
        // Typing moves the caret without "mark-set", so report the caret as macOS reports each
        // selection change; the `@` mention menu reads the text before the caret.
        selectionChanged()
    }

    /// Draws each known `@handle` in the accent color and titles the text view with them, as
    /// macOS's `colorMentions` (the accessible help text stands in for macOS's title).
    private func colorMentions() {
        guard let textView, let buffer, let editor else { return }
        let text = currentText()
        playhouse_text_buffer_clear_tag(buffer, "playhouse-mention")
        let matches = MentionText.handles(in: text, known: editor.mentions.handles)
        let accent = "#007AFF"
        for match in matches {
            let start = LinuxTextOffsets.characterOffset(match.range.location, in: text)
            let end = LinuxTextOffsets.characterOffset(NSMaxRange(match.range), in: text)
            playhouse_text_buffer_apply_color_tag(buffer, "playhouse-mention", accent, Int32(start), Int32(end))
        }
        let title = matches.isEmpty ? "" : "Mentions " + matches.map { (text as NSString).substring(with: $0.range) }.joined(separator: ", ")
        if title != mentionsTitle {
            mentionsTitle = title
            playhouse_gtk_set_accessible_help(textView, title)
        }
    }

    /// Replaces the edit's range with its text, leaving the caret after it, as typing would.
    private func apply(_ edit: ChatEditorEdit) {
        guard let textView, let buffer else { return }
        let text = currentText()
        guard edit.range.location >= 0, NSMaxRange(edit.range) <= (text as NSString).length else { return }
        if gtk_widget_has_focus(textView) == 0 { gtk_widget_grab_focus(textView) }
        let start = LinuxTextOffsets.characterOffset(edit.range.location, in: text)
        let end = LinuxTextOffsets.characterOffset(NSMaxRange(edit.range), in: text)
        playhouse_text_buffer_replace(buffer, Int32(start), Int32(end), edit.text)
    }

    private func updateHeight() {
        guard let textView, let editor else { return }
        let allocated = Int(gtk_widget_get_width(textView))
        let width = max(allocated, 200)
        // Laid out at its width, the text's validated height; until then, the measured estimate.
        let natural = CGFloat(allocated >= 200
            ? playhouse_text_view_content_height(textView)
            : playhouse_widget_height_for_width(textView, Int32(width)))
        // Twelve lines at most, as on macOS, then the text scrolls.
        let lineHeight = CGFloat(playhouse_text_view_line_height(textView))
        let cap = lineHeight > 0
            ? 12 * lineHeight + CGFloat(gtk_text_view_get_top_margin(asTextView(textView)) + gtk_text_view_get_bottom_margin(asTextView(textView))) + 4
            : 220
        let height = min(max(natural + 4, 28), cap)
        // A scrollbar holds the scrolled window to its own minimum height (taller than one line),
        // so it is there only while the text overflows, as macOS shows its scroller.
        if let scroll = gtk_widget_get_parent(textView) {
            let overflows = natural + 4 > cap
            if overflows != scrollbarShown {
                scrollbarShown = overflows
                gtk_scrolled_window_set_policy(OpaquePointer(scroll), GTK_POLICY_NEVER, overflows ? GTK_POLICY_AUTOMATIC : GTK_POLICY_EXTERNAL)
            }
        }
        guard abs(height - lastHeight) > 0.5 else { return }
        lastHeight = height
        DispatchQueue.main.async { if editor.height != height { editor.height = height } }
    }

    private func selectionChanged() {
        guard let buffer, let editor else { return }
        var start: Int32 = 0
        var end: Int32 = 0
        _ = playhouse_text_buffer_selection(buffer, &start, &end)
        let text = currentText()
        let location = LinuxTextOffsets.utf16Offset(Int(start), in: text)
        editor.onSelectionChange(NSRange(location: location, length: LinuxTextOffsets.utf16Offset(Int(end), in: text) - location))
    }

    private func focusChanged(_ focused: Bool) {
        guard let editor else { return }
        // Every start and end of editing, as macOS's textDidBegin/EndEditing report it.
        DispatchQueue.main.async { editor.mentions.onEditingChange(focused) }
        guard editor.isFocused != focused else { return }
        DispatchQueue.main.async { editor.isFocused = focused }
    }

    private func keyPressed(_ keyval: guint, state: GdkModifierType) -> Bool {
        guard let editor else { return false }
        let shift = state.rawValue & GDK_SHIFT_MASK.rawValue != 0
        let control = state.rawValue & (GDK_CONTROL_MASK.rawValue | GDK_SUPER_MASK.rawValue) != 0
        let alt = state.rawValue & GDK_ALT_MASK.rawValue != 0
        // An open mention menu takes the arrows, Return, Tab and Escape, as on macOS.
        if let onMentionKey = editor.mentions.onKey, !shift, !control, !alt {
            let key: ChatEditorKey? = switch Int32(keyval) {
            case GDK_KEY_Up: .up
            case GDK_KEY_Down: .down
            case GDK_KEY_Return, GDK_KEY_KP_Enter, GDK_KEY_Tab: .accept
            case GDK_KEY_Escape: .dismiss
            default: nil
            }
            if let key, onMentionKey(key) { return true }
        }
        switch Int32(keyval) {
        case GDK_KEY_Return, GDK_KEY_KP_Enter:
            guard editor.isEnabled, !shift else { return false }
            if control { editor.onSteerSubmit() } else { editor.onSubmit() }
            return true
        case GDK_KEY_Escape:
            guard let onCancel = editor.onCancel else { return false }
            onCancel()
            return true
        case GDK_KEY_v, GDK_KEY_V:
            // An image on the clipboard attaches to the message, as macOS's paste does; text
            // pastes as GTK pastes it.
            guard control, !shift, !alt, editor.isEnabled, playhouse_clipboard_has_image() != 0 else { return false }
            let paste = Unmanaged.passRetained(PastedImageHandler(editor.onPasteImage)).toOpaque()
            playhouse_clipboard_read_png({ context, bytes, length in
                let handler = Unmanaged<PastedImageHandler>.fromOpaque(context!).takeRetainedValue()
                guard let bytes, length > 0 else { return }
                let data = Data(bytes: bytes, count: Int(length))
                MainActor.assumeIsolated { handler.paste(data) }
            }, paste)
            return true
        default:
            return false
        }
    }
}

// MARK: - Plain text editor

/// The skill and rule editor: an editable GtkTextView bound to the text.
private struct LinuxPlainTextEditor: GtkWidgetRepresentable {
    let editor: PHNativeTextEditor

    func makeCoordinator() -> PlainTextCoordinator { PlainTextCoordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let scroll = Gtk.Widget(gtk_scrolled_window_new())
        let textView = gtk_text_view_new()!
        gtk_text_view_set_monospace(asTextView(textView), 1)
        gtk_text_view_set_wrap_mode(asTextView(textView), GTK_WRAP_WORD_CHAR)
        gtk_scrolled_window_set_child(OpaquePointer(scroll.widgetPointer), textView)
        gtk_widget_set_vexpand(scroll.widgetPointer, 1)
        context.coordinator.attach(textView)
        return scroll
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        context.coordinator.update(editor)
    }

    /// Fills the space offered, as macOS's text editor does; the scrolled window's own natural
    /// size is a few characters wide.
    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        func finite(_ value: Double?, _ fallback: Double) -> Double { value.flatMap { $0.isFinite ? $0 : nil } ?? fallback }
        return ViewSize(finite(proposal.width, 400), finite(proposal.height, 160))
    }
}

@MainActor
private final class PlainTextCoordinator {
    private var editor: PHNativeTextEditor?
    private var textView: UnsafeMutablePointer<GtkWidget>?
    private var buffer: UnsafeMutablePointer<GtkTextBuffer>?
    private var applying = false

    func attach(_ textView: UnsafeMutablePointer<GtkWidget>) {
        self.textView = textView
        let buffer = gtk_text_view_get_buffer(asTextView(textView))
        self.buffer = buffer
        _ = playhouse_connect_simple(UnsafeMutableRawPointer(buffer), "changed", Unmanaged.passRetained(self).toOpaque()) { context in
            MainActor.assumeIsolated { Unmanaged<PlainTextCoordinator>.fromOpaque(context!).takeUnretainedValue().changed() }
        }
    }

    func update(_ editor: PHNativeTextEditor) {
        self.editor = editor
        guard let textView, let buffer else { return }
        if current() != editor.text {
            applying = true
            gtk_text_buffer_set_text(buffer, editor.text, -1)
            applying = false
        }
        gtk_text_view_set_editable(asTextView(textView), editor.isEditable ? 1 : 0)
        playhouse_gtk_set_accessible_id(textView, editor.identifier)
    }

    private func current() -> String {
        guard let buffer, let text = playhouse_text_buffer_text(buffer) else { return "" }
        defer { g_free(text) }
        return String(cString: text)
    }

    private func changed() {
        guard !applying, let editor else { return }
        let text = current()
        if editor.text != text { editor.text = text }
    }
}

// MARK: - Diff

/// A file's changes as the original and modified text side by side, until a WebKitGTK Monaco
/// editor replaces it.
private struct LinuxDiffText: PHView {
    let editor: PHNativeDiffEditor

    var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 12, align: "top"), common: AtomCommon(testID: "diff-editor", fillWidth: true, fillHeight: true)) {
            column(editor.diff.original ?? "", testID: "diff-editor-original")
            column(editor.diff.modified ?? editor.diff.message ?? "", testID: "diff-editor-modified")
        }
        .onAppear {
            editor.isReady = true
            let original = (editor.diff.original ?? "").components(separatedBy: "\n")
            let modified = (editor.diff.modified ?? "").components(separatedBy: "\n")
            editor.diffChangeCount = modified.difference(from: original).count
        }
    }

    private func column(_ text: String, testID: String) -> some PHView {
        AtomScroll(props: ScrollProps(axis: "both"), common: AtomCommon(testID: testID, fillWidth: true, fillHeight: true)) {
            AtomText(props: TextProps(text: text, size: 12, design: "monospaced", selectable: true))
        }
    }
}

/// A GtkTextView widget pointer as the text view functions take it.
private func asTextView(_ widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkTextView> {
    UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkTextView.self)
}
