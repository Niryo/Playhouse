/**
 * Applies the window's design environment once at startup: the platform (Linux's bundled fonts and
 * tracking, macOS's SF Symbols), the system theme until settings name one, Debug ▸ Highlight
 * Native Atoms, which Electron main persists and pushes to every window, and the scoped Select All.
 */
import { applyPlatform, applyTheme } from './theme'
import { configureIcons } from './icons'
import { loadFonts, setTypographyPlatform } from './typography'
import { installSelection, selectAll } from './selection'
import { atomState, setContainers } from '../atoms/state.svelte'

export function startDesign() {
  const bridge = window.playhouse
  const platform = applyPlatform(bridge.platform)
  setTypographyPlatform(platform)
  // Ahead of the text that uses them, so none shows in a fallback first.
  void loadFonts()
  configureIcons(platform, platform === 'darwin' ? name => bridge.symbol(name) : undefined)
  applyTheme('system')
  let containersRequested = false
  const highlight = (enabled: boolean) => {
    atomState.highlight = enabled
    // The outlines tell containers from leaves by the daemon's container atoms, which only the
    // catalog's render reports: a window without the catalog asks for them once, when first needed.
    if (enabled && !containersRequested && atomState.containers.size === 0) {
      containersRequested = true
      void bridge.renderCatalog('Stack', []).then(result => setContainers(result.containerAtoms), () => { containersRequested = false })
    }
    if (enabled) document.documentElement.dataset.highlightAtoms = ''
    else delete document.documentElement.dataset.highlightAtoms
  }
  void bridge.highlight().then(highlight)
  bridge.onHighlight(highlight)
  // Chromium can carry :focus-visible through scripted focus, and always matches
  // editable fields. Capture before controls move focus or stop propagation.
  const root = document.documentElement
  window.addEventListener('pointerdown', () => root.removeAttribute('data-keyboard'), true)
  window.addEventListener('keydown', event => {
    const target = event.target
    if (event.isComposing) return
    if (event.key !== 'Tab' && event.key !== 'Escape' && target instanceof HTMLElement &&
        (target.isContentEditable || target.matches('textarea, input:not([type=checkbox], [type=radio], [type=range], [type=button], [type=submit])'))) return
    if (['Tab', 'Enter', 'Escape', ' ', 'Home', 'End', 'PageUp', 'PageDown'].includes(event.key) || event.key.startsWith('Arrow')) {
      root.setAttribute('data-keyboard', '')
    }
  }, true)
  installSelection()
  bridge.onSelectAll(() => selectAll())
}
