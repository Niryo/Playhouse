/**
 * PHIcon for Electron. Icons are named as SF Symbols, exactly as the native PHIcon and the plugin
 * API name them. macOS draws the real SF Symbol, which Electron main renders as a template image
 * (nativeImage.createFromNamedImage); Linux draws the glyph the GTK app bundles for that symbol
 * (Playhouse/Resources/LinuxIcons/<name>.svg), and a name it lacks draws the
 * puzzlepiece.extension substitute, as PHBundledIcons does.
 *
 * Every glyph is a mask over the current color, so an icon takes its text color like a symbol.
 * Its frame is the SF Symbol's: each SVG's width and height are the symbol's frame at 100 points,
 * so an icon measures frame / 100 em and scales with the font it sits in.
 */
const sources = import.meta.glob('../../../../Playhouse/Resources/LinuxIcons/*.svg', {
  query: '?raw', import: 'default', eager: true
}) as Record<string, string>

export type Glyph = { svg: string; width: number; height: number }
export const substitute = 'puzzlepiece.extension'

/** The bundled glyphs by SF Symbol name: the names PHIcon(named:) knows. */
export const glyphs: ReadonlyMap<string, Glyph> = new Map(Object.entries(sources).map(([path, svg]) => {
  const name = path.slice(path.lastIndexOf('/') + 1, -'.svg'.length)
  const width = Number(/\swidth="([\d.]+)"/.exec(svg)?.[1] ?? 100)
  const height = Number(/\sheight="([\d.]+)"/.exec(svg)?.[1] ?? 100)
  return [name, { svg, width, height }]
}))

export type Mask = { url: string; width: number; height: number }
export type SymbolImage = { url: string; width: number; height: number }

let platform = 'darwin'
let symbolSource: ((name: string) => Promise<SymbolImage | null>) | undefined
const cache = new Map<string, Promise<Mask>>()

/** Called once at startup with the preload's platform and, on macOS, its SF Symbol renderer. */
export function configureIcons(value: string, symbols?: (name: string) => Promise<SymbolImage | null>) {
  platform = value
  symbolSource = symbols
  cache.clear()
}

function bundled(name: string): Mask {
  const glyph = glyphs.get(name) ?? glyphs.get(substitute)!
  return { url: `url("data:image/svg+xml,${encodeURIComponent(glyph.svg)}")`, width: glyph.width / 100, height: glyph.height / 100 }
}

/** The frame, in ems, of the symbol named `name` (its bundled glyph's frame). */
export function frame(name: string): { width: number; height: number } {
  const glyph = glyphs.get(name) ?? glyphs.get(substitute)!
  return { width: glyph.width / 100, height: glyph.height / 100 }
}

async function symbol(name: string): Promise<Mask> {
  const image = await symbolSource?.(name).catch(() => null)
  if (!image) return bundled(name)
  const known = glyphs.get(name)
  if (known) return { url: `url("${image.url}")`, width: known.width / 100, height: known.height / 100 }
  // A symbol with no bundled glyph: size it as the reference symbol's image relates to its frame.
  const reference = await symbolSource?.('hammer').catch(() => null)
  const hammer = glyphs.get('hammer')!
  const scale = reference ? hammer.height / 100 / reference.height : 1 / 60
  return { url: `url("${image.url}")`, width: image.width * scale, height: image.height * scale }
}

/** The mask that draws `name` on this platform. */
export function mask(name: string): Promise<Mask> {
  let entry = cache.get(name)
  if (!entry) {
    entry = platform === 'darwin' && symbolSource ? symbol(name) : Promise.resolve(bundled(name))
    cache.set(name, entry)
  }
  return entry
}

/** The mask without waiting, when the platform draws bundled glyphs (Linux or no symbol source). */
export function immediateMask(name: string): Mask | undefined {
  if (name === 'playhouse.queue') {
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 14"><path d="M0 0v4l3-2z"/><path stroke="black" stroke-linecap="round" d="M5 2h12M5 5.5h12M5 9h12M5 12.5h12"/></svg>'
    return { url: `url("data:image/svg+xml,${encodeURIComponent(svg)}")`, width: 1, height: 14 / 18 }
  }
  if (platform !== 'darwin' || !symbolSource) return bundled(name)
  return undefined
}
