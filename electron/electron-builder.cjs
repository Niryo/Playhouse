const { accessSync, constants } = require('node:fs')
const { resolve } = require('node:path')
const from = resolve(process.env.PLAYHOUSE_BIN)
const filter = ['playhouse-daemon', 'playhouse-cli']
for (const name of filter) accessSync(resolve(from, name), constants.X_OK)

module.exports = {
  appId: 'com.playhouse.electron',
  productName: 'Playhouse',
  icon: resolve('../Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png'),
  // The atom snapshot canvas is a development tool, not part of the app.
  files: ['out/main/**', 'out/preload/**', 'out/renderer/**', '!out/renderer/snapshot.html', '!out/renderer/assets/snapshot-*'],
  // The terminal's node-pty runs its native addon and macOS spawn helper from real files.
  asarUnpack: ['node_modules/node-pty/**'],
  linux: {
    target: 'AppImage',
    extraResources: [{ from, to: 'bin', filter }, { from: resolve(from, 'PluginRuntime'), to: 'bin/PluginRuntime' }]
  },
  mac: {
    target: 'dmg',
    extendInfo: { PlayhouseApplicationBundleIdentifier: 'com.playhouse.app.worktree.we1ec700000000001' },
    extraFiles: [{ from, to: 'MacOS', filter }],
    // The daemon reads catalog pages and the plugin runtime from the app's Resources.
    extraResources: [{ from: resolve(from, '../Resources/PluginRuntime'), to: 'PluginRuntime' }]
  }
}
