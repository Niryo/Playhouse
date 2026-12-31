import { execFileSync } from 'node:child_process'
import { cpSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'

const out = 'out/runtime'
mkdirSync(out, { recursive: true })
for (const file of ['core', 'cli', 'transport.cjs']) cpSync('src/main/' + file, out + '/' + file, { recursive: true })
cpSync('../Playhouse/Resources/PluginRuntime', out + '/Resources/PluginRuntime', { recursive: true })
cpSync('profile.mjs', out + '/cli/profile.mjs')
if (process.platform === 'darwin') {
  mkdirSync('out/bin', { recursive: true })
  execFileSync('xcrun', ['clang', '-Wall', '-Werror', 'native/launcher.c', '-o', 'out/bin/playhouse-cli'], { stdio: 'inherit' })
  const include = process.env.NODE_INCLUDE_DIR || join(dirname(process.execPath), '../include/node')
  execFileSync("xcrun", ["clang", "-fobjc-arc", "-framework", "Foundation", "-framework", "ServiceManagement", "-bundle", "-undefined", "dynamic_lookup",
    "-I", include, "native/preferences.m", "-o", out + "/core/preferences.node"], { stdio: "inherit" })
  execFileSync('xcrun', ['clang', '-Wall', '-Werror', '-bundle', '-undefined', 'dynamic_lookup',
    '-I', include, 'native/peer.c', '-o', out + '/core/peer.node'], { stdio: 'inherit' })
} else if (process.platform==='linux') {
  const include = process.env.NODE_INCLUDE_DIR || join(dirname(process.execPath), '../include/node')
  execFileSync('cc', ['-Wall', '-Werror', '-shared', '-fPIC', '-I', include, 'native/peer.c', '-o', out + '/core/peer.node'], {stdio:'inherit'})
}

// Bundle the WebAssembly engine into the runtime, which runs outside app.asar.
const { build } = await import('esbuild')
await build({ entryPoints: ['src/main/core/script-engine.cjs'], platform: 'node', bundle: true,
  outfile: out + '/core/script-engine.cjs', target: 'node22' })
await build({ stdin: { contents: "module.exports = require('ws')", resolveDir: process.cwd() },
  platform: 'node', bundle: true, outfile: out + '/core/websocket.cjs', target: 'node22',
  external: ['bufferutil', 'utf-8-validate'] })
await build({ stdin: { contents: "module.exports = require('smol-toml')", resolveDir: process.cwd() },
  platform: 'node', bundle: true, outfile: out + '/core/toml.cjs', target: 'node22' })
await build({ stdin: { contents: "module.exports = require('ajv')", resolveDir: process.cwd() },
  platform: 'node', bundle: true, outfile: out + '/core/ajv.cjs', target: 'node22' })
cpSync('src/main/cli/index.cjs', out + '/cli/playhouse-cli')
