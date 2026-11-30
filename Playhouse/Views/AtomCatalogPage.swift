import Foundation
import PlayhouseCore
import PlayhouseAtoms
import PlayhouseUI

@MainActor
func catalogPage(_ page: String) -> (source: String, props: [String: PluginValue])? {
    catalogValue(page) { try PluginRenderCommand.catalogPage(page, resources: PluginRuntime.bundledResources) }
}

/// A page's bundled script or decoded sample. A page that cannot load renders
/// only its title, so the reason goes to diagnostics.
@MainActor
func catalogValue<Value>(_ page: String, _ load: () throws -> Value) -> Value? {
    do {
        return try load()
    } catch {
        var fields = PlayhouseDiagnostics.errorFields(error)
        fields["page"] = page
        fields["error"] = String(describing: error)
        PlayhouseDiagnostics.record("plugin.catalog.page_failed", fields: fields)
        return nil
    }
}

/// A catalog page: its title, then its content, inset 24 and as wide as the detail.
@MainActor
func catalogPageColumn<Content: PHView>(_ title: String, @PHViewBuilder content: @escaping () -> Content) -> some PHView {
    AtomStack(props: StackProps(spacing: 18, align: "leading"), common: AtomCommon(fillWidth: true, paddingX: 24, paddingY: 24)) {
        AtomText(props: TextProps(text: title, size: 17, weight: "semibold"), common: AtomCommon(testID: "plugin-catalog-title"))
        content()
    }
}

struct AtomCatalogPage: PHView {
    let atom: AtomType

    var body: some PHView {
        catalogPageColumn(atom.rawValue) {
            if let page = catalogPage(atom.rawValue) {
                AtomStack(
                    props: StackProps(align: "leading", group: true, fill: "primary", fillOpacity: 0.04, cornerRadius: 10),
                    common: AtomCommon(testID: "plugin-catalog-surface", fillWidth: true, paddingX: 16, paddingY: 16)
                ) {
                    PluginSurface(source: page.source, name: "\(atom.rawValue).js", props: page.props)
                }
            }
            AtomStack(props: StackProps(spacing: 4, align: "leading")) {
                AtomText(props: TextProps(text: "Props", size: 13, weight: "bold"))
                AtomText(
                    props: TextProps(text: atom.propKeys.isEmpty ? "none of its own" : atom.propKeys.sorted().joined(separator: ", "), size: 11, design: "monospaced"),
                    common: AtomCommon(testID: "plugin-catalog-props")
                )
                if !atom.events.isEmpty {
                    AtomText(props: TextProps(text: "Events: \(atom.events.sorted().joined(separator: ", "))", size: 11, design: "monospaced"))
                }
                AtomText(props: TextProps(text: "Every atom also takes: \(AtomCommon.keys.sorted().joined(separator: ", "))", size: 11, color: "secondary"))
            }
        }
    }
}
