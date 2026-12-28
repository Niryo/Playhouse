import type { Outcome } from '../../../api'

/** Runs one Skills, Rules & MCP command through main/skills.ts, a refusal or failure as an Outcome. */
export async function call<T = unknown>(command: string, args: Record<string, unknown>): Promise<Outcome<T>> {
  try {
    const clean = Object.fromEntries(Object.entries(args).filter(([, value]) => value !== undefined))
    return await window.playhouse.skills({ command, args: clean }) as Outcome<T>
  } catch (error) {
    return { ok: false, message: error instanceof Error ? error.message : String(error) }
  }
}
