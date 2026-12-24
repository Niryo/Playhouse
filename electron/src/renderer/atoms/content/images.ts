/**
 * The Image atom's loads, cached by URL as AtomImageLoader caches them natively, so a re-render
 * shows a loaded picture at once. The renderer's content security policy admits only data:
 * pictures (img-src 'self' data:), so any other URL fails, which shows the atom's placeholder.
 */
export type LoadedImage = { url: string; width: number; height: number }

const cache = new Map<string, LoadedImage | null>()
const pending = new Map<string, Promise<LoadedImage | null>>()

/** The finished load of `url`: the picture, null when it failed, or undefined before it finishes. */
export function loadedImage(url: string): LoadedImage | null | undefined {
  if (!/^data:image\//i.test(url)) return null
  return cache.get(url)
}

export function loadImage(url: string): Promise<LoadedImage | null> {
  if (!/^data:image\//i.test(url)) return Promise.resolve(null)
  const known = pending.get(url)
  if (known) return known
  const element = new Image()
  element.src = url
  const load = element.decode()
    .then(() => ({ url, width: element.naturalWidth, height: element.naturalHeight }))
    .catch(() => null)
    .then(value => { cache.set(url, value); return value })
  pending.set(url, load)
  return load
}
