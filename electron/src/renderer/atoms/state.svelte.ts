/**
 * Window-wide atom presentation state. `highlight` is Debug ▸ Highlight Native Atoms: Electron
 * main persists it in the profile and pushes changes to every window (preload onHighlight).
 * `pending` counts work an atom starts on appearing (an SF Symbol image, a picture), so a
 * snapshot waits until the page is drawn. `popUpMenu`, where a window sets it, opens a "menu" picker's
 * options as the system's own menu instead of a drawn one. `containers` names the container atoms the daemon reports.
 */
import { untrack } from 'svelte'
import type { PopUpMenuItem } from '../../api'

type PopUpMenu = (items: PopUpMenuItem[], x: number, y: number) => Promise<string | null>

export const atomState = $state({
  highlight: false, pending: 0, containers: new Set<string>(), popUpMenu: undefined as PopUpMenu | undefined
})

/** The container atoms as the daemon's plugin runtime reports them (AtomType.isContainer). */
export function setContainers(names: string[] | undefined) {
  if (names?.length) atomState.containers = new Set(names)
}

/** Tracks one piece of appearing work until it settles. */
export function track<T>(promise: Promise<T>): Promise<T> {
  // Untracked: an effect that starts the work must not rerun when the count changes.
  untrack(() => { atomState.pending++ })
  return promise.finally(() => { untrack(() => { atomState.pending-- }) })
}

/**
 * The bundled fonts a platform draws with, which must have loaded: a missing face (a blocked load,
 * a file left out of the package) would otherwise fall back silently to another font.
 */
const requiredFonts: Record<string, string[]> = { linux: ['13px "Inter Variable"', '13px "JetBrains Mono"'] }

/** Resolves once no tracked work is pending and fonts are ready; fails when a bundled font did not load. */
export async function settled(): Promise<void> {
  const fonts = requiredFonts[document.documentElement.dataset.platform ?? ''] ?? []
  await Promise.all(fonts.map(font => document.fonts.load(font).catch(() => [])))
  await document.fonts.ready
  const missing = fonts.filter(font => !document.fonts.check(font))
  if (missing.length) throw Error(`Bundled fonts did not load: ${missing.join(', ')}`)
  for (let tries = 0; tries < 300 && atomState.pending > 0; tries++) await new Promise(resolve => setTimeout(resolve, 20))
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
}
