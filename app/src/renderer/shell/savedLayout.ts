/** A width the user dragged (PHAppStorage's Double), kept in this app's own profile; undefined before the first drag. */
export function savedWidth(key: string): number | undefined {
  const value = Number(localStorage.getItem(key))
  return Number.isFinite(value) && value > 0 ? value : undefined
}
export const saveWidth = (key: string, width: number) => localStorage.setItem(key, String(width))

/** PluginPageChatLayout: the width of the native chat beside a plugin page, shared by the main chat and every task's. */
export const pageChatLayout = {
  widthKey: 'pluginPageChatWidth', minimumWidth: 360, minimumPageWidth: 360, dividerWidth: 1,
  /** The width to show in `available` points. A window too narrow for the saved one narrows what shows, not what is saved. */
  shownWidth(saved: number | undefined, available: number): number {
    const maximum = Math.max(this.minimumWidth, available - this.dividerWidth - this.minimumPageWidth)
    return Math.round(Math.min(Math.max(saved ?? Math.min(460, available * 0.48), this.minimumWidth), maximum))
  }
}
