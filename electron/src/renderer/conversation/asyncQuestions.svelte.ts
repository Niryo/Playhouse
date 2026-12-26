/**
 * Codex's asynchronous questions in the transcript (ConversationMessageRendering's
 * asyncQuestionBubble and submitAsyncQuestions): the answers typed into each card, the card
 * whose answers are sending, which questions a later message skipped
 * (supersededAsyncQuestionIDs), and the queued answers that make a card read Pending.
 *
 * The state lives here, by task, rather than in the card, so a card the virtualizer scrolls out
 * of range and back keeps what was typed into it, as the native view's asyncQuestionAnswers does.
 */
import { SvelteMap, SvelteSet } from 'svelte/reactivity'
import type { AsyncQuestion, ConversationMessage, ConversationMode, QueuedMessage } from '../../api'

/** Each card's answers, by `<task>:<message>:<question index>` (asyncQuestionKey). A choice and free text share one answer. */
export const asyncAnswers = new SvelteMap<string, string>()
export const answerKey = (taskID: string, messageID: string, index: number) => `${taskID}:${messageID}:${index}`

/** The question whose answers are sending, by task (sendingAsyncQuestionID). */
export const sendingAsyncQuestion = new SvelteMap<string, string>()
/** A send's failure, by `<task>:<message>`, until the next send of that card. */
export const asyncAnswerErrors = new SvelteMap<string, string>()
/** Questions this window answered whose turn the daemon hasn't listed yet, by `<task>:<message>`. */
const answeredHere = new SvelteSet<string>()

/**
 * The questions whose answers wait in each task's queue (QueuedConversationMessage.asyncQuestionItemID).
 * The composer owns the queue; it publishes each read here (publishQueue), and a card reads the
 * queue itself when no read has been published for its task yet.
 */
const queuedAnswers = new SvelteMap<string, string[]>()

/** Records a read of the task's queue, which marks the questions it answers Pending. */
export function publishQueue(taskID: string, queue: readonly QueuedMessage[]) {
  const ids = queue.map(message => message.asyncQuestionItemID).filter((id): id is string => !!id)
  const known = queuedAnswers.get(taskID)
  if (known && known.length === ids.length && known.every((id, index) => id === ids[index])) return
  queuedAnswers.set(taskID, ids)
}

const queueReads = new Map<string, Promise<QueuedMessage[] | undefined>>()
/** Reads the task's queue (conversation queue list), one read at a time per task; undefined when the read fails. */
export function refreshQueue(taskID: string): Promise<QueuedMessage[] | undefined> {
  const running = queueReads.get(taskID)
  if (running) return running
  const read = (async () => {
    try {
      const result = await window.playhouse.conversation({ op: 'queue.list', taskID })
      if (!result.ok || !Array.isArray(result.value)) return undefined
      const queue = result.value as QueuedMessage[]
      publishQueue(taskID, queue)
      return queue
    } finally {
      queueReads.delete(taskID)
    }
  })()
  queueReads.set(taskID, read)
  return read
}

/** The questions whose answers wait in the task's queue; undefined until a read is published. */
export function queuedAnswerIDs(taskID: string): readonly string[] | undefined {
  return queuedAnswers.get(taskID)
}

let listening = false
/**
 * Follows `playhouse:queue-changed` window events ({ taskID, queue? }): a queue in the detail is
 * published as is, and an event without one reads the task's queue again.
 */
export function followQueueChanges() {
  if (listening || typeof window === 'undefined') return
  listening = true
  window.addEventListener('playhouse:queue-changed', event => {
    const detail = (event as CustomEvent<{ taskID?: string; queue?: QueuedMessage[] }>).detail
    if (!detail?.taskID) return
    if (Array.isArray(detail.queue)) publishQueue(detail.taskID, detail.queue)
    else void refreshQueue(detail.taskID)
  })
}

/** The answered questions: the daemon's list (answeredAsyncQuestionIDs) and those this window just answered. */
export function answeredIDs(taskID: string, daemonAnswered: readonly string[]): Set<string> {
  const ids = new Set(daemonAnswered)
  for (const key of answeredHere) {
    if (key.startsWith(`${taskID}:`)) ids.add(key.slice(taskID.length + 1))
  }
  return ids
}

/** Whether `text` is the reply an answer sends: each question's title, then its answer (isReply). */
function isReply(text: string, questions: readonly AsyncQuestion[]): boolean {
  const first = questions[0]
  if (!first || !text.startsWith(`${first.title}: `)) return false
  return questions.every(question => text.includes(`${question.title}: `))
}

/**
 * Async questions the user has moved past (supersededAsyncQuestionIDs): a message of their own
 * follows them. Messages Playhouse sent on its own (an automatic sender) don't count, and
 * neither does the reply to another question in `answered` (answered, or with its answer queued),
 * so answering one of several open questions leaves the others open.
 */
export function supersededAsyncQuestionIDs(messages: readonly ConversationMessage[], answered: ReadonlySet<string>): Set<string> {
  const replies = messages.filter(message => answered.has(message.id) && message.asyncQuestions).map(message => message.asyncQuestions!)
  const superseded = new Set<string>()
  let userSpokeLater = false
  for (let index = messages.length - 1; index >= 0; index--) {
    const message = messages[index]
    if (message.role === 'user') {
      if (message.display.automaticSender === undefined && !replies.some(questions => isReply(message.text, questions))) userSpokeLater = true
    } else if (userSpokeLater && message.asyncQuestions) {
      superseded.add(message.id)
    }
  }
  return superseded
}

/** The composer's mode for the task, which it keeps per task in the window (TaskPreferenceKeys.conversationMode). */
export function composerMode(taskID: string): ConversationMode {
  return globalThis.localStorage?.getItem(`playhouse.conversationMode.${taskID}`) === 'plan' ? 'plan' : 'default'
}

/**
 * Sends a card's answers, in question order, in the composer's mode (submitAsyncQuestions). An
 * answer that starts a turn marks the card Answered; one that waits for the running turn is
 * queued, which marks it Pending once the queue is read again. The composer's draft is untouched.
 */
export async function submitAsyncAnswers(taskID: string, message: ConversationMessage, refresh: () => void): Promise<void> {
  const questions = message.asyncQuestions ?? []
  if (!questions.length || sendingAsyncQuestion.has(taskID)) return
  const answers = questions.map((_, index) => asyncAnswers.get(answerKey(taskID, message.id, index)) ?? '')
  const errorKey = `${taskID}:${message.id}`
  asyncAnswerErrors.delete(errorKey)
  sendingAsyncQuestion.set(taskID, message.id)
  try {
    const result = await window.playhouse.conversation({ op: 'answer-async', taskID, itemID: message.id, answers, mode: composerMode(taskID) })
    sendingAsyncQuestion.delete(taskID)
    if (!result.ok) {
      asyncAnswerErrors.set(errorKey, result.message)
      return
    }
    const queued = (result.value as { queued?: boolean } | undefined)?.queued === true
    if (queued) {
      // The composer's queue panel shows the queued answer: the event carries the queue just read.
      const queue = await refreshQueue(taskID)
      window.dispatchEvent(new CustomEvent('playhouse:queue-changed', { detail: { taskID, queue } }))
    } else {
      answeredHere.add(errorKey)
    }
    refresh()
  } catch (error) {
    sendingAsyncQuestion.delete(taskID)
    asyncAnswerErrors.set(errorKey, error instanceof Error ? error.message : String(error))
  }
}
