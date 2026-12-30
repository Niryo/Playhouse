/**
 * TerminalTheme: macOS Terminal's built-in Clear Dark and Clear Light profiles, following the
 * app's appearance. Dark uses a solid black background in place of Clear Dark's translucent slate;
 * light keeps Clear Light's 93%-opaque white over the panel's blur. Values are from the profiles
 * Terminal.app ships.
 */
import type { ITheme } from '@xterm/xterm'
import { resolvedTheme } from '../../design/theme'

const names = ['black', 'red', 'green', 'yellow', 'blue', 'magenta', 'cyan', 'white',
  'brightBlack', 'brightRed', 'brightGreen', 'brightYellow', 'brightBlue', 'brightMagenta', 'brightCyan', 'brightWhite'] as const

const hex = (value: number) => `#${value.toString(16).padStart(6, '0')}`

function theme(foreground: number, background: string, cursor: number, selection: number, ansi: number[]): ITheme {
  const colors: ITheme = { foreground: hex(foreground), background, cursor: hex(cursor), cursorAccent: background, selectionBackground: hex(selection) }
  names.forEach((name, index) => { colors[name] = hex(ansi[index]) })
  return colors
}

export const clearDark = theme(0xE6E6E6, '#000000', 0xE6E6E6, 0x334E5E, [
  0x35424C, 0xB45648, 0x6CAA71, 0xC4AC62, 0x6D96B4, 0xBD7BCD, 0x7CCBCD, 0xDEE5EB,
  0x465C6D, 0xDF6C5A, 0x79BE7E, 0xE5C872, 0x67B5ED, 0xD389E5, 0x84DDE0, 0xE5EFF5
])

export const clearLight = theme(0x3A4851, 'rgba(255, 255, 255, 0.93)', 0x919191, 0xE5ECF1, [
  0x2D3840, 0xB45648, 0x6CAA71, 0xC4AC62, 0x5685A8, 0xAD64BE, 0x69C6C9, 0xC1C8CC,
  0x506573, 0xDF6C5A, 0x79BE7E, 0xE5C872, 0x49A2E1, 0xD389E5, 0x77E1E5, 0xD8E1E7
])

export const terminalTheme = (dark: boolean) => dark ? clearDark : clearLight

/** Calls `changed` with the app's appearance now and whenever it changes. */
export function followAppearance(changed: (dark: boolean) => void): () => void {
  const report = () => changed(resolvedTheme() === 'dark')
  report()
  const observer = new MutationObserver(report)
  observer.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'style'] })
  const media = matchMedia('(prefers-color-scheme: dark)')
  media.addEventListener('change', report)
  return () => {
    observer.disconnect()
    media.removeEventListener('change', report)
  }
}
