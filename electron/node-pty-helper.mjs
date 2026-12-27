// node-pty 1.1.0 ships its macOS spawn-helper prebuilds without the execute bit, so every
// pty.spawn fails with "posix_spawnp failed" (microsoft/node-pty#670). Restore it after install.
import { chmodSync, existsSync, readdirSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

const root = dirname(createRequire(import.meta.url).resolve('node-pty/package.json'))
for (const directory of [join(root, 'prebuilds'), join(root, 'build')]) {
  if (!existsSync(directory)) continue
  for (const name of readdirSync(directory, { recursive: true })) {
    const path = join(directory, String(name))
    if (path.endsWith('spawn-helper') && statSync(path).isFile()) chmodSync(path, 0o755)
  }
}
