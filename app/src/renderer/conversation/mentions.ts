/** MentionText.contextHandles: only handles expanded at send time belong to a historical message. */
export function sentHandles(raw: string) {
  const context = raw.match(/<playhouse-mentions>([\s\S]*?)<\/playhouse-mentions>/)?.[1] ?? ''
  return new Set(Array.from(context.matchAll(/^- @(\S+) /gm), match => match[1]))
}

/** As in MentionText.handles, try the complete word before peeling off trailing punctuation. */
export function mentionParts(text: string, known: Set<string>) {
  const parts: string[] = []
  let start = 0
  if (known.size) for (const match of text.matchAll(/(?<!\S)@(\S+)/gu)) {
    let token = match[1]
    while (token && !known.has(token) && /[.,;:!?)\]}'"]$/.test(token)) token = token.slice(0, -1)
    if (!known.has(token)) continue
    parts.push(text.slice(start, match.index), '@' + token)
    start = match.index + token.length + 1
  }
  parts.push(text.slice(start))
  return parts
}
