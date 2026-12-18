#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

/// Its base laid out as usual, with `overlay` drawn over it at `align` and
/// moved by the offsets, so the overlay never changes the base's size.
package struct AtomOverlay<Base: PHView, Over: PHView>: PHView {
    package var props = OverlayProps()
    package var common = AtomCommon()
    @PHViewBuilder package var base: () -> Base
    @PHViewBuilder package var overlay: () -> Over
    @PHState private var isHovering = false

    package var body: some PHView {
        layered
            .phOnHover { hovering in
                if props.revealOnHover == true { isHovering = hovering }
            }
            .atomCommon(common, atom: .overlay)
    }

    @PHViewBuilder
    private var layered: some PHView {
        if props.behind == true {
            base().background(alignment: alignment) { layer }
        } else {
            base().overlay(alignment: alignment) { layer }
        }
    }

    @PHViewBuilder
    private var layer: some PHView {
        if isHovering || props.revealOnHover != true {
            // SwiftUI never clips an overlay to its base: a menu hanging above a zero-height
            // anchor (the composer's mention menu) draws and takes clicks outside it. Only a layer
            // that can leave its base escapes, so covers and backgrounds keep their container's clip.
            overlay().phOffset(x: props.offsetX ?? 0, y: props.offsetY ?? 0, escapes: canLeaveBase, anchor: alignmentAnchor)
        }
    }

    private var alignment: PHAlignment { PHAlignment(atomName: props.align) ?? .center }

    /// The layer's point that its alignment places on the base, as fractions of its size: an
    /// escaping layer lays out at zero size, so the overlay puts that point, not its corner, there.
    private var alignmentAnchor: (x: Double, y: Double) {
        let x: Double = switch alignment.horizontal { case .leading: 0; case .trailing: 1; default: 0.5 }
        let y: Double = switch alignment.vertical { case .top: 0; case .bottom: 1; default: 0.5 }
        return (x, y)
    }

    /// Whether the layer is moved or pinned to an edge, so it can lie outside its base.
    private var canLeaveBase: Bool {
        props.behind != true && ((props.offsetX ?? 0) != 0 || (props.offsetY ?? 0) != 0 || alignment != .center)
    }

    package init(props: OverlayProps = OverlayProps(), common: AtomCommon = AtomCommon(), @PHViewBuilder base: @escaping () -> Base, @PHViewBuilder overlay: @escaping () -> Over) {
        self.props = props
        self.common = common
        self.base = base
        self.overlay = overlay
    }
}

private extension AtomCommon {
    var presentationLayout: AtomCommon {
        var copy = self
        copy.testID = nil
        copy.label = nil
        copy.value = nil
        copy.hint = nil
        return copy
    }

    func presentationLayout(owningHeight: Bool) -> AtomCommon {
        var copy = presentationLayout
        copy.width = nil
        if owningHeight { copy.height = nil }
        return copy
    }

    var presentationAccessibility: AtomCommon {
        AtomCommon(testID: testID, label: label, value: value, hint: hint)
    }
}

/// A modal dialog presented from `base`, open while `props.isPresented`. GTK
/// shows it as a modal window over the board; Escape or the close button
/// calls `onDismiss` unless the modal isn't `dismissible`.
package struct AtomModal<Base: PHView, Content: PHView>: PHView {
    package var props: ModalProps
    package var common = AtomCommon()
    package let onDismiss: () -> Void
    @PHViewBuilder package var base: () -> Base
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        base()
            .sheet(isPresented: PHBinding(get: { props.isPresented }, set: { if !$0 && props.isPresented { onDismiss() } })) {
                PHVStack(alignment: .leading, spacing: Int((props.spacing ?? ModalProps.defaultSpacing).rounded())) {
                    if let title = props.title {
                        AtomModalHeader(
                            title: title, subtitle: props.subtitle, icon: props.icon,
                            idPrefix: common.testID ?? "modal", onClose: isDismissible ? onDismiss : nil
                        )
                    }
                    content()
                }
                .interactiveDismissDisabled(!isDismissible)
                .padding(atomInset(props.inset ?? ModalProps.defaultInset))
                .frame(width: props.width, height: props.height, alignment: .topLeading)
                .atomCommon(common.presentationAccessibility, atom: .modal)
            }
            .atomCommon(common.presentationLayout(owningHeight: true), atom: .modal, accessibility: false)
    }

    private var isDismissible: Bool { props.dismissible != false }

    package init(props: ModalProps, common: AtomCommon = AtomCommon(), onDismiss: @escaping () -> Void, @PHViewBuilder base: @escaping () -> Base, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onDismiss = onDismiss
        self.base = base
        self.content = content
    }
}

/// A page over all of `base`, on the window background, while
/// `props.isPresented`. `base` sizes the atom; the owner closes the page.
/// A replacing page hides `base` but keeps it built: building a large base's
/// widgets again (the board's cards behind an open task) costs seconds on GTK.
package struct AtomPage<Base: PHView, Content: PHView>: PHView {
    package var props: PageProps
    package var common = AtomCommon()
    @PHViewBuilder package var base: () -> Base
    @PHViewBuilder package var content: () -> Content

    @PHViewBuilder package var body: some PHView {
        if props.replace == true {
            PHGtkReplacingPage(isPresented: props.isPresented, base: base(), page: replacingContent)
                .atomCommon(common.presentationLayout, atom: .page, accessibility: false)
        } else {
            overlay
        }
    }

    @PHViewBuilder private var replacingContent: some PHView {
        if props.isPresented {
            content()
                .atomCommon(common.presentationAccessibility, atom: .page)
        }
    }

    private var overlay: some PHView {
        base()
            .overlay {
                if props.isPresented {
                    content()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(PHColor.atom("window"))
                        .atomCommon(common.presentationAccessibility, atom: .page)
                }
            }
            .atomCommon(common.presentationLayout, atom: .page, accessibility: false)
    }

    package init(props: PageProps, common: AtomCommon = AtomCommon(), @PHViewBuilder base: @escaping () -> Base, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.base = base
        self.content = content
    }
}

/// A full-height panel over the `edge` of `base` (trailing by default),
/// `width` wide (340 by default), with a hairline along its inner edge, while
/// `props.isPresented`. `base` sizes the atom; the owner closes the panel.
package struct AtomSidePanel<Base: PHView, Content: PHView>: PHView {
    package var props: SidePanelProps
    package var common = AtomCommon()
    @PHViewBuilder package var base: () -> Base
    @PHViewBuilder package var content: () -> Content
    private let presentation: (() -> Bool)?

    private var leading: Bool { props.edge == "leading" }

    package var body: some PHView {
        base()
            .overlay(alignment: leading ? .leading : .trailing) {
                AtomSidePanelDrawer(props: props, common: common, presentation: presentation, content: content)
            }
            .atomCommon(common.presentationLayout(owningHeight: false), atom: .sidePanel, accessibility: false)
    }

    package init(props: SidePanelProps, common: AtomCommon = AtomCommon(), presentation: (() -> Bool)? = nil, @PHViewBuilder base: @escaping () -> Base, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.presentation = presentation
        self.base = base
        self.content = content
    }
}

private struct AtomSidePanelDrawer<Content: PHView>: PHView {
    let props: SidePanelProps
    let common: AtomCommon
    let presentation: (() -> Bool)?
    @PHViewBuilder let content: () -> Content

    private var leading: Bool { props.edge == "leading" }

    var body: some PHView {
        // Observe the presentation in the overlay so toggling it keeps the base independent.
        let showsPanel = presentation?() ?? props.isPresented
        if showsPanel {
            PHHStack(spacing: 0) {
                if !leading { hairline }
                content()
                    .frame(width: props.width ?? 340)
                    .frame(maxHeight: .infinity, alignment: .top)
                if leading { hairline }
            }
            .background(PHColor.atom("window"))
            .atomCommon(common.presentationAccessibility, atom: .sidePanel)
        }
    }

    private var hairline: some PHView {
        PHRectangle().fill(PHColor.atom("primary").opacity(0.10)).frame(width: 1)
    }
}

extension PHView {
    package func atomModal(_ props: ModalProps, common: AtomCommon = AtomCommon(), onDismiss: @escaping () -> Void, @PHViewBuilder content: @escaping () -> some PHView) -> some PHView {
        AtomModal(props: props, common: common, onDismiss: onDismiss, base: { self }, content: content)
    }

    package func atomPage(_ props: PageProps, common: AtomCommon = AtomCommon(), @PHViewBuilder content: @escaping () -> some PHView) -> some PHView {
        AtomPage(props: props, common: common, base: { self }, content: content)
    }

    package func atomSidePanel(_ props: SidePanelProps, common: AtomCommon = AtomCommon(), presentation: (() -> Bool)? = nil, @PHViewBuilder content: @escaping () -> some PHView) -> some PHView {
        AtomSidePanel(props: props, common: common, presentation: presentation, base: { self }, content: content)
    }
}
#endif
