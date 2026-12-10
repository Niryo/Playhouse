#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

extension PHView {
    /// `group`, `combine` and `summary` shape the macOS accessibility tree; GTK keeps each atom's
    /// own element, so they only exist so shared code reads the same on both platforms.
    package func atomCommon(_ common: AtomCommon, atom: AtomType, accessibility: Bool = true, stretchAlignment: PHAlignment? = nil,
                            group: Bool = false, combine: Bool = false, summary: Bool = false, frame: Bool = true) -> some PHView {
        var view = accessibility ? PHAnyView(phAccessibility(common)) : PHAnyView(self)
        let alignment = PHAlignment(atomName: common.frameAlign)
        if let paddingX = common.paddingX { view = PHAnyView(view.padding(.horizontal, atomInset(paddingX))) }
        if let paddingY = common.paddingY { view = PHAnyView(view.padding(.vertical, atomInset(paddingY))) }
        if common.hasEdgePadding {
            view = PHAnyView(view.padding(PHEdgeInsets(
                top: atomInset(common.paddingTop), bottom: atomInset(common.paddingBottom),
                leading: atomInset(common.paddingLeading), trailing: atomInset(common.paddingTrailing)
            )))
        }
        if common.width != nil || common.height != nil {
            view = PHAnyView(view.frame(width: common.width, height: common.height, alignment: alignment ?? .center))
        }
        if common.fillWidth == true || common.fillHeight == true || common.minWidth != nil ||
            common.minHeight != nil || common.maxWidth != nil || common.maxHeight != nil {
            let placement = alignment ?? stretchAlignment ?? (common.fillWidth == true ? .leading : .center)
            // SwiftUI's frame grows to what it is offered up to a finite maximum, but this one grows
            // only to an infinite one: a filling frame with a maximum stretches first, then is capped.
            let stretchesWidth = common.fillWidth == true && common.maxWidth != nil
            let stretchesHeight = common.fillHeight == true && common.maxHeight != nil
            if stretchesWidth || stretchesHeight {
                view = PHAnyView(view.frame(maxWidth: stretchesWidth ? .infinity : nil, maxHeight: stretchesHeight ? .infinity : nil,
                                            alignment: placement))
            }
            view = PHAnyView(view.frame(
                minWidth: common.minWidth, maxWidth: common.maxWidth ?? (common.fillWidth == true ? .infinity : nil),
                minHeight: common.minHeight, maxHeight: common.maxHeight ?? (common.fillHeight == true ? .infinity : nil),
                alignment: placement
            ))
        }
        if let padding = common.padding { view = PHAnyView(view.padding(atomInset(padding))) }
        if let opacity = common.opacity { view = PHAnyView(view.opacity(opacity)) }
        if common.fixedHeight == true { view = PHAnyView(view.fixedSize(horizontal: false, vertical: true)) }
        if common.fixedSize == true { view = PHAnyView(view.fixedSize()) }
        if let priority = common.layoutPriority { view = PHAnyView(view.layoutPriority(priority)) }
        if let passThrough = common.passThrough {
            view = PHAnyView(view.phPassesPointerThrough(passThrough))
        }
        #if DEBUG
        // Debug ▸ Highlight Native Atoms outlines the atom, as macOS's AtomCommonModifier does. A
        // leaf, like macOS's atoms, gets its outline only while the item is on, so atoms cost
        // nothing extra while it is off. A container keeps its (empty) outline layer, because the
        // board and the pages sit inside containers and must keep their state when it is turned on.
        if atom.isContainer || AtomHighlight.isEnabled { view = PHAnyView(view.atomHighlight(atom)) }
        #endif
        return view
    }
}

func atomInset(_ amount: Double?) -> Int {
    Int(exactly: (amount ?? 0).rounded()) ?? 0
}
#endif
