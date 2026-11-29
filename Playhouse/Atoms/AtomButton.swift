import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomButton<Content: PHView>: PHView {
    package var props = ButtonProps()
    package var common = AtomCommon()
    package let action: () -> Void
    @PHViewBuilder package var content: () -> Content

    @PHViewBuilder
    package var body: some PHView {
        #if os(Linux)
        PHGtkButton(props: props, common: common, action: action) {
            content()
        }
        .atomCommon(common, atom: .button, accessibility: false)
        #else
        if props.style == "menuItem", let title = props.title {
            PHButton(title, role: role, action: action)
                // no-pointer: native command menu tracking supplies feedback.
                // no-tooltip: the native menu item uses SwiftUI help.
                .disabled(props.disabled == true)
                .help(common.help ?? title)
        } else {
            ordinaryButton
        }
        #endif
    }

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

    /// The hover hint ends by naming the shortcut.
    private var helpNamingShortcut: AtomCommon {
        var common = common
        common.help = AtomShortcut.help(common.help, shortcut: props.shortcut)
        return common
    }

    private var isFixedSize: Bool { common.width != nil || common.height != nil }
    /// A fixed-size capsule already spills past its slot.
    private var overhangs: Bool { props.overhang == true && !isFixedSize }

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
            PHButton(role: role, action: action) { label }
                .buttonStyle(.borderless)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "bordered":
            PHButton(role: role, action: action) { label }
                .buttonStyle(.bordered)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "prominent":
            PHButton(role: role, action: action) { label }
                .buttonStyle(.borderedProminent)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "link":
            PHButton(role: role, action: action) { label }
                .buttonStyle(.link)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        case "automatic":
            PHButton(role: role, action: action) { label }
                .buttonStyle(.automatic)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        default:
            PHButton(role: role, action: action) { label }
                .buttonStyle(.plain)
                .plainButtonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
        }
    }

    #endif

    package init(props: ButtonProps = ButtonProps(), common: AtomCommon = AtomCommon(), action: @escaping () -> Void, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.action = action
        self.content = content
    }
}
