/**
 * Goal generations and their achievements, kept in the app's own preferences as natively
 * (ConversationStateHandling.reconcileGoalGeneration and refreshGoalAfterTurn, under the keys of
 * GoalGenerationStore and TaskPreferenceKeys.goalAchievementTimeline). The daemon stores only the
 * goal; each objective the window sees starts a generation, and a generation that completes is
 * recorded once as a "Goal achieved in …" row after the turn that met it.
 */
import type { ConversationMessage, Goal } from '../../api'

export type GoalAchievement = { id: string; summary: string; afterMessageID: string }

/** GoalAchievementTimelineEntry.beforeFirstMessageID: an achievement with no message to follow. */
export const beforeFirstMessageID = '__before_first_message__'

const keys = (taskID: string) => ({
  timeline: `playhouse.codex.goal-achievement-timeline.${taskID}`,
  generation: `playhouse.codex.goal-generation.${taskID}`,
  objective: `playhouse.codex.goal-generation-objective.${taskID}`,
  baseline: `playhouse.codex.goal-generation-time-baseline.${taskID}`
})

export function goalAchievements(taskID: string): GoalAchievement[] {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(keys(taskID).timeline) ?? '[]')
    return Array.isArray(value) ? value.filter((entry): entry is GoalAchievement =>
      !!entry && typeof entry.id === 'string' && typeof entry.summary === 'string' && typeof entry.afterMessageID === 'string') : []
  } catch { return [] }
}

/** The seconds the current generation started at: what its elapsed time counts from (goalElapsedTime). */
export function goalTimeBaseline(taskID: string): number {
  const value = Number(localStorage.getItem(keys(taskID).baseline) ?? 0)
  return Number.isFinite(value) ? value : 0
}

/** goalElapsedTime: the reported seconds less the generation's baseline. */
export function goalElapsedSeconds(taskID: string, goal: Goal): number {
  return Math.max(0, (goal.timeUsedSeconds ?? 0) - goalTimeBaseline(taskID))
}

/** goalDuration: whole seconds under a minute, then minutes, then hours and minutes. */
export function goalDuration(seconds: number): string {
  if (seconds < 60) return `${Math.floor(seconds)}s`
  const minutes = Math.floor(seconds / 60)
  return minutes < 60 ? `${minutes}m` : `${Math.floor(minutes / 60)}h ${minutes % 60}m`
}

/**
 * reconcileGoalGeneration: a new objective, or an active goal after the last generation was
 * achieved, starts a generation whose time counts from the goal's current seconds (from zero for
 * the task's first); otherwise the saved generation goes on.
 */
export function reconcileGoalGeneration(taskID: string, goal: Goal): string {
  const k = keys(taskID)
  const savedID = localStorage.getItem(k.generation)
  const savedObjective = localStorage.getItem(k.objective)
  const entries = goalAchievements(taskID)
  const priorCompleted = !!savedID && entries.some(entry => entry.id === savedID)
  if (!savedID || savedObjective !== goal.objective || (goal.status === 'active' && priorCompleted)) {
    const id = crypto.randomUUID().toUpperCase()
    const baseline = savedID || entries.length ? goal.timeUsedSeconds ?? 0 : 0
    localStorage.setItem(k.generation, id)
    localStorage.setItem(k.objective, goal.objective)
    localStorage.setItem(k.baseline, String(baseline))
    return id
  }
  if (localStorage.getItem(k.baseline) === null) localStorage.setItem(k.baseline, '0')
  return savedID
}

/** goalAchievementSummary. */
export function goalAchievementSummary(taskID: string, goal: Goal): string {
  return goal.timeUsedSeconds === undefined ? 'Goal achieved' : `Goal achieved in ${goalDuration(goalElapsedSeconds(taskID, goal))}`
}

/**
 * The message a met goal's row follows: the last message of the turn that met it, else
 * (fallbackGoalCompletionAnchorID) the last message of the turn that sent the objective, else the
 * newest message.
 */
export function goalCompletionAnchor(messages: ConversationMessage[], goal: Goal, completedTurnID?: string): string {
  const last = (match: (message: ConversationMessage) => boolean) => {
    for (let index = messages.length - 1; index >= 0; index--) if (match(messages[index])) return messages[index]
    return undefined
  }
  const inTurn = (turnID: string | undefined) => turnID ? last(message => message.turnID === turnID)?.id : undefined
  const objectiveTurn = last(message => message.role === 'user' &&
    (message.text === goal.objective || message.text === `/goal ${goal.objective}`))?.turnID
  return inTurn(completedTurnID) ?? inTurn(objectiveTurn) ?? messages.at(-1)?.id ?? beforeFirstMessageID
}

/** Whether the goal is the generation whose achievement is already recorded. */
export function goalIsRecorded(taskID: string, goal: Goal): boolean {
  const k = keys(taskID)
  const saved = localStorage.getItem(k.generation)
  return localStorage.getItem(k.objective) === goal.objective && goalAchievements(taskID).some(entry => entry.id === saved)
}

/**
 * Records a completed goal's generation once, after `anchorID`; returns the timeline when it
 * changed. A goal that is not complete only reconciles its generation.
 */
export function recordGoal(taskID: string, goal: Goal, anchor: () => string): GoalAchievement[] | undefined {
  const generation = reconcileGoalGeneration(taskID, goal)
  if (goal.status !== 'complete') return undefined
  const entries = goalAchievements(taskID)
  if (entries.some(entry => entry.id === generation)) return undefined
  const next = [...entries, { id: generation, summary: goalAchievementSummary(taskID, goal), afterMessageID: anchor() }]
  localStorage.setItem(keys(taskID).timeline, JSON.stringify(next))
  return next
}
