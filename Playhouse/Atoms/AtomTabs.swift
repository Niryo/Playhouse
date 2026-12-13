import Foundation
import PlayhouseCore
import PlayhouseUI

/// Pages shown one at a time, chosen from a row of tabs, each an icon above its title: the
/// Settings window's General and System Prompts. On macOS it is SwiftUI's tab view, which a
/// Settings window draws as its toolbar (and titles the window after the chosen tab); GTK has
/// no such window chrome, so there the same row is built from Button, Stack, Icon and Text atoms
/// above a Divider, the chosen tab in the accent color on a light rounded fill. It is native
/// only: plugins compose their own tab rows from those atoms.
package struct AtomTabs<Content: PHView>: PHView {
    package struct Tab: Identifiable, Equatable {
        package let id: String
        package let title: String
        package let icon: String

        package init(id: String, title: String, icon: String) {
            self.id = id
            self.title = title
            self.icon = icon
        }
    }

    package let tabs: [Tab]
    /// On GTK, its `testID` names the column and prefixes each tab's (`<testID>-tab-<id>`). macOS's
    /// toolbar tabs are AppKit's, reached by their titles, so it takes no common props there.
    package var common = AtomCommon()
    @PHViewBuilder package var content: (String) -> Content
    #if os(Linux)
    @PHState private var selection: String?
    #endif

    package var body: some PHView {
        #if os(Linux)
        let selected = selection ?? tabs.first?.id ?? ""
        AtomStack(props: StackProps(spacing: 0), common: AtomCommon(testID: common.testID, fillWidth: true, fillHeight: true, frameAlign: "top")) {
            AtomStack(props: StackProps(axis: "h", spacing: 2), common: AtomCommon(testID: common.testID.map { "\($0)-bar" }, paddingY: 5)) {
                PHForEach(tabs) { tab in
                    tabButton(tab, isSelected: tab.id == selected)
                }
            }
            AtomDivider()
            content(selected)
        }
        #else
        PHTabView {
            PHForEach(tabs) { tab in
                content(tab.id)
                    .tabItem { AtomLabel(props: LabelProps(text: tab.title, icon: tab.icon)) }
            }
        }
        #endif
    }

    #if os(Linux)
    /// One tab as macOS's Settings toolbar draws it: a 20-point symbol over an 11-point title,
    /// in a 54-point-wide rounded cell that the chosen tab fills lightly.
    private func tabButton(_ tab: Tab, isSelected: Bool) -> some PHView {
        let color = isSelected ? "accent" : "secondary"
        return AtomButton(
            props: ButtonProps(style: "plain", selected: isSelected, title: tab.title),
            common: AtomCommon(testID: common.testID.map { "\($0)-tab-\(tab.id)" }, label: tab.title, value: isSelected ? "selected" : nil),
            action: { selection = tab.id }
        ) {
            AtomStack(
                props: StackProps(spacing: 3, fill: isSelected ? "primary" : nil, fillOpacity: isSelected ? 0.08 : nil, cornerRadius: 6),
                common: AtomCommon(minWidth: 54, paddingX: 6, paddingY: 5)
            ) {
                AtomIcon(props: IconProps(name: tab.icon, size: 18, color: color))
                AtomText(props: TextProps(text: tab.title, size: 11, color: color, lineLimit: 1))
            }
        }
    }
    #endif

    package init(tabs: [Tab], common: AtomCommon = AtomCommon(), @PHViewBuilder content: @escaping (String) -> Content) {
        self.tabs = tabs
        self.common = common
        self.content = content
    }
}
