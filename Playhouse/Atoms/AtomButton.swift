import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomButton<Content: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var taskID
    @PHEnvironment(\.diagnosticChatPageID) private var chatPageID
    private let sourceFile: StaticString
    private let sourceLine: UInt
    package var diagnosticKind: String?
    package var props = ButtonProps()
    package var common = AtomCommon()
    package let action: () -> Void
    @PHViewBuilder package var content: () -> Content

    @PHViewBuilder
    package var body: some PHView {
        #if os(Linux)
        // As on macOS, a minimum size frames the label inside the button, so the button itself
        // (its click target and accessible frame) is at least that large.
        PHGtkButton(props: props, common: helpNamingShortcut, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) {
            linuxLabel
        }
        .phGtkOverhang(horizontal: overhangs ? (props.emphasis ?? 0) + (common.paddingX ?? 0) : 0, vertical: overhangs ? props.emphasis ?? 0 : 0)
        .atomCommon(outsideButton, atom: .button, accessibility: false)
        #else
        if props.style == "menuItem", let title = props.title {
            PHButton(title, role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action)
                // no-pointer: native command menu tracking supplies feedback.
                // no-tooltip: the native menu item uses SwiftUI help.
                .disabled(props.disabled == true)
                .help(common.help ?? title)
        } else {
            ordinaryButton
        }
        #endif
    }

    #if os(Linux)
    /// As on macOS, the size props frame the label inside the button, so the button itself (its
    /// click target and accessible frame) has that size; an unsized button's label sits in its
    /// hover capsule, `emphasis` points of padding, while a sized one's slot is the target and
    /// its capsule.
    private var linuxLabel: PHAnyView {
        var label = PHAnyView(content())
        // macOS's atomFrame pads the label inside the button too, so the padding is part of the
        // click target and accessible frame (a repository chip's settings button is 7 points
        // taller each way than its name).
        if let paddingX = common.paddingX { label = PHAnyView(label.padding(.horizontal, atomInset(paddingX))) }
        if let paddingY = common.paddingY { label = PHAnyView(label.padding(.vertical, atomInset(paddingY))) }
        if common.hasEdgePadding {
            label = PHAnyView(label.padding(PHEdgeInsets(
                top: atomInset(common.paddingTop), bottom: atomInset(common.paddingBottom),
                leading: atomInset(common.paddingLeading), trailing: atomInset(common.paddingTrailing)
            )))
        }
        if common.width != nil || common.height != nil {
            label = PHAnyView(label.frame(width: common.width, height: common.height, alignment: PHAlignment(atomName: common.frameAlign) ?? .center))
        }
        if common.minWidth != nil || common.minHeight != nil {
            label = PHAnyView(label.frame(minWidth: common.minWidth, minHeight: common.minHeight))
        }
        if let padding = common.padding { label = PHAnyView(label.padding(atomInset(padding))) }
        switch props.style {
        case "bordered", "prominent", "automatic":
            let height: CGFloat = props.controlSize == "small" ? 20 : (props.controlSize == "large" ? 28 : 24)
            let inset: CGFloat = props.controlSize == "small" ? 10 : 12
            // macOS's bezel keeps its insets above and below a label taller than a line of text,
            // as beside it: a 30-point icon in a regular bordered button is 38 points tall.
            let verticalInset = Int((height - 16) / 2)
            label = PHAnyView(label.padding(.horizontal, inset).padding(.vertical, verticalInset).frame(minHeight: height))
        default:
            if props.controlSize == "large" {
                label = PHAnyView(label.padding(.vertical, 4))
            }
        }
        if let emphasis = props.emphasis {
            // A sized button's capsule tints its own slot; GTK can't let it spill past the button.
            let padding = common.width == nil && common.height == nil ? CGFloat(emphasis) : 0
            label = PHAnyView(label.actionButtonHoverEmphasis(padding: padding))
        }
        return label
    }

    private var outsideButton: AtomCommon {
        var outer = common
        outer.width = nil
        outer.height = nil
        outer.minWidth = nil
        outer.minHeight = nil
        outer.padding = nil
        outer.paddingX = nil
        outer.paddingY = nil
        outer.paddingTop = nil
        outer.paddingBottom = nil
        outer.paddingLeading = nil
        outer.paddingTrailing = nil
        return outer
    }
    #endif

    #if !os(Linux)
    private var ordinaryButton: some PHView {
        styled
            .modifier(Applied(when: props.controlSize == "small") { $0.controlSize(.small) })
            .modifier(Applied(when: props.controlSize == "large") { $0.controlSize(.large) })
            .keyboardShortcut(shortcut?.keyboardShortcut)
            .padding(.horizontal, overhangs ? -CGFloat((props.emphasis ?? 0) + (common.paddingX ?? 0)) : 0)
            .padding(.vertical, overhangs ? -CGFloat(props.emphasis ?? 0) : 0)
            .disabled(props.disabled == true)
            .modifier(Applied(when: props.selected == true) { $0.accessibilityAddTraits(.isSelected) })
            .atomCommon(helpNamingShortcut, atom: .button, frame: false)
    }

    private var shortcut: AtomShortcut? { props.shortcut.flatMap(AtomShortcut.init) }

    #endif

    /// The hover hint ends by naming the shortcut.
    private var helpNamingShortcut: AtomCommon {
        var common = common
        common.help = AtomShortcut.help(common.help, shortcut: props.shortcut)
        return common
    }

    private var diagnostic: PHControlDiagnostic {
        PHControlDiagnostic(control: common.diagnosticControl ?? props.title, taskID: taskID, chatPageID: chatPageID, state: [
            "disabled": String(props.disabled == true),
            "selected": String(props.selected == true),
            "kind": diagnosticKind ?? "button",
            "shortcutConfigured": String(props.shortcut != nil)
        ])
    }

    private var isFixedSize: Bool { common.width != nil || common.height != nil }
    /// A fixed-size capsule already spills past its slot.
    private var overhangs: Bool { props.overhang == true && !isFixedSize }

    #if !os(Linux)
    /// The frame sizes the content: framed outside a 10 pt capsule, a 30 pt
    /// button left its "PR" 10 pt and truncated it to "…". A fixed size is the
    /// button's slot, the click target, and the capsule spills past it;
    /// otherwise the whole padded capsule is the click target.
    private var label: some PHView {
        var outer = common
        outer.paddingX = nil
        return content()
            .padding(.horizontal, CGFloat(common.paddingX ?? 0))
            .atomFrame(outer)
            .atomEmphasis(props.emphasis)
            .padding(isFixedSize ? -CGFloat(props.emphasis ?? 0) : 0)
            .contentShape(PHRectangle())
    }

    private var role: PHButtonRole? { props.destructive == true ? .destructive : nil }

    @PHViewBuilder
    private var styled: some PHView {
        switch props.style {
        case "borderless":
            PHButton(role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) { label }
                .buttonStyle(.borderless)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "bordered":
            PHButton(role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) { label }
                .buttonStyle(.bordered)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "prominent":
            PHButton(role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) { label }
                .buttonStyle(.borderedProminent)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "link":
            PHButton(role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) { label }
                .buttonStyle(.link)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "automatic":
            PHButton(role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) { label }
                .buttonStyle(.automatic)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        default:
            PHButton(role: role, diagnostic: diagnostic, file: sourceFile, line: sourceLine, action: action) { label }
                .buttonStyle(.plain)
                .plainButtonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        }
    }

    #endif

    package init(props: ButtonProps = ButtonProps(), common: AtomCommon = AtomCommon(), diagnosticKind: String? = nil, file: StaticString = #fileID, line: UInt = #line, action: @escaping () -> Void, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.diagnosticKind = diagnosticKind
        self.sourceFile = file
        self.sourceLine = line
        self.action = action
        self.content = content
    }
}
