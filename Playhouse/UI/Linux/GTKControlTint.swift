#if os(Linux)
import SwiftCrossUI

private enum PHControlTintKey: EnvironmentKey {
    static let defaultValue: SwiftCrossUI.Color? = nil
}

private enum PHButtonLabelColorKey: EnvironmentKey {
    static let defaultValue: SwiftCrossUI.Color? = nil
}

extension EnvironmentValues {
    /// The color a window's controls draw in, SwiftUI's `tint`: a prominent button's bezel, an on
    /// switch, a selected segment or radio button and a borderless pull-down's title. Without a
    /// `tint` it is macOS's system accent, as in Settings and the Plugin Catalog, which macOS shows
    /// in windows of their own; the board's window sets the workspace's blue.
    package var phControlTint: SwiftCrossUI.Color {
        phTint ?? GTKAtomAppearance.controlAccent
    }

    /// The `tint` a parent set, nil where none did: a borderless pull-down draws its title in the
    /// label color unless a tint is set.
    package var phTint: SwiftCrossUI.Color? {
        get { self[PHControlTintKey.self] }
        set { self[PHControlTintKey.self] = newValue }
    }

    /// The color a button's style gives the text and icons of its label where they name none, as
    /// SwiftUI's link style draws its label in the accent color and the prominent style in white.
    package var phButtonLabelColor: SwiftCrossUI.Color? {
        get { self[PHButtonLabelColorKey.self] }
        set { self[PHButtonLabelColorKey.self] = newValue }
    }
}

extension PHView {
    /// SwiftUI's `tint`: the color of the controls inside (`phControlTint`).
    public func tint(_ color: SwiftCrossUI.Color) -> some PHView {
        environment(\.phTint, color)
    }
}
#endif
