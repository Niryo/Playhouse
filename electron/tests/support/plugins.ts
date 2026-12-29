/**
 * Installed-plugin fixtures for the plugin cases (PlayhouseUITestSupport01.writeInstalledPlugin
 * and the plugin sources in PlayhouseUITests.swift): a plugin folder under the profile's real
 * `<data directory>/plugins`, which `plugin refresh` and the window read as the native app does.
 */
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Locator } from '@playwright/test'
import type { Playhouse } from './playhouse'

export const pluginsFolder = (playhouse: Playhouse) => join(playhouse.dataDirectory, 'plugins')

export type InstalledPlugin = {
  placement?: string; presentation?: string; name?: string; icon?: string
  commands?: Record<string, unknown>[]; extra?: Record<string, unknown>
}

/** Writes `<plugins>/<id>/plugin.json` (and `index.js` when `source` is given). */
export function writeInstalledPlugin(playhouse: Playhouse, id: string, source: string | undefined, options: InstalledPlugin = {}) {
  const folder = join(pluginsFolder(playhouse), id)
  mkdirSync(folder, { recursive: true })
  const manifest: Record<string, unknown> = {
    id, name: options.name ?? id.split('-').map(part => part.charAt(0).toUpperCase() + part.slice(1)).join(' '),
    icon: options.icon ?? 'puzzlepiece.extension', placement: options.placement ?? 'composerActions', presentation: options.presentation ?? 'popover',
    ...(options.commands ? { commands: options.commands } : {}), ...(options.extra ?? {})
  }
  writeFileSync(join(folder, 'plugin.json'), JSON.stringify(manifest))
  if (source !== undefined) writeFileSync(join(folder, 'index.js'), source)
  return folder
}

/** `plugin refresh`, returning its plugins. */
export function refreshPlugins(playhouse: Playhouse): { id: string; valid: boolean; builtIn?: boolean; enabled?: boolean; errors?: string[] }[] {
  return playhouse.cli<{ plugins: any[] }>('plugin', 'refresh').plugins
}

/** A plugin Text atom's text (pluginText): its accessibility label, else its text. */
export async function pluginText(locator: Locator): Promise<string> {
  return (await locator.getAttribute('aria-label')) ?? (await locator.innerText()).trim()
}

/** Clicks an application menu item by its ID (the Plugins menu's items are `plugin-<id>-<action>`). */
export async function clickPluginMenuItem(app: ElectronApplication, itemID: string) {
  await app.evaluate(({ BrowserWindow, Menu }, id) => {
    const item = Menu.getApplicationMenu()?.getMenuItemById(id)
    if (!item) throw Error(`No menu item ${id}`)
    const window = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0]
    item.click(undefined, window, window?.webContents)
  }, itemID)
}

/** The application menu item's label, enabled and checked state, or undefined when it is missing. */
export async function pluginMenuItem(app: ElectronApplication, itemID: string) {
  return app.evaluate(({ Menu }, id) => {
    const item = Menu.getApplicationMenu()?.getMenuItemById(id)
    return item ? { label: item.label, enabled: item.enabled, checked: item.checked, visible: item.visible } : undefined
  }, itemID)
}

/** The labels of the Plugins menu's top-level items, in order. */
export async function pluginsMenuLabels(app: ElectronApplication): Promise<string[]> {
  return app.evaluate(({ Menu }) => {
    const menu = Menu.getApplicationMenu()?.items.find(item => item.label === 'Plugins')?.submenu
    return menu ? menu.items.map(item => item.type === 'separator' ? '—' : item.label) : []
  })
}

/** PlayhouseUITests.pluginContextSource: the context probe every placement case installs. */
export const pluginContextSource = `function Context() {
  var props = Playhouse.useProps();
  var state = React.useState("idle");
  function report(promise, label) {
    promise.then(function () { state[1](label + ": ok"); }, function (error) { state[1](label + ": " + error.code); });
  }
  var task = props.task;
  var composer = props.composer;
  return h(Stack, { spacing: 6, align: "leading" },
    h(Text, { testID: "plugin-placement" }, props.plugin.placement),
    h(Text, { testID: "plugin-version" }, String(props.plugin.version)),
    h(Text, { testID: "plugin-task" }, task ? task.title : "no task"),
    h(Text, { testID: "plugin-repositories" }, props.repositories ? props.repositories.map(function (r) { return r.repositoryPath.split("/").pop(); }).join(",") : "no repositories"),
    h(Text, { testID: "plugin-draft" }, composer ? composer.draft : "no composer"),
    h(Text, { testID: "plugin-selection" }, composer ? composer.selection.text : "no selection"),
    h(Text, { testID: "plugin-status" }, state[0]),
    h(Button, { testID: "plugin-rename", onPress: function () {
      Playhouse.bridge("task.rename", { taskID: task.id, title: "Renamed by plugin" })
        .then(function (result) { state[1]("renamed: " + result.title); });
    } }, h(Text, null, "Rename")),
    composer ? h(Button, { testID: "plugin-question", onPress: function () {
      report(Playhouse.ui.confirm({ title: "Replace selection?", message: "Confirm in this popover.", confirm: "Replace" }), "asked");
    } }, h(Text, null, "Ask")) : null,
    h(Button, { testID: "plugin-upper", onPress: function () {
      Playhouse.ui.composer.replaceSelection(composer.selection.text.toUpperCase());
    } }, h(Text, null, "Uppercase")),
    h(Button, { testID: "plugin-count", onPress: function () {
      Playhouse.bridge("task.list", {}).then(function (result) { state[1]("tasks: " + result.tasks.length); }, function (error) { state[1]("count: " + error.code + " " + error.message); });
    } }, h(Text, null, "Count")),
    h(Button, { testID: "plugin-set-draft", onPress: function () { report(Playhouse.ui.composer.setDraft("fresh draft"), "setDraft"); } }, h(Text, null, "Set draft")),
    h(Button, { testID: "plugin-insert", onPress: function () { report(Playhouse.ui.composer.insertText("!"), "insert"); } }, h(Text, null, "Insert")),
    h(Button, { testID: "plugin-focus", onPress: function () { report(Playhouse.ui.composer.focus(), "focus"); } }, h(Text, null, "Focus")),
    h(Button, { testID: "plugin-recursive", onPress: function () { report(Playhouse.bridge("plugin.render", { page: "Text" }), "render"); } }, h(Text, null, "Render")),
    h(Button, { testID: "plugin-open", onPress: function () {
      Playhouse.bridge("task.list", {}).then(function (result) { return Playhouse.ui.openTask(result.tasks[0].id); });
    } }, h(Text, null, "Open")),
    h(Button, { testID: "plugin-close", onPress: function () { Playhouse.ui.close(); } }, h(Text, null, "Close")));
}
Playhouse.render(h(Context));
`
