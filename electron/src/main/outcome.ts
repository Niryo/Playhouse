import type { Outcome } from '../api'

/** A daemon refusal: its message, code and reason, which the window shows. */
export class BridgeError extends Error {
  constructor(message: string, readonly code?: string, readonly reason?: string) { super(message) }
}

/** Runs a board operation, turning the daemon's refusal into an Outcome the renderer shows. */
export async function outcome<T>(operation: () => Promise<T>): Promise<Outcome<T>> {
  try {
    return { ok: true, value: await operation() }
  } catch (error) {
    if (error instanceof BridgeError) return { ok: false, message: error.message, code: error.code, reason: error.reason }
    return { ok: false, message: error instanceof Error ? error.message : String(error) }
  }
}
