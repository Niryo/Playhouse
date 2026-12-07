import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomText: PHView {
    package var props = TextProps()
    package var common = AtomCommon()
    /// The raw string children, when `props.text` is unset.
    package var children = ""

    package var body: some PHView {
        let string = props.text ?? children
        #if os(Linux)
        PHGtkAtomText(string, props: props, common: common)
            .atomCommon(common, atom: .text, accessibility: false)
        #else
        PHText(verbatim: string)
            .lineSpacing(CGFloat(props.lineSpacing ?? 0))
            .multilineTextAlignment(alignment)
            .atomFont(AtomFont.font(size: props.size, weight: props.weight, design: props.design, monospacedDigits: props.monospacedDigits == true, textStyle: props.textStyle))
            .tracking(CGFloat(props.tracking ?? 0))
            .strikethrough(props.strikethrough == true)
            .atomForeground(props.color)
            .lineLimit(props.lineLimit)
            .truncationMode(truncationMode)
            .contentTransition(props.numeric == true ? .numericText() : .identity)
            .animation(props.numeric == true ? .default : nil, value: string)
            .fixedSize(horizontal: false, vertical: props.wrap == true)
            .modifier(Applied(when: props.selectable == true) { $0.textSelection(.enabled) })
            .atomCommon(common, atom: .text)
        #endif
    }

    #if os(macOS)
    private var truncationMode: PHText.TruncationMode {
        switch props.truncation {
        case "head": .head
        case "middle": .middle
        default: .tail
        }
    }

    private var alignment: PHTextAlignment {
        switch props.align {
        case "center": .center
        case "trailing": .trailing
        default: .leading
        }
    }
    #endif

    package init(props: TextProps = TextProps(), common: AtomCommon = AtomCommon(), children: String = "") {
        self.props = props
        self.common = common
        self.children = children
    }
}
