import Foundation
import PlayhouseCore
import PlayhouseAtoms
import PlayhouseUI
import PlayhouseViews

/// The app bar's Plugins menu, as macOS's menu-bar `PluginsMenuContent`: Add Plugin mode, the
/// Plugin Catalog, the built-in plugins with Enable or Disable, each installed plugin with its
/// placement, its first error, Enable or Disable, Edit, Delete and a disabled Settings, each
/// unsaved plugin with Edit and Delete, and Reload Plugins. Each plugin is a submenu led by its
/// icon, as on macOS.
struct LinuxPluginsMenu: PHView {
    let registry: PluginRegistry
    let openCatalog: () -> Void
    @PHAppStorage(WorkspaceSettings.pluginAddModeKey, store: WorkspaceSettings.preferencesStore) private var isAddModeOn = false

    var body: some PHView {
        PHGtkMenuTree(title: "Plugins", testID: "plugins-menu", sections: sections, onSelect: perform)
    }

    private var sections: [PHMenuTreeSection] {
        var sections = [PHMenuTreeSection(entries: [
            .init(id: "add-mode", title: "Add Plugin Mode", testID: "plugins-menu-add-mode",
                  help: "Show where a new plugin's button can go", kind: .toggle(isOn: isAddModeOn)),
            .init(id: "catalog", title: "Plugin Catalog", testID: "open-plugin-catalog", help: "Open the Plugin Catalog"),
        ])]
        if !registry.builtInPlugins.isEmpty {
            sections.append(.init(title: "Built-in Plugins", entries: registry.builtInPlugins.map { pluginMenu($0, installed: false) }))
        }
        if !registry.installedPlugins.isEmpty {
            sections.append(.init(title: "Installed Plugins", entries: registry.installedPlugins.map { pluginMenu($0, installed: true) }))
        }
        // An unfinished authoring session has a conversation and no plugin folder.
        let unsaved = registry.authoringSessions.compactMap { session -> PHMenuTreeEntry? in
            guard let pluginID = session.authoredPluginID, !registry.plugins.contains(where: { $0.id == pluginID }) else { return nil }
            let placement = session.pluginPlacement.flatMap(PluginPlacement.init(rawValue:))?.title ?? session.pluginPlacement ?? ""
            return .init(id: "unsaved:\(pluginID)", title: "\(session.title) — \(placement) (Unsaved)", icon: .squareDashed, kind: .submenu([.init(entries: [
                .init(id: "edit:\(pluginID)", title: "Edit…", testID: "plugins-menu-edit-\(pluginID)", help: "Open this plugin's editor"),
                .init(id: "delete-unsaved:\(pluginID)", title: "Delete…", testID: "plugins-menu-delete-\(pluginID)",
                      help: "Delete this unsaved plugin and its conversation"),
            ])]))
        }
        if !unsaved.isEmpty { sections.append(.init(title: "Unsaved Plugins", entries: unsaved)) }
        sections.append(.init(entries: [.init(id: "reload", title: "Reload Plugins", testID: "plugins-menu-reload", help: "Read the plugins folder again")]))
        return sections
    }

    private func pluginMenu(_ plugin: PluginRecord, installed: Bool) -> PHMenuTreeEntry {
        let placement = plugin.hasSurface ? PluginPlacement(rawValue: plugin.placement)?.title ?? plugin.placement : PluginPresentation.headless.title
        var items: [PHMenuTreeEntry] = []
        if installed, let problem = plugin.errors.first {
            items.append(.init(id: "error:\(plugin.id)", title: problem, kind: .info))
        }
        items.append(.init(
            id: "enable:\(plugin.id)", title: plugin.enabled ? "Disable" : "Enable", testID: "plugins-menu-enable-\(plugin.id)",
            help: plugin.enabled ? "Hide this plugin and stop running it" : "Show and run this plugin again"
        ))
        if installed {
            items += [
                .init(id: "edit:\(plugin.id)", title: "Edit…", testID: "plugins-menu-edit-\(plugin.id)", help: "Open this plugin's editor"),
                .init(id: "delete:\(plugin.id)", title: "Delete…", testID: "plugins-menu-delete-\(plugin.id)", help: "Delete this plugin's folder"),
                .init(id: "settings:\(plugin.id)", title: "Settings…", testID: "plugins-menu-settings-\(plugin.id)",
                      help: "Plugin settings are not available yet", disabled: true),
            ]
        }
        return .init(id: "plugin:\(plugin.id)", title: "\(plugin.name) — \(placement)\(plugin.enabled ? "" : " (Disabled)")",
                     icon: plugin.valid ? PHIcon(named: plugin.icon) : .exclamationmarkTriangle, testID: "plugins-menu-plugin-\(plugin.id)",
                     kind: .submenu([.init(entries: items)]))
    }

    private func perform(_ id: String) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        let action = parts[0], pluginID = parts.count > 1 ? parts[1] : ""
        switch action {
        case "add-mode": PluginRegistry.setAddMode(!isAddModeOn)
        case "catalog": openCatalog()
        case "reload": Task { await registry.reload() }
        case "enable":
            guard let plugin = registry.plugins.first(where: { $0.id == pluginID }) else { return }
            Task { @MainActor in
                do { try await registry.setEnabled(plugin.id, !plugin.enabled) } catch { Platform.services.showErrorAlert(error) }
            }
        case "edit": PluginManagement.edit(pluginID, registry: registry)
        case "delete":
            guard let plugin = registry.plugins.first(where: { $0.id == pluginID }) else { return }
            PluginManagement.confirmDelete(plugin.id, name: plugin.name, detail: "Its folder is removed: \(plugin.folder)", registry: registry)
        case "delete-unsaved":
            let name = registry.authoringSessions.first { $0.authoredPluginID == pluginID }?.title ?? pluginID
            PluginManagement.confirmDelete(pluginID, name: name, detail: "It was never saved. Its draft and editor conversation are removed.", registry: registry)
        default: break
        }
    }
}
