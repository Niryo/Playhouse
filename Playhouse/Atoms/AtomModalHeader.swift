import PlayhouseCore
import PlayhouseUI

/// The app's standard modal header, composed of atoms: an optional accent
/// symbol, the title (19-point semibold rounded, as the Token Stats and
/// Rename Task sheets' are) over an optional secondary subtitle, and a close
/// button at the trailing edge when there is an `onClose`. A Modal with a `title` and an installed
/// plugin's surface both start with it. The title is `<idPrefix>-title` and
/// the close button `<idPrefix>-close`.
package struct AtomModalHeader: PHView {
    package let title: String
    package var subtitle: String?
    package var icon: String?
    package var titleSize: Double = 19
    package let idPrefix: String
    package let onClose: (() -> Void)?

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 10, align: "top"), common: AtomCommon(fillWidth: true)) {
            if let icon {
                AtomIcon(props: IconProps(name: icon, size: titleSize - 1, weight: "semibold", color: "accent"), common: AtomCommon(minWidth: titleSize + 5, minHeight: titleSize + 5))
            }
            // The title fills the row up to the close button, 8 points short of it, so it wraps
            // only when it must (GTK shared the room between the title and a spacer beside it).
            AtomStack(props: StackProps(spacing: 3, align: "leading"), common: AtomCommon(fillWidth: true, frameAlign: "leading", paddingTrailing: 8)) {
                AtomText(props: TextProps(text: title, size: titleSize, weight: "semibold", design: "rounded", lineLimit: 2), common: AtomCommon(testID: "\(idPrefix)-title"))
                if let subtitle {
                    AtomText(props: TextProps(text: subtitle, size: 12, color: "secondary", lineLimit: 2))
                }
            }
            if let onClose {
                AtomButton(props: ButtonProps(emphasis: 5), common: AtomCommon(testID: "\(idPrefix)-close", label: "Close \(title)", help: "Close"), action: onClose) {
                    AtomIcon(props: IconProps(name: PHIcon.xmark.name, size: 11, weight: "semibold", color: "secondary"), common: AtomCommon(width: 20, height: titleSize + 5))
                }
            }
        }
    }

    package init(title: String, subtitle: String? = nil, icon: String? = nil, titleSize: Double = 19, idPrefix: String, onClose: (() -> Void)?) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.titleSize = titleSize
        self.idPrefix = idPrefix
        self.onClose = onClose
    }
}
