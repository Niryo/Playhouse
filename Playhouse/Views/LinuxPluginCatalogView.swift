#if os(Linux)
import Foundation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

@MainActor
package struct LinuxPluginCatalogView: PHView {
    package let onClose: () -> Void
    @PHState private var selected: AtomType = .stack

    // A page can use more atom types than the one it demonstrates. Check the
    // initial preview from the installed bundle once per process.
    private static let availablePages = AtomType.allCases.filter { atom in
        guard AtomRegistry.builders[atom.rawValue] != nil,
              let page = catalogPage(atom.rawValue),
              let runtime = try? PluginRuntime(source: page.source, sourceName: atom.rawValue + ".js",
                                               props: page.props, timers: .manual) else { return false }
        let nodes = runtime.tree.root.children
        return runtime.errors.isEmpty && !nodes.isEmpty && AtomRegistry.unsupportedTypes(in: nodes).isEmpty
    }

    private var currentPage: AtomType? {
        Self.availablePages.contains(selected) ? selected : Self.availablePages.first
    }

    package init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 0, align: "top"),
                  common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "topLeading")) {
            sidebar
            AtomDivider()
            if let currentPage {
                PHForEach([currentPage], id: \.rawValue) { atom in
                    AtomScroll(common: AtomCommon(testID: "plugin-catalog-scroll", fillWidth: true, fillHeight: true)) {
                        AtomCatalogPage(atom: atom)
                    }
                }
            } else {
                AtomText(props: TextProps(text: "The Plugin Catalog is unavailable."), common: AtomCommon(padding: 24))
            }
        }
    }

    private var sidebar: some PHView {
        AtomStack(
            props: StackProps(spacing: 4, align: "leading", fill: "primary", fillOpacity: 0.025),
            common: AtomCommon(width: 182, fillHeight: true, frameAlign: "topLeading", padding: 12)
        ) {
            AtomButton(common: AtomCommon(testID: "plugin-catalog-close", label: "Close Plugin Catalog"), action: onClose) {
                AtomLabel(props: LabelProps(text: "Back", icon: PHIcon.chevronBackward.name, size: 12))
            }
            AtomText(props: TextProps(text: "Atoms", size: 11, weight: "semibold", color: "secondary"),
                     common: AtomCommon(paddingX: 8, paddingY: 4))
            AtomScroll(props: ScrollProps(spacing: 0)) {
                PHForEach(Self.availablePages, id: \.rawValue) { atom in
                    let isSelected = currentPage == atom
                    AtomButton(
                        props: ButtonProps(selected: isSelected),
                        common: AtomCommon(testID: "plugin-catalog-atom-\(atom.rawValue)", label: atom.rawValue, fillWidth: true),
                        action: { selected = atom }
                    ) {
                        AtomStack(
                            props: StackProps(align: "leading", fill: isSelected ? "accent" : "clear", cornerRadius: 5),
                            common: AtomCommon(fillWidth: true, paddingX: 8, paddingY: 6)
                        ) {
                            AtomText(props: TextProps(text: atom.rawValue, size: 13, color: isSelected ? "white" : "primary", lineLimit: 1))
                        }
                    }
                }
            }
        }
    }

}

#endif
