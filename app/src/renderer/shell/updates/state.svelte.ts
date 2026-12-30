import type { UpdateAction, UpdateState } from '../../../api'

/**
 * The window's copy of the app's update state, which main's controller (src/main/updates.ts)
 * sends every window as it changes; the title-bar button, Settings and the Linux status bar read it.
 */
class WindowUpdates {
  state: UpdateState = $state({ working: false, release: false })
  private listening = false

  /** Starts following main's state; the window keeps following until it closes. */
  follow() {
    if (this.listening) return
    this.listening = true
    window.playhouse.onUpdates(state => { this.state = state })
    void window.playhouse.updates().then(state => { this.state = state })
  }

  run(action: UpdateAction) {
    void window.playhouse.updateAction(action)
  }
}

export const updates = new WindowUpdates()
