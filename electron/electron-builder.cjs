const { accessSync, constants } = require('node:fs')
const { resolve } = require('node:path')
const from = resolve(process.env.PLAYHOUSE_BIN)
const filter = ['playhouse-daemon', 'playhouse-cli']
for (const name of filter) accessSync(resolve(from, name), constants.X_OK)

module.exports = {
  appId: 'com.playhouse.electron',
  productName: 'Playhouse',
  icon: resolve('../Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png'),
  files: ['out/main/**', 'out/preload/**', 'out/renderer/**'],
  linux: {
    target: 'AppImage',
    extraResources: [{ from, to: 'bin', filter }]
  },
  mac: {
    target: 'dmg',
    extendInfo: { PlayhouseApplicationBundleIdentifier: 'com.playhouse.app.worktree.we1ec700000000001' },
    extraFiles: [{ from, to: 'MacOS', filter }]
  }
}
