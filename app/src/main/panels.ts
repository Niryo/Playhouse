/**
 * The conversation panels' bridge operations (Electron 10): artifacts, comments, side chats, the
 * standalone chat's pages and its parallel bubbles. Each validates what the renderer sends and runs
 * the daemon command the CLI runs, so the window and the CLI share one manager.
 */
import { createReadStream, statSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { Readable } from 'node:stream'
import type { Annotation, Artifact, ArtifactFormat, ChatBubble, ChatPage, CommentSource, Outcome, SideChat, SideChatRequest } from '../api'
import { outcome } from './outcome'

export type Call = (command: string, args?: Record<string, unknown>, timeout?: number) => Promise<unknown>
/** A request whose events stream while it runs; resolves its result, or throws the daemon's refusal. */
export type Stream = (command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void) => Promise<unknown>

const isID = (value: unknown) => typeof value === 'string' && /^[0-9A-Fa-f-]{36}$/.test(value)
const string = (value: unknown) => typeof value === 'string' ? value : undefined
const formats: ArtifactFormat[] = ['pdf', 'html', 'mp4']
/** ConversationArtifactManager's preview limits: what a published preview may weigh. */
const previewLimits: Record<ArtifactFormat, number> = { pdf: 32_000_000, html: 32_000_000, mp4: 512_000_000 }
const mimeTypes: Record<ArtifactFormat, string> = { pdf: 'application/pdf', html: 'text/html', mp4: 'video/mp4' }

export function requireID(value: unknown, what = 'task'): string {
  if (!isID(value)) throw Error(`Invalid ${what}`)
  return value as string
}

/** A declared artifact (ConversationArtifact), narrowed; its staging path stays in main. */
export function artifact(value: unknown): Artifact {
  const record = (value ?? {}) as Record<string, unknown>
  if (!isID(record.id) || typeof record.title !== 'string' || !formats.includes(record.format as ArtifactFormat)) throw Error('Invalid artifact')
  const previewPath = string(record.previewPath)
  return {
    id: record.id as string, title: record.title, format: record.format as ArtifactFormat,
    turnGeneration: isID(record.turnGeneration) ? record.turnGeneration as string : undefined,
    published: !!previewPath, sourceURL: string(record.sourceURL),
    // The preview's revision: a replacement publishes a new file, so the window reloads it.
    revision: previewPath ? previewPath.split('/').pop() : undefined,
    previewPath
  }
}

const offset = (value: unknown) => Number.isInteger(value) && (value as number) >= 0 && (value as number) <= 100_000_000
const shortText = (value: unknown, limit: number) => typeof value === 'string' && value.length <= limit

/** A selection's source range, as the renderer sends it: a message ID and whole UTF-16 offsets. */
export function commentSource(value: unknown): CommentSource {
  const record = (value ?? {}) as Record<string, unknown>
  if (!shortText(record.messageID, 500) || !(record.messageID as string) || !offset(record.blockID) || !offset(record.endBlockID) ||
    !offset(record.startOffset) || !offset(record.endOffset)) throw Error('Invalid comment source')
  return {
    messageID: record.messageID as string, blockID: record.blockID as number, startOffset: record.startOffset as number,
    endBlockID: record.endBlockID as number, endOffset: record.endOffset as number
  }
}

/** One comment (ConversationAnnotation), narrowed: every key the daemon decodes, nothing else. */
export function annotation(value: unknown): Annotation {
  const record = (value ?? {}) as Record<string, unknown>
  if (!isID(record.id) || !shortText(record.text, 100_000) || !shortText(record.comment, 100_000) || typeof record.pending !== 'boolean') {
    throw Error('Invalid comment')
  }
  return { id: (record.id as string).toUpperCase(), ...commentSource(record), text: record.text as string, comment: record.comment as string, pending: record.pending }
}

function sideChat(value: unknown): SideChat | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  if (typeof record.id !== 'string' || typeof record.provider !== 'string' || !Array.isArray(record.messages)) return undefined
  let source: CommentSource | undefined
  try { source = record.source ? commentSource(record.source) : undefined } catch { source = undefined }
  return {
    id: record.id, provider: record.provider, modelID: string(record.modelID), effort: string(record.effort),
    selectedText: string(record.selectedText) ?? '', source,
    messages: record.messages.filter((item: any) => typeof item?.text === 'string' && typeof item?.isUser === 'boolean')
      .map((item: any) => ({ isUser: item.isUser, text: item.text })),
    createdAt: string(record.createdAt)
  }
}

function chatPage(value: unknown): ChatPage | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  if (typeof record.id !== 'string' || typeof record.title !== 'string') return undefined
  return {
    id: record.id, title: record.title, summary: string(record.summary), createdAt: string(record.createdAt), closedAt: string(record.closedAt),
    messageCount: Number.isInteger(record.messageCount) ? record.messageCount as number : 0
  }
}

function chatBubble(value: unknown): ChatBubble | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  if (!isID(record.id) || typeof record.prompt !== 'string') return undefined
  return {
    id: record.id as string, chatID: string(record.chatID) ?? '', prompt: record.prompt, createdAt: string(record.createdAt),
    anchorTurnID: string(record.anchorTurnID), isRunning: record.isRunning === true
  }
}

const pageID = (value: unknown) => typeof value === 'string' && /^[A-Za-z0-9-]{1,100}$/.test(value)

/**
 * ArtifactHTMLPreview.document: the published page with no base URL, under a policy that loads
 * nothing from outside it (inline styles and data: images, fonts and media only).
 */
export function artifactHTMLDocument(source: string): string {
  return `<!doctype html><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'">
<meta http-equiv="x-dns-prefetch-control" content="off">
${source}`
}

export function panels(call: Call, stream: Stream) {
  async function listArtifacts(taskID: string) {
    const result = await call('conversation.artifact.list', { taskID })
    if (!Array.isArray(result)) throw Error('Invalid artifacts')
    return result.map(artifact)
  }
  /** The published preview of a declared artifact, as the daemon lists it: never a path the renderer names. */
  async function preview(taskID: string, artifactID: string) {
    requireID(taskID)
    requireID(artifactID, 'artifact')
    const found = (await listArtifacts(taskID)).find(item => item.id.toLowerCase() === artifactID.toLowerCase())
    if (!found?.previewPath) return undefined
    const size = statSync(found.previewPath, { throwIfNoEntry: false })
    if (!size?.isFile() || size.size > previewLimits[found.format]) return undefined
    return { format: found.format, path: found.previewPath, size: size.size }
  }

  const commentCount = (record: unknown) => {
    const count = (record as Record<string, unknown> | null)?.pendingCommentCount
    return Number.isInteger(count) ? count as number : 0
  }

  return {
    async comments(taskID: string): Promise<Annotation[]> {
      requireID(taskID)
      const result = await call('task.comments.list', { taskID }) as { comments?: unknown }
      if (!Array.isArray(result?.comments)) throw Error('Invalid comments')
      return result.comments.flatMap(item => { try { return [annotation(item)] } catch { return [] } })
    },
    saveComments(taskID: string, comments: unknown, append: unknown): Promise<Outcome<number>> {
      return outcome(async () => {
        requireID(taskID)
        if (!Array.isArray(comments) || comments.length > 1000) throw Error('Invalid comments')
        const list = comments.map(annotation)
        return commentCount(await call('task.comments.save', { taskID, comments: JSON.stringify(list), append: append === true }))
      })
    },
    editComment(taskID: string, commentID: string, text: unknown): Promise<Outcome<number>> {
      return outcome(async () => {
        requireID(taskID)
        requireID(commentID, 'comment')
        if (!shortText(text, 100_000)) throw Error('Invalid comment')
        return commentCount(await call('task.comments.edit', { taskID, commentID, text }))
      })
    },
    async sideChats(taskID: string): Promise<SideChat[]> {
      requireID(taskID)
      const result = await call('conversation.side_chats.list', { taskID })
      if (!Array.isArray(result)) throw Error('Invalid side chats')
      return result.flatMap(item => sideChat(item) ?? [])
    },
    /** One side chat exchange: the reply's text streams to `delta` while it is written. */
    sideChat(value: SideChatRequest, delta: (text: string) => void) {
      return outcome(async () => {
        const request = (value ?? {}) as Record<string, unknown>
        const taskID = requireID(request.taskID)
        if (!shortText(request.message, 1_000_000) || !(request.message as string).trim()) throw Error('Invalid message')
        const args: Record<string, unknown> = { taskID, message: request.message }
        if (request.sideChatID !== undefined) {
          if (!shortText(request.sideChatID, 200)) throw Error('Invalid side chat')
          args.sideChatID = request.sideChatID
        } else {
          if (!shortText(request.selection, 1_000_000)) throw Error('Invalid selection')
          args.selection = request.selection
          if (request.source !== undefined) args.source = JSON.stringify(commentSource(request.source))
        }
        if (request.model !== undefined) { if (!shortText(request.model, 200)) throw Error('Invalid model'); args.model = request.model }
        if (request.effort !== undefined) {
          if (!['low', 'medium', 'high', 'xhigh'].includes(request.effort as string)) throw Error('Invalid effort')
          args.effort = request.effort
        }
        const result = await stream('conversation.side_chat', args, (type, payload) => {
          const text = (payload as Record<string, unknown> | null)?.text
          if (type === 'text_delta' && typeof text === 'string') delta(text)
        }) as Record<string, unknown>
        const saved = sideChat(result?.sideChat)
        if (typeof result?.sideChatID !== 'string' || !saved) throw Error('Invalid side chat reply')
        return { sideChatID: result.sideChatID, reply: string(result.reply) ?? '', sideChat: saved }
      })
    },
    async closeSideChat(taskID: string, sideChatID: string) {
      requireID(taskID)
      if (!shortText(sideChatID, 200)) throw Error('Invalid side chat')
      await call('conversation.side_chat.close', { taskID, sideChatID })
    },
    async chatPages(limit: number, title?: string): Promise<ChatPage[]> {
      if (!Number.isInteger(limit) || limit < 1 || limit > 1000) throw Error('Invalid limit')
      if (title !== undefined && !shortText(title, 1000)) throw Error('Invalid title')
      const result = await call('chat.page.list', { limit: String(limit), ...(title?.trim() ? { title: title.trim() } : {}) }) as { pages?: unknown }
      if (!Array.isArray(result?.pages)) throw Error('Invalid pages')
      return result.pages.flatMap(item => chatPage(item) ?? [])
    },
    async chatPageTurns(): Promise<Record<string, string>> {
      const result = await call('chat.page.turns') as { turns?: Record<string, unknown> }
      const turns: Record<string, string> = {}
      for (const [turn, page] of Object.entries(result?.turns ?? {})) if (typeof page === 'string') turns[turn] = page
      return turns
    },
    async chatPage(id: string): Promise<ChatPage | null> {
      if (!pageID(id)) throw Error('Invalid page')
      try {
        return chatPage(((await call('chat.page.read', { pageID: id })) as Record<string, unknown>)?.page) ?? null
      } catch { return null }
    },
    async chatBubbles(): Promise<ChatBubble[]> {
      const result = await call('chat.bubble.list') as { bubbles?: unknown }
      if (!Array.isArray(result?.bubbles)) throw Error('Invalid bubbles')
      return result.bubbles.flatMap(item => chatBubble(item) ?? [])
    },
    /**
     * Send in parallel: resolves once the bubble exists (bubble_created); its turn keeps running
     * on this connection, so the bubble answers while the chat goes on.
     */
    sendChatBubble(message: string, contextPages: string[] = []): Promise<Outcome<ChatBubble | null>> {
      return outcome(() => new Promise<ChatBubble | null>((resolve, reject) => {
        if (!shortText(message, 1_000_000) || !message.trim()) throw Error('Invalid message')
        let created = false
        if (!Array.isArray(contextPages) || contextPages.length > 50 || !contextPages.every(id => shortText(id, 256))) throw Error('Invalid pages')
        stream('chat.bubble.send', { message, contextPages, deferImages: true, deferToolCalls: true }, (type, payload) => {
          if (type !== 'bubble_created' || created) return
          created = true
          resolve(chatBubble(payload) ?? null)
        }).then(result => {
          if (!created) resolve(chatBubble((result as Record<string, unknown> | null)?.bubble) ?? null)
        }, error => { if (!created) reject(error) })
      }))
    },
    closeChatBubble(bubbleID: string): Promise<Outcome<boolean>> {
      return outcome(async () => {
        requireID(bubbleID, 'bubble')
        await call('chat.bubble.close', { bubbleID }, 60_000)
        return true
      })
    },
    /** The conversation's declared artifacts, in declaration order (conversation artifact list). */
    async artifacts(taskID: string): Promise<Artifact[]> {
      requireID(taskID)
      return listArtifacts(taskID)
    },
    /** A published HTML artifact as its sandboxed preview document; null when it can't be shown. */
    async artifactDocument(taskID: string, artifactID: string): Promise<string | null> {
      const found = await preview(taskID, artifactID)
      if (!found || found.format !== 'html') return null
      try {
        return artifactHTMLDocument(new TextDecoder('utf-8', { fatal: true }).decode(await readFile(found.path)))
      } catch {
        return null
      }
    },
    /**
     * playhouse-artifact://preview/<task>/<artifact>/<revision>: a published PDF or video, streamed
     * with range support so a video seeks. Anything else is not found. pdf.js fetches it from the
     * app's file:// page, a different origin, so the responses allow that read; the scheme is
     * registered only in this app's session, and an HTML preview's policy forbids any fetch.
     */
    async artifactResponse(request: Request): Promise<Response> {
      const cors = {
        'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Methods': 'GET', 'Access-Control-Allow-Headers': 'Range',
        'Access-Control-Expose-Headers': 'Accept-Ranges, Content-Length, Content-Range'
      }
      const notFound = () => new Response(null, { status: 404, headers: cors })
      if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors })
      let url: URL
      try { url = new URL(request.url) } catch { return notFound() }
      const [taskID, artifactID] = url.pathname.split('/').filter(Boolean)
      if (url.host !== 'preview' || !isID(taskID) || !isID(artifactID) || request.method !== 'GET') return notFound()
      const found = await preview(taskID, artifactID).catch(() => undefined)
      if (!found || found.format === 'html') return notFound()
      const headers: Record<string, string> = {
        ...cors, 'Content-Type': mimeTypes[found.format], 'Accept-Ranges': 'bytes', 'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff'
      }
      const range = /^bytes=(\d*)-(\d*)$/.exec(request.headers.get('Range') ?? '')
      let start = 0, end = found.size - 1
      if (range && (range[1] || range[2])) {
        if (range[1]) {
          start = Number(range[1])
          if (range[2]) end = Math.min(Number(range[2]), end)
        } else start = Math.max(0, found.size - Number(range[2]))
        if (start > end || start >= found.size) {
          return new Response(null, { status: 416, headers: { ...cors, 'Content-Range': `bytes */${found.size}` } })
        }
        headers['Content-Range'] = `bytes ${start}-${end}/${found.size}`
      }
      headers['Content-Length'] = String(found.size ? end - start + 1 : 0)
      const body = found.size ? Readable.toWeb(createReadStream(found.path, { start, end })) as ReadableStream : null
      return new Response(body, { status: range && (range[1] || range[2]) ? 206 : 200, headers })
    }
  }
}
