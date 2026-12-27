/**
 * The Image atom's pictures from http(s) and file URLs (AtomImageLoader): the renderer's content
 * security policy admits only data: pictures, so Electron main loads the URL and hands the window
 * the picture as a data URL, which the window caches by URL. Only a response that is a picture (a
 * PNG, JPEG, GIF, WebP, BMP, ICO or SVG by its bytes) within 20 MB comes back; anything else, a
 * refused connection or a missing file is null, which the atom shows as its placeholder.
 */
import { net } from 'electron'
import { readFile, stat } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

const maxBytes = 20 * 1024 * 1024

/** The picture's type from its first bytes, or undefined when it isn't one. */
function pictureType(bytes: Buffer): string | undefined {
  const starts = (...values: number[]) => values.every((value, index) => bytes[index] === value)
  if (starts(0x89, 0x50, 0x4e, 0x47)) return 'image/png'
  if (starts(0xff, 0xd8, 0xff)) return 'image/jpeg'
  if (starts(0x47, 0x49, 0x46, 0x38)) return 'image/gif'
  if (starts(0x52, 0x49, 0x46, 0x46) && bytes.subarray(8, 12).toString('latin1') === 'WEBP') return 'image/webp'
  if (starts(0x42, 0x4d)) return 'image/bmp'
  if (starts(0x00, 0x00, 0x01, 0x00)) return 'image/x-icon'
  const head = bytes.subarray(0, 512).toString('utf8').trimStart()
  if (/^(<\?xml[^>]*>\s*)?(<!--[\s\S]*?-->\s*)*<svg[\s>]/i.test(head)) return 'image/svg+xml'
  return undefined
}

export async function loadPictureURL(url: unknown): Promise<string | null> {
  if (typeof url !== 'string' || url.length > 8192) return null
  let parsed: URL
  try { parsed = new URL(url) } catch { return null }
  try {
    let bytes: Buffer
    if (parsed.protocol === 'file:') {
      const path = fileURLToPath(parsed)
      if ((await stat(path)).size > maxBytes) return null
      bytes = await readFile(path)
    } else if ((parsed.protocol === 'http:' || parsed.protocol === 'https:') && parsed.hostname) {
      const response = await net.fetch(parsed.href, { cache: 'no-store', redirect: 'follow', signal: AbortSignal.timeout(30_000) })
      if (!response.ok || Number(response.headers.get('content-length') ?? 0) > maxBytes) return null
      bytes = Buffer.from(await response.arrayBuffer())
    } else return null
    if (bytes.length > maxBytes) return null
    const type = pictureType(bytes)
    return type ? `data:${type};base64,${bytes.toString('base64')}` : null
  } catch {
    return null
  }
}
