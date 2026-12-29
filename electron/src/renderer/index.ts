import { mount, unmount } from 'svelte'
import './design/tokens.css'
import './design/fonts.css'
import './atoms/atoms.css'
import App from './App.svelte'
import SettingsWindow from './shell/SettingsWindow.svelte'
import Catalog from './catalog/Catalog.svelte'
import { startDesign } from './design/startup'

startDesign()
// The window's screen comes from its location hash: the board, Plugins ▸ Plugin Catalog or macOS's Settings.
const screens = { '': App, '#settings': SettingsWindow, '#catalog': Catalog } as const
let current: ReturnType<typeof mount> | undefined
function show() {
  if (current) void unmount(current)
  const screen = screens[location.hash as keyof typeof screens] ?? App
  document.documentElement.dataset.window = screen === App ? 'main' : screen === SettingsWindow ? 'settings' : 'catalog'
  current = mount(screen, { target: document.body })
}
addEventListener('hashchange', show)
show()
