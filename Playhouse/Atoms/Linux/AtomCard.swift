#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomCard<Content: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: CardProps
    package var common: AtomCommon
    package let onPress: () -> Void
    package let onMenu: (String) -> Void
    /// Told as the pointer enters and leaves the whole card, as on macOS.
    private var pointerChanged: ((Bool) -> Void)?
    @PHViewBuilder package var content: () -> Content

    package init(props: CardProps = CardProps(), common: AtomCommon = AtomCommon(), onPress: @escaping () -> Void,
                 onMenu: @escaping (String) -> Void, onHover: ((Bool) -> Void)? = nil, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onPress = onPress
        self.onMenu = onMenu
        self.pointerChanged = onHover
        self.content = content
    }

    private var buttonCommon: AtomCommon {
        var button = common
        // The panel applies the card inset inside its painted border.
        button.padding = nil
        button.help = common.help ?? ""
        return button
    }

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.card).cardDragText(props.dragText)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        if let pointerChanged {
            pressable.phOnHover(perform: pointerChanged)
        } else {
            pressable
        }
    }

    private var pressable: some PHView {
        AtomButton(props: ButtonProps(style: "plain"), common: buttonCommon, action: onPress) {
            AtomPanel(
                // Opaque, as macOS fills a card with the window background; the panel's default
                // 5% fill let the column's tint (Waiting Response's purple) show through.
                props: PanelProps(fill: "window", fillOpacity: 1, cornerRadius: 12, stroke: "primary", strokeOpacity: 0.07, align: "leading"),
                common: AtomCommon(fillWidth: common.fillWidth, padding: common.padding ?? CardProps.defaultPadding),
                content: content
            )
        }
        .phGtkContextMenu(props.menu ?? [], taskID: diagnosticTaskID, diagnosticID: common.diagnosticID, onSelect: onMenu)
        .overlay(alignment: .leading) {
            if let fraction = props.meter { meter(fraction) }
        }
    }

    /// The card's leading-edge meter (a running task's CPU use), as macOS draws it: a faint
    /// track along the card's edge, filled from the bottom by `fraction`. macOS reveals a
    /// green-to-red gradient up to the fill's top; GTK draws the fill in the gradient's color at
    /// that height, so a low reading stays green and a full one reads red.
    private func meter(_ fraction: Double) -> some PHView {
        let filled = min(1, max(0, fraction))
        let stops = CPUUsageHeatmap.gradientStops
        let bottom = stops[0], top = stops[stops.count - 1]
        let fill = PHColor(hue: bottom.hue + (top.hue - bottom.hue) * filled,
                           saturation: bottom.saturation, brightness: bottom.brightness)
        let track = PHColor(hue: bottom.hue, saturation: bottom.saturation, brightness: bottom.brightness, opacity: 0.15)
        return PHGeometryReader { proxy in
            PHVStack(spacing: 0) {
                PHSpacer(minLength: 0)
                // Rounded ends, as macOS clips the meter to the card's corner shape, which a
                // 4-point-wide strip rounds to half its width.
                PHRoundedRectangle(cornerRadius: 2).fill(fill)
                    .frame(width: 4, height: proxy.size.height.isFinite ? proxy.size.height * filled : 0)
            }
            .frame(width: 4, height: proxy.size.height.isFinite ? proxy.size.height : 0)
            .background(PHRoundedRectangle(cornerRadius: 2).fill(track))
        }
        .frame(width: 4)
        .padding(.vertical, 1)
        .allowsHitTesting(false)
        .phAccessibility(AtomCommon(testID: props.meterTestID, label: props.meterLabel))
    }
}
#endif
