/**
 * Applies the window's design environment once at startup: the platform (Linux's bundled fonts and
 * tracking, macOS's SF Symbols), the system theme until settings name one, Debug ▸ Highlight
 * Native Atoms, which Electron main persists and pushes to every window, and the scoped Select All.
 */
import { applyPlatform, applyTheme } from './theme'
import { configureIcons } from './icons'
import { setTypographyPlatform } from './typography'
import { installSelection, selectAll } from './selection'
import { atomState } from '../atoms/state.svelte'

export function startDesign() {
  const bridge = window.playhouse
  const platform = applyPlatform(bridge.platform)
  setTypographyPlatform(platform)
  configureIcons(platform, platform === 'darwin' ? name => bridge.symbol(name) : undefined)
  applyTheme('system')
  const highlight = (enabled: boolean) => {
    atomState.highlight = enabled
    if (enabled) document.documentElement.dataset.highlightAtoms = ''
    else delete document.documentElement.dataset.highlightAtoms
  }
  void bridge.highlight().then(highlight)
  bridge.onHighlight(highlight)
  installSelection()
  bridge.onSelectAll(() => selectAll())
}
