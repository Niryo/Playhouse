// Build the renderer, app-owned runtime and CLI together before signing.
const { copyFileSync, writeFileSync, mkdirSync } = require('node:fs')
const { join, resolve } = require('node:path')
const from = resolve('.')
const filter = ['playhouse-cli']
const testIdentity = process.env.PLAYHOUSE_ELECTRON_TEST_ID
if (testIdentity !== undefined && !/^[A-Za-z0-9.-]+\.e2e\.[A-Za-z0-9.-]+$/.test(testIdentity)) {
  throw Error('PLAYHOUSE_ELECTRON_TEST_ID must be a test identity containing .e2e.')
}
const version = process.env.PLAYHOUSE_VERSION || require('./package.json').version
if (!/^\d+\.\d+\.\d+$/.test(version)) throw Error(`PLAYHOUSE_VERSION must be x.y.z, not ${version}`)
const build = process.env.PLAYHOUSE_BUILD_NUMBER || version
const stable = process.env.PLAYHOUSE_RELEASE_CHANNEL === 'stable'
const commit = process.env.PLAYHOUSE_GIT_COMMIT
if (commit !== undefined && !/^[0-9a-f]{40}$/.test(commit)) throw Error('PLAYHOUSE_GIT_COMMIT must be a full commit hash')
if (stable && testIdentity) throw Error('A test build is never a stable release')
const primary = stable && process.platform === 'darwin'
const appId = primary ? 'com.playhouse.app' : testIdentity || 'com.playhouse.electron'
const applicationIdentifier = primary ? appId : testIdentity || 'com.playhouse.app.worktree.we1ec700000000001'

module.exports = {
  appId,
  productName: 'Playhouse',
  copyright: 'Copyright © 2026 Playhouse',
  // The node_modules electron install's runtime, so a build downloads nothing.
  electronDist: 'node_modules/electron/dist',
  // node-pty ships its Electron prebuilds (node-pty-helper.mjs fixes their spawn helper's mode).
  npmRebuild: false,
  buildVersion: build,
  extraMetadata: { version, playhousePrimary: primary, ...(testIdentity ? { playhouse: { testIdentity } } : {}) },
  icon: resolve('../Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png'),
  // The atom snapshot canvas is a development tool, not part of the app.
  files: ['out/main/**', 'out/preload/**', 'out/renderer/**', '!out/renderer/snapshot.html', '!out/renderer/assets/snapshot-*',
    // Neither macOS nor Linux uses the Windows terminal backend.
    '!node_modules/node-pty/prebuilds/win32-*/**', '!node_modules/node-pty/deps/winpty/**'],
  // The terminal's node-pty runs its native addon and macOS spawn helper from real files.
  asarUnpack: ['node_modules/node-pty/**'],
  extraResources: [
    { from: resolve('out/runtime'), to: 'runtime' },
    { from: resolve('../Playhouse/Resources/PluginRuntime'), to: 'PluginRuntime' }
  ],
  afterPack: ({ electronPlatformName, appOutDir }) => {
    const resources = electronPlatformName === 'darwin' ? join(appOutDir, 'Playhouse.app/Contents/Resources') : join(appOutDir, 'resources')
    if(electronPlatformName==='darwin') {
      // The installed Swift updater requires both signed binaries and runs
      // playhouse-daemon --version before it will commit the replacement.
      if (primary) copyFileSync(join(resources, '../MacOS/playhouse-cli'), join(resources, '../MacOS/playhouse-daemon'))
      const directory=join(resources,'../Library/LaunchAgents')
      mkdirSync(directory,{recursive:true})
      const label=appId+'.scheduler'
      writeFileSync(join(directory,label+'.plist'),`<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>${label}</string>
  <key>BundleProgram</key><string>Contents/MacOS/playhouse-cli</string>
  <key>ProgramArguments</key><array><string>playhouse-cli</string><string>schedule</string><string>tick</string></array>
  <key>StartInterval</key><integer>60</integer>
</dict></plist>`)
    }
    if (stable) writeFileSync(join(resources, "app-update.yml"), "updaterCacheDirName: playhouse-updater\n")
    writeFileSync(join(resources, 'runtime/cli/identity.json'), JSON.stringify({
      bundleIdentifier: applicationIdentifier, version, build, commit: commit ?? '', channel: stable ? 'stable' : 'development'
    }))
  },
  linux: {
    // The Linux release is the playhouse-electron .deb that scripts/linux/build-electron-deb.sh lays
    // out in /usr/lib/playhouse-electron for the package installer; the AppImage is not an update channel.
    target: 'AppImage',
    executableName: 'playhouse-electron',
    category: 'Development',
    extraResources: [{ from, to: 'bin', filter }]
  },
  mac: {
    electronLanguages: ['en'],
    target: ['zip', 'dmg'],
    identity: process.env.PLAYHOUSE_ELECTRON_SIGNING_IDENTITY || '-',
    // Hardened runtime needs notarization, which these self-signed releases don't have (see
    // docs/release-system.md); the native release is signed the same way.
    hardenedRuntime: false,
    gatekeeperAssess: false,
    extendInfo: {
      // Only the display name: Electron finds its helper apps by CFBundleName
      // ("<CFBundleName> Helper.app"), so that stays the product name.
      CFBundleDisplayName: 'Playhouse',
      ...(testIdentity ? { PlayhouseStoreCompatibilityVersion: '2', PlayhouseSourceWorktree: resolve('..') } : {}),
      PlayhouseApplicationBundleIdentifier: applicationIdentifier,
      PlayhouseReleaseFeedAsset: 'playhouse-release.json',
      ...(stable ? { PlayhouseReleaseChannel: 'stable' } : {}),
      ...(commit ? { PlayhouseGitCommit: commit } : {})
    },
    extraFiles: [{ from: resolve('out/bin'), to: 'MacOS', filter }],
  },
  dmg: { title: 'Playhouse ${version}' }
}
