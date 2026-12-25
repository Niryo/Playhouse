import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { conversationTurnLock, isLockHeld } from './locks'
import { expect, type Playhouse } from './playhouse'

/**
 * completeCurrentTaskWithFixtureAnswers, through the CLI: sends the prompt to the Codex fixture
 * (the profile's PLAYHOUSE_E2E_CODEX_EXECUTABLE), answers its questions, reports the completed
 * outcome while the fixture holds the turn, then waits until the task settles in Review and the
 * turn releases its reservation. (The native case sends from the composer and answers in the
 * question form, which Electron 08 and 09 port.)
 */
export async function completeTaskWithFixtureAnswers(playhouse: Playhouse, taskID: string, prompt = 'Complete this task.') {
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE!
  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '120')
  try {
    const turn = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', prompt, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
    await expect.poll(() => existsSync(active), { timeout: 30_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 10_000 }).toBe('In Progress')
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    writeFileSync(release, 'Release the answered fixture turn.\n')
    expect((await turn.finish()).response.ok).toBe(true)
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 10_000, message: 'The completed turn should settle in Review.' }).toBe('Review')
    await expect.poll(() => isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), {
      timeout: 10_000, message: 'The completed turn should release its conversation-turn reservation.'
    }).toBe(false)
  } finally {
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release]) rmSync(file, { force: true })
  }
}
