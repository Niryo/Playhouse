const { fail, invalid } = require('./errors.cjs')

function position(text) {
  if (!/^\d+(?:\.\d+)?$/.test(text)) invalid("'" + text + "' is not a conversation position.")
  return text.split('.').map(Number)
}

function positions(transcript, id, args, outline, page) {
  const { messages, timelineActivities } = page ?? transcript.history(id, { deferImages: true })
  const state = transcript.state(id)
  const tools = new Map()
  for (const activity of timelineActivities) {
    const anchor = activity.afterMessageID
    if (!tools.has(anchor)) tools.set(anchor, [])
    tools.get(anchor).push(activity)
  }
  const turns = new Map(), entries = []
  const totals = { totalMessages: messages.length, totalToolCalls: 0 }
  let latestPlanPosition, latestFinalAnswerPosition
  for (const [i, message] of messages.entries()) {
    const turnID = message.turnID
    const at = String(i + 1)
    if (!turns.has(turnID)) turns.set(turnID, {
      turnID, turn: turns.size + 1, startedBy: message.internal ? 'playhouse' : 'user', freshSession: !!message.freshSession, firstPosition: at, userPositions: [], agentMessages: 0, toolCalls: 0,
      finalAnswerPositions: [], plan: state.planTurnIDs?.includes(turnID) ?? false
    })
    const turn = turns.get(turnID)
    turn.lastPosition = at
    let kind
    if (message.role === 'user') {
      kind = message.isSteer ? 'steer' : 'user'
      turn.userPositions.push(at)
      if (message.submittedMode === 'plan') turn.plan = true
    } else if (message.phase === 'commentary') {
      kind = 'agent'
      turn.agentMessages++
    } else {
      kind = turn.plan ? 'plan' : 'final'
      turn.finalAnswerPositions.push(at)
      if (turn.plan) latestPlanPosition = at
      else latestFinalAnswerPosition = at
    }
    entries.push({ position: at, kind, text: message.text, turnID, messageID: message.id })
    for (const [index, tool] of (tools.get(message.id) ?? []).entries()) {
      const type = tool.childThreadID ? 'subagent' : 'tool'
      entries.push({ ...tool, position: at + '.' + (index + 1), kind: type })
      turn.toolCalls++
      totals.totalToolCalls++
    }
  }
  if (outline) return { ...totals, totalTurns: turns.size, turns: [...turns.values()], latestPlanPosition, latestFinalAnswerPosition }
  if (args.at && (args.from || args.to)) invalid('Use --at or a range, choose one.')
  for (const key of args.kinds ?? []) {
    if (!['user', 'steer', 'agent', 'final', 'plan', 'subagent', 'playhouse', 'tool'].includes(key)) invalid('Unknown entry kind: ' + key)
  }
  const selected = new Set(args.at ?? [])
  for (const at of selected) {
    position(at)
    if (!entries.some(entry => entry.position === at)) fail('not_found', 'Nothing is at position ' + at + '.')
  }
  const [first, low = 0] = position(args.from ?? '1')
  const [last, high = Infinity] = position(args.to ?? String(messages.length))
  if (args.from && first > messages.length) fail('not_found', 'The range starts past the end of the conversation.')
  if ((args.from || args.to) && (first > last || first === last && low > high)) invalid('The start comes after the end.')
  return { ...totals, entries: entries.filter(entry => {
    if (args.kinds && !args.kinds.includes(entry.kind)) return false
    if (selected.size) return selected.has(entry.position)
    const [n, tool = 0] = position(entry.position)
    if (tool && !args.includeTools && !args.kinds?.includes(entry.kind)) return false
    return (n > first || n === first && tool >= low) && (n < last || n === last && tool <= high)
  }) }
}

module.exports = { positions }
