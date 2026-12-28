// Packages the Electron app around the Swift CLI and daemon in PLAYHOUSE_BIN (see README.md,
// "Packaging and updates"). The environment chooses what is built:
//
//   PLAYHOUSE_BIN                         the folder with playhouse-cli and playhouse-daemon
//   PLAYHOUSE_VERSION, PLAYHOUSE_BUILD_NUMBER
//                                         the version and build the bundle reports (package.json's otherwise)
//   PLAYHOUSE_GIT_COMMIT                  the commit `playhouse-cli version` reports (PlayhouseGitCommit)
//   PLAYHOUSE_RELEASE_CHANNEL=stable      a release build, which checks for and installs updates;
//                                         any other build is a development build that never does
//   PLAYHOUSE_ELECTRON_TEST_ID            a test build: the DEBUG test identity (with .e2e.) the
//                                         bundle, its CLI and its daemon run as, so it honors a test's
//                                         temporary profile, feed and bridge service (Playwright's
//                                         update cases build one, tests/support/packaged.ts)
//   PLAYHOUSE_ELECTRON_SIGNING_IDENTITY   the certificate to sign with; ad hoc ("-") otherwise
//
// The bundle is "Playhouse Electron.app" with its own bundle identifier, data folder and release
// feed (PlayhouseReleaseFeedAsset), so it installs beside the native Playhouse.app and neither
// replaces the other or reads the other's releases.
const { execFileSync } = require('node:child_process')
const { accessSync, constants } = require('node:fs')
const { join, resolve } = require('node:path')
const from = resolve(process.env.PLAYHOUSE_BIN)
const filter = ['playhouse-daemon', 'playhouse-cli']
for (const name of filter) accessSync(resolve(from, name), constants.X_OK)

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
/** The release identity: the macOS app's worktree identity, isolated from the native app's store. */
const applicationIdentifier = testIdentity || 'com.playhouse.app.worktree.we1ec700000000001'

const appId = testIdentity || 'com.playhouse.electron'

module.exports = {
  appId,
  productName: 'Playhouse Electron',
  copyright: 'Copyright © 2026 Playhouse',
  // The node_modules electron install's runtime, so a build downloads nothing.
  electronDist: 'node_modules/electron/dist',
  // node-pty ships its Electron prebuilds (node-pty-helper.mjs fixes their spawn helper's mode).
  npmRebuild: false,
  buildVersion: build,
  extraMetadata: { version, ...(testIdentity ? { playhouse: { testIdentity } } : {}) },
  icon: resolve('../Playhouse/Assets.xcassets/AppIcon.appiconset/AppIcon.png'),
  // The atom snapshot canvas is a development tool, not part of the app.
  files: ['out/main/**', 'out/preload/**', 'out/renderer/**', '!out/renderer/snapshot.html', '!out/renderer/assets/snapshot-*'],
  // The terminal's node-pty runs its native addon and macOS spawn helper from real files.
  asarUnpack: ['node_modules/node-pty/**'],
  // Before signing: the scheduler LaunchAgent, which the bundled daemon registers as the native app's does.
  afterPack: ({ electronPlatformName, appOutDir }) => {
    if (electronPlatformName !== 'darwin') return
    execFileSync('python3', [resolve('../scripts/write-scheduler-agent.py'), join(appOutDir, 'Playhouse Electron.app/Contents'), appId], { stdio: 'inherit' })
  },
  linux: {
    // The Linux release is the playhouse-electron .deb that scripts/linux/build-electron-deb.sh lays
    // out in /usr/lib/playhouse-electron for the package installer; the AppImage is not an update channel.
    target: 'AppImage',
    executableName: 'playhouse-electron',
    category: 'Development',
    extraResources: [{ from, to: 'bin', filter }, { from: resolve(from, 'PluginRuntime'), to: 'bin/PluginRuntime' }]
  },
  mac: {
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
      PlayhouseApplicationBundleIdentifier: applicationIdentifier,
      PlayhouseReleaseFeedAsset: 'playhouse-electron-release.json',
      ...(stable ? { PlayhouseReleaseChannel: 'stable' } : {}),
      ...(commit ? { PlayhouseGitCommit: commit } : {})
    },
    extraFiles: [{ from, to: 'MacOS', filter }],
    // The daemon reads catalog pages and the plugin runtime from the app's Resources.
    extraResources: [{ from: resolve(from, '../Resources/PluginRuntime'), to: 'PluginRuntime' }]
  },
  dmg: { title: 'Playhouse ${version}' }
}
