import Foundation
import PlayhouseCore
import PlayhouseUI

/// Debug overlay that outlines every atom view, so the UI already migrated to
/// plugin atoms is easy to tell from plain SwiftUI. Release builds compile the
/// modifiers to nothing, leaving the view tree unchanged.
#if DEBUG
extension PHView {
    /// Outlines this atom when "Highlight Native Atoms" is on.
    package func atomHighlight(_ atom: AtomType) -> some PHView {
        modifier(AtomHighlightModifier(atom: atom))
    }

    /// Supplies the highlight flag to the atoms below, from the app storage
    /// in its environment, so apply it inside `defaultAppStorage`.
    package func atomHighlightRoot() -> some PHView {
        modifier(AtomHighlightRootModifier())
    }

    /// Carries the highlight flag from `environment` to content hosted outside
    /// this view tree, such as an `NSPopover`.
    package func atomHighlightEnvironment(from environment: PHEnvironmentValues) -> some PHView {
        self.environment(\.highlightNativeAtoms, environment.highlightNativeAtoms)
    }
}
#else
extension PHView {
    /// Returns `Self`, not `some View`, so release view types are unchanged.
    @inline(__always) package func atomHighlight(_ atom: AtomType) -> Self { self }
    @inline(__always) package func atomHighlightRoot() -> Self { self }
    @inline(__always) package func atomHighlightEnvironment(from environment: PHEnvironmentValues) -> Self { self }
}
#endif

#if DEBUG
package enum AtomHighlight {
    package static let defaultsKey = "highlightNativeAtoms"

    #if os(Linux)
    /// Whether the item is on; a body that reads it is updated when it changes.
    package static var isEnabled: Bool { PHAppStorage(wrappedValue: false, defaultsKey).wrappedValue }
    #endif
}

#if !os(Linux)
private struct HighlightNativeAtomsKey: PHEnvironmentKey {
    static let defaultValue = false
}

extension PHEnvironmentValues {
    package var highlightNativeAtoms: Bool {
        get { self[HighlightNativeAtomsKey.self] }
        set { self[HighlightNativeAtomsKey.self] = newValue }
    }
}
#endif

private struct AtomHighlightRootModifier: PHViewModifier {
    @PHAppStorage(AtomHighlight.defaultsKey) private var enabled = false

    func body(content: Content) -> some PHView {
        content.environment(\.highlightNativeAtoms, enabled)
    }
}

package struct AtomHighlightMenuItem: PHView {
    @PHAppStorage(AtomHighlight.defaultsKey) private var enabled = false

    package var body: some PHView {
        AtomToggle(props: ToggleProps(isOn: enabled, style: "menuItem"),
                   common: AtomCommon(testID: "highlight-native-atoms", label: "Highlight Native Atoms"),
                   onToggle: { enabled.toggle() })
            // no-pointer: a Debug menu-bar item, not a control in the window.
    }

    package init() {}
}

private struct AtomHighlightModifier: PHViewModifier {
    let atom: AtomType
    @PHEnvironment(\.highlightNativeAtoms) private var enabled

    @PHViewBuilder
    func body(content: Content) -> some PHView {
        #if os(Linux)
        // The GTK window's board and pages sit inside atoms, so the content keeps its place while
        // the flag changes, and with it the state below it (an open task, the catalog's page).
        content.modifier(AtomHighlightGtkOverlay(atom: atom, enabled: enabled))
        #else
        if enabled {
            content.modifier(AtomHighlightOverlay(atom: atom))
        } else {
            content
        }
        #endif
    }
}

#if os(Linux)
/// `AtomHighlightOverlay` for GTK, drawn only while `enabled`. GTK names no generic container,
/// so the outline carries the atom's type as its accessible value instead of its label, and the
/// outline and the type label let the pointer through to the atom.
private struct AtomHighlightGtkOverlay: PHViewModifier {
    let atom: AtomType
    let enabled: Bool
    @PHState private var hovering = false
    @PHState private var hover = PHWidgetHover()

    func body(content: Content) -> some PHView {
        hover.changed = { inside in
            if hovering != (enabled && inside) { hovering = enabled && inside }
        }
        // One overlay, empty while off, and the pointer tracked on the atom's own widget rather
        // than a hover target around it: a container keeps this while nothing is outlined.
        return content
            .phTrackHover(hover)
            .overlay(alignment: .topLeading) {
                if enabled {
                    AtomHighlightGtkDrawing(atom: atom, hovering: hovering)
                }
            }
    }
}

struct AtomGtkFrameOutline: PHView {
    let atom: AtomType
    let pointer: PHAtomOutlineHover

    var body: some PHView {
        AtomHighlightGtkDrawing(atom: atom, hovering: pointer.isInside)
    }
}

private struct AtomHighlightGtkDrawing: PHView {
    let atom: AtomType
    let hovering: Bool

    var body: some PHView {
        let color: PHColor = atom.isContainer ? .orange : .green
        PHZStack(alignment: .topLeading) {
            PHRectangle()
                .strokeBorder(color.opacity(0.8), lineWidth: 1)
                .accessibilityValue(atom.rawValue)
                .accessibilityIdentifier(atom.isContainer ? "atom-highlight-container" : "atom-highlight-leaf")
            if hovering {
                PHText(atom.rawValue)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .background(color, in: PHRoundedRectangle(cornerRadius: 2))
                    .fixedSize()
                    .accessibilityIdentifier("atom-hover-label")
            }
        }
        .allowsHitTesting(false)
    }
}
#else
/// Containers are orange and leaves green, so a composite built from atoms
/// reads apart from a native view holding a single atom. The outline also
/// names the atom and its role to accessibility (Accessibility Inspector, UI
/// tests). Toggling the flag resets atom view state below it, since the
/// modifier only wraps the content while on. A background window doesn't name
/// the atom under the pointer: hover tracking also reports a pointer over another
/// window in front, so an atom behind it would otherwise show its label.
private struct AtomHighlightOverlay: PHViewModifier {
    let atom: AtomType
    @PHState private var hovering = false
    @PHEnvironment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some PHView {
        let color: PHColor = atom.isContainer ? .orange : .green
        content
            .overlay {
                PHRectangle()
                    .strokeBorder(color.opacity(0.8), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(atom.rawValue)
                    .accessibilityIdentifier(atom.isContainer ? "atom-highlight-container" : "atom-highlight-leaf")
            }
            .overlay(alignment: .topLeading) {
                if hovering, controlActiveState != .inactive {
                    PHText(atom.rawValue)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .background(color, in: PHRoundedRectangle(cornerRadius: 2))
                        .fixedSize()
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("atom-hover-label")
                }
            }
            .phOnHover { hovering = $0 }
    }
}
#endif
#endif
