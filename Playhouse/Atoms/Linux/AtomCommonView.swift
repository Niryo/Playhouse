#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

extension PHView {
    /// `group`, `combine` and `summary` shape the macOS accessibility tree; GTK keeps each atom's
    /// own element, so they only exist so shared code reads the same on both platforms.
    /// The layout props become the steps of one `PHAtomFrame` (one widget), in the order macOS's
    /// `atomFrame` applies them: SwiftCrossUI makes each modifier a widget of its own.
    package func atomCommon(_ common: AtomCommon, atom: AtomType, accessibility: Bool = true, stretchAlignment: PHAlignment? = nil,
                            group: Bool = false, combine: Bool = false, summary: Bool = false, frame: Bool = true) -> some PHView {
        #if DEBUG
        let outline: ((PHAtomOutlineHover) -> PHAnyView)? = { pointer in
            PHAnyView(AtomGtkFrameOutline(atom: atom, pointer: pointer))
        }
        #else
        let outline: ((PHAtomOutlineHover) -> PHAnyView)? = nil
        #endif
        return PHAtomFrame(
            steps: common.gtkFrameSteps(stretchAlignment: stretchAlignment),
            opacity: common.opacity,
            layoutPriority: common.layoutPriority,
            hitTesting: common.passThrough.map { !$0 },
            accessibility: accessibility ? common : AtomCommon(),
            outline: outline,
            content: self
        )
    }
}

extension AtomCommon {
    /// The layout props as frame steps, innermost first.
    func gtkFrameSteps(stretchAlignment: PHAlignment?) -> [PHAtomFrameStep] {
        var steps: [PHAtomFrameStep] = []
        let alignment = PHAlignment(atomName: frameAlign)
        if let paddingX {
            let inset = atomInset(paddingX)
            steps.append(.padding(top: 0, leading: inset, bottom: 0, trailing: inset))
        }
        if let paddingY {
            let inset = atomInset(paddingY)
            steps.append(.padding(top: inset, leading: 0, bottom: inset, trailing: 0))
        }
        if hasEdgePadding {
            steps.append(.padding(top: atomInset(paddingTop), leading: atomInset(paddingLeading),
                                  bottom: atomInset(paddingBottom), trailing: atomInset(paddingTrailing)))
        }
        if width != nil || height != nil {
            steps.append(.frame(width: width, height: height, alignment: alignment ?? .center))
        }
        if fillWidth == true || fillHeight == true || minWidth != nil || minHeight != nil || maxWidth != nil || maxHeight != nil {
            let placement = alignment ?? stretchAlignment ?? (fillWidth == true ? .leading : .center)
            steps.append(.flexibleFrame(
                minWidth: minWidth, maxWidth: maxWidth ?? (fillWidth == true ? .infinity : nil),
                minHeight: minHeight, maxHeight: maxHeight ?? (fillHeight == true ? .infinity : nil),
                alignment: placement
            ))
        }
        if let padding {
            let inset = atomInset(padding)
            steps.append(.padding(top: inset, leading: inset, bottom: inset, trailing: inset))
        }
        if fixedHeight == true { steps.append(.fixedSize(horizontal: false, vertical: true)) }
        if fixedSize == true { steps.append(.fixedSize(horizontal: true, vertical: true)) }
        return steps
    }
}

func atomInset(_ amount: Double?) -> Int {
    Int(exactly: (amount ?? 0).rounded()) ?? 0
}
#endif
