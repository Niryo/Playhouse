import Foundation
import PlayhouseCore
import PlayhouseUI

/// A composite atom: the column Stack with a surface that `PanelProps.stack`
/// describes, drawn by the Stack's own view, padded by
/// `PanelProps.defaultPadding` unless its `padding` is set.
package struct AtomPanel<Content: PHView>: PHView {
    package var props = PanelProps()
    package var common = AtomCommon()
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        AtomStack(props: props.stack, common: padded, atom: .panel, content: content)
    }

    private var padded: AtomCommon {
        var copy = common
        copy.padding = copy.padding ?? PanelProps.defaultPadding
        return copy
    }

    package init(props: PanelProps = PanelProps(), common: AtomCommon = AtomCommon(), @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.content = content
    }
}
