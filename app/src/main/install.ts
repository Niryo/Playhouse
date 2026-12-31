import { autoUpdater as nativeUpdater } from 'electron'
import { createReadStream } from 'node:fs'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { randomUUID } from 'node:crypto'
import { pipeline } from 'node:stream'

interface Candidate { version: string; file: string; sha512: string; size: number }

// Bridge the signed Playhouse feed to electron-updater without fetching a second
// mutable release manifest. Serve only this verified archive, for one install.
export async function install({ version, file, sha512, size }: Candidate) {
  const { autoUpdater } = await import('electron-updater')
  const root = '/' + randomUUID() + '/'
  const url = 'Playhouse-' + version + '.zip'
  const manifest = JSON.stringify({ version, files: [{ url, size, sha512 }], path: url, sha512 })
  const server = createServer((request, response) => {
    const name = request.url?.split('?')[0]
    if (name === root + 'latest-mac.yml') response.end(manifest)
    else if (name === root + url) {
      response.writeHead(200, { 'Content-Length': size, 'Content-Type': 'application/zip' })
      pipeline(createReadStream(file), response, () => {})
    } else response.writeHead(404).end()
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  try {
    const address = server.address()
    if (!address || typeof address === 'string') throw Error('Missing update port')
    autoUpdater.autoDownload = false
    autoUpdater.autoInstallOnAppQuit = false
    autoUpdater.disableDifferentialDownload = true
    autoUpdater.setFeedURL({ provider: 'generic', url: 'http://127.0.0.1:' + address.port + root })
    const offer = await autoUpdater.checkForUpdates()
    if (!offer?.isUpdateAvailable || offer.updateInfo.version !== version) throw Error('Release version mismatch')
    await autoUpdater.downloadUpdate()
    // downloadUpdate prepares MacUpdater's proxy. Squirrel still needs to
    // fetch and validate the bundle. Surface failures to the install journal.
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => finish(Error('Update validation timed out')), 300_000)
      function unavailable() { finish(Error('Native updater rejected the release')) }
      function ready() { finish() }
      function finish(error?: unknown) {
        clearTimeout(timer)
        nativeUpdater.off('error', finish)
        nativeUpdater.off('update-not-available', unavailable)
        nativeUpdater.off('update-downloaded', ready)
        if (error) reject(error)
        else resolve()
      }
      nativeUpdater.once('error', finish)
      nativeUpdater.once('update-not-available', unavailable)
      nativeUpdater.once('update-downloaded', ready)
      try { nativeUpdater.checkForUpdates() } catch (error) { finish(error) }
    })
    autoUpdater.quitAndInstall()
  } finally { server.close() }
}
