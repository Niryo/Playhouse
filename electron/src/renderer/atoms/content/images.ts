/**
 * The Image atom's loads, cached by URL as AtomImageLoader caches them natively, so a re-render or
 * a page opened again shows a loaded picture at once, with no further request, and a failed URL
 * isn't asked for again. The renderer's content security policy admits only data: pictures
 * (img-src 'self' data:), so Electron main loads an http(s) or file URL and hands back its picture
 * as a data URL (main/images.ts); any other URL fails, which shows the atom's placeholder.
 */
export type LoadedImage = { url: string; width: number; height: number }

const cache = new Map<string, LoadedImage | null>()
const pending = new Map<string, Promise<LoadedImage | null>>()

const loadable = (url: string) => /^data:image\//i.test(url) || /^(https?|file):\/\//i.test(url)

/** The finished load of `url`: the picture, null when it failed, or undefined before it finishes. */
export function loadedImage(url: string): LoadedImage | null | undefined {
  if (!loadable(url)) return null
  return cache.get(url)
}

function decode(source: string): Promise<{ width: number; height: number } | null> {
  const element = new Image()
  element.src = source
  return element.decode().then(() => ({ width: element.naturalWidth, height: element.naturalHeight }), () => null)
}

export function loadImage(url: string): Promise<LoadedImage | null> {
  if (!loadable(url)) return Promise.resolve(null)
  const known = pending.get(url)
  if (known) return known
  const source = /^data:/i.test(url) ? Promise.resolve<string | null>(url) : window.playhouse.loadImage(url).catch(() => null)
  const load = source
    .then(async data => {
      const size = data ? await decode(data) : null
      return data && size ? { url: data, ...size } : null
    })
    .then(value => { cache.set(url, value); return value })
  pending.set(url, load)
  return load
}
