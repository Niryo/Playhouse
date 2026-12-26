/**
 * The Markdown atom's document, as MarkdownDocument splits it natively: blocks (headings, bullet
 * and numbered list items, quotes, fenced code, pipe tables, rules and paragraphs) whose ids are
 * source line indexes, and with `frontmatter`, a leading `---` YAML block read as entries
 * (SkillFrontmatter) instead of Markdown. markdown-it parses the blocks; each block's inline
 * Markdown (bold, italic, inline code, links) becomes escaped HTML, since raw HTML is off.
 */
import MarkdownIt from 'markdown-it'
import type { Token } from 'markdown-it'

export type Alignment = 'leading' | 'center' | 'trailing'

export type MarkdownBlock =
  | { id: number; kind: 'heading'; level: number; html: string; text: string }
  | { id: number; kind: 'paragraph'; html: string; text: string }
  | { id: number; kind: 'listItem'; html: string; text: string }
  | { id: number; kind: 'orderedListItem'; number: number; html: string; text: string }
  | { id: number; kind: 'quote'; html: string; text: string }
  | { id: number; kind: 'codeBlock'; language: string | undefined; code: string }
  | { id: number; kind: 'table'; headers: string[]; alignments: Alignment[]; rows: string[][] }
  | { id: number; kind: 'rule' }

export type FrontmatterEntry = { key: string; value: string }
export type MarkdownDocument = { frontmatter: FrontmatterEntry[]; blocks: MarkdownBlock[] }

/** Prose runs share one selectable text region; each code block, table and rule is its own card. */
export type MarkdownSegment = { kind: 'prose'; index: number; blocks: MarkdownBlock[] } | { kind: 'card'; block: MarkdownBlock }

// The native parser has no setext headings (a `---` under a line is a rule), nor indented code.
const md = new MarkdownIt({ html: false, linkify: false, typographer: false }).disable(['lheading', 'code'])

const isCard = (block: MarkdownBlock) => block.kind === 'codeBlock' || block.kind === 'table' || block.kind === 'rule'

export function segments(blocks: MarkdownBlock[]): MarkdownSegment[] {
  const out: MarkdownSegment[] = []
  let prose: MarkdownBlock[] = []
  let index = 0
  const flush = () => { if (prose.length) out.push({ kind: 'prose', index: index++, blocks: prose }); prose = [] }
  for (const block of blocks) {
    if (isCard(block)) { flush(); out.push({ kind: 'card', block }) } else prose.push(block)
  }
  flush()
  return out
}

/** SkillFrontmatter.split: the header lines between a leading `---` and the next, and where the body starts. */
function splitFrontmatter(markdown: string): { header: string[]; bodyStart: number; lines: string[] } | undefined {
  const lines = markdown.replace(/\r\n/g, '\n').split('\n')
  if (lines[0]?.trim() !== '---') return undefined
  const end = lines.findIndex((line, index) => index > 0 && line.trim() === '---')
  if (end < 0) return undefined
  return { header: lines.slice(1, end), bodyStart: end + 1, lines }
}

function unquoted(value: string): string {
  if (value.length >= 2 && ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'")))) return value.slice(1, -1)
  return value
}

/** SkillFrontmatter.entries: top-level `key: value` lines, folded blocks and lists joined. */
function frontmatterEntries(header: string[]): FrontmatterEntry[] {
  const entries: FrontmatterEntry[] = []
  let index = 0
  while (index < header.length) {
    const line = header[index++]
    const colon = line.indexOf(':')
    if (line.startsWith(' ') || line.startsWith('\t') || colon < 0) continue
    const key = line.slice(0, colon).trim()
    let value = line.slice(colon + 1).trim()
    if (['>', '|', '>-', '|-', '>+', '|+', ''].includes(value)) {
      const parts: string[] = []
      while (index < header.length && (header[index].startsWith(' ') || header[index].startsWith('\t') || header[index] === '')) {
        const part = header[index].trim()
        if (part) parts.push(part)
        index++
      }
      value = value === '' && parts.length && parts.every(part => part.startsWith('- '))
        ? parts.map(part => unquoted(part.slice(2).trim())).join(', ')
        : parts.join(value.startsWith('|') ? '\n' : ' ')
    } else value = unquoted(value)
    entries.push({ key, value })
  }
  return entries
}

/**
 * A reply's answer to a comment starts its line with `:playhouse-annotation{index="N"}` (or the
 * older `codex-annotation`), which shows as its label: "N." at the start of its block, else
 * "Comment N" (replaceResponseAnnotationMarkers). The label carries its zero-based index, which
 * the transcript resolves against the comments the turn was sent with.
 */
const markerPattern = /:(?:playhouse|codex)-annotation\{index="(\d+)"\}/
const markerText = new RegExp(markerPattern.source, 'g')
const markerHTML = /:(?:playhouse|codex)-annotation\{index=&quot;(\d+)&quot;\}/g
const markerLabel = (index: number, atStart: boolean) => atStart ? `${index + 1}.` : `Comment ${index + 1}`

/** An inline token list's HTML and its shown text (no Markdown marks), annotation markers labelled. */
function inlineChildren(children: Token[]): { html: string; text: string } {
  const rendered = md.renderer.renderInline(children, md.options, {})
  const html = rendered.replace(markerHTML, (_, index: string, at: number) =>
    `<span class="ph-annotation" data-annotation-index="${Number(index)}">${markerLabel(Number(index), at === 0)}</span>`)
  const plain = children.map(child => child.type === 'softbreak' || child.type === 'hardbreak' ? ' ' : child.type === 'image' ? '' : child.content).join('')
  const text = plain.replace(markerText, (_, index: string, at: number) => markerLabel(Number(index), at === 0))
  return { html, text }
}

function inline(token: Token | undefined): { html: string; text: string } {
  return token?.children ? inlineChildren(token.children) : { html: '', text: '' }
}

/** A paragraph's lines, where each line holding an annotation marker is its own block (MarkdownDocument). */
function paragraphParts(token: Token | undefined, firstLine: number): { line: number; children: Token[] }[] {
  const children = token?.children ?? []
  const lines: Token[][] = [[]]
  for (const child of children) {
    if (child.type === 'softbreak') lines.push([])
    else lines[lines.length - 1].push(child)
  }
  const marked = (line: Token[]) => line.some(child => child.type === 'text' && markerPattern.test(child.content))
  if (lines.length < 2 || !lines.some(marked)) return [{ line: firstLine, children }]
  const parts: { line: number; children: Token[] }[] = []
  lines.forEach((line, index) => {
    const last = parts[parts.length - 1]
    if (!marked(line) && last && !last.children.some(child => child.type === 'text' && markerPattern.test(child.content))) {
      const softbreak = children.find(child => child.type === 'softbreak')!
      last.children.push(softbreak, ...line)
    } else parts.push({ line: firstLine + index, children: [...line] })
  })
  return parts
}

/** Cell text as inline HTML. */
function cellHTML(text: string): string { return md.renderInline(text) }

function alignment(token: Token): Alignment {
  const style = token.attrGet('style') ?? ''
  return style.includes('right') ? 'trailing' : style.includes('center') ? 'center' : 'leading'
}

function blocks(source: string, firstLine: number): MarkdownBlock[] {
  const tokens = md.parse(source, {})
  const out: MarkdownBlock[] = []
  const line = (token: Token) => firstLine + (token.map?.[0] ?? 0)
  // Inside a quote, each paragraph is one quote block; inside a list, each item's first text.
  let quote = 0
  const items: { token: Token; number?: number; used: boolean }[] = []
  const lists: { ordered: boolean; next: number }[] = []
  for (let index = 0; index < tokens.length; index++) {
    const token = tokens[index]
    switch (token.type) {
      case 'heading_open': {
        const content = inline(tokens[index + 1])
        out.push({ id: line(token), kind: 'heading', level: Number(token.tag.slice(1)), ...content })
        break
      }
      case 'blockquote_open': quote++; break
      case 'blockquote_close': quote--; break
      case 'bullet_list_open': lists.push({ ordered: false, next: 0 }); break
      case 'ordered_list_open': lists.push({ ordered: true, next: Number(token.attrGet('start') ?? 1) }); break
      case 'bullet_list_close': case 'ordered_list_close': lists.pop(); break
      case 'list_item_open': {
        const list = lists[lists.length - 1]
        const number = list?.ordered ? (token.info ? Number(token.info) : list.next) : undefined
        if (list?.ordered) list.next = (number ?? list.next) + 1
        items.push({ token, number, used: false })
        break
      }
      case 'list_item_close': items.pop(); break
      case 'paragraph_open': {
        const content = inline(tokens[index + 1])
        const item = items[items.length - 1]
        if (quote > 0 && !item) out.push({ id: line(token), kind: 'quote', ...content })
        else if (item && !item.used) {
          item.used = true
          out.push(item.number != null
            ? { id: line(item.token), kind: 'orderedListItem', number: item.number, ...content }
            : { id: line(item.token), kind: 'listItem', ...content })
        } else {
          for (const part of paragraphParts(tokens[index + 1], line(token))) out.push({ id: part.line, kind: 'paragraph', ...inlineChildren(part.children) })
        }
        break
      }
      case 'fence': case 'code_block': {
        const language = token.info.trim().split(/\s+/)[0] || undefined
        out.push({ id: line(token), kind: 'codeBlock', language, code: token.content.replace(/\n$/, '') })
        break
      }
      case 'hr': out.push({ id: line(token), kind: 'rule' }); break
      case 'table_open': {
        const headers: string[] = [], alignments: Alignment[] = [], rows: string[][] = []
        let section: 'head' | 'body' = 'head'
        let row: string[] = []
        const start = token
        for (index++; index < tokens.length && tokens[index].type !== 'table_close'; index++) {
          const part = tokens[index]
          if (part.type === 'tbody_open') section = 'body'
          else if (part.type === 'tr_open') row = []
          else if (part.type === 'tr_close' && section === 'body') rows.push(row)
          else if (part.type === 'th_open') { alignments.push(alignment(part)); headers.push(cellHTML(tokens[index + 1]?.content ?? '')) }
          else if (part.type === 'td_open') row.push(cellHTML(tokens[index + 1]?.content ?? ''))
        }
        out.push({ id: line(start), kind: 'table', headers, alignments, rows })
        break
      }
    }
  }
  return out
}

const cache = new Map<string, MarkdownDocument>()

/** The document for `markdown`; with `frontmatter` a leading YAML block becomes entries. Memoized. */
/**
 * Parsed documents by source, most recently used last: a virtualized transcript remounts a reply
 * each time it scrolls back into view, and parsing it again would stall the scroll.
 */
const parsed = new Map<string, MarkdownDocument>()
const parsedLimit = 600

export function parseMarkdown(markdown: string, frontmatter: boolean): MarkdownDocument {
  const key = (frontmatter ? 'f' : 'p') + markdown
  const cached = parsed.get(key)
  if (cached) {
    parsed.delete(key)
    parsed.set(key, cached)
    return cached
  }
  const document = parseUncached(markdown, frontmatter)
  parsed.set(key, document)
  if (parsed.size > parsedLimit) parsed.delete(parsed.keys().next().value!)
  return document
}

function parseUncached(markdown: string, frontmatter: boolean): MarkdownDocument {
  const key = `${frontmatter ? 1 : 0}|${markdown}`
  const cached = cache.get(key)
  if (cached) return cached
  let document: MarkdownDocument
  const split = frontmatter ? splitFrontmatter(markdown) : undefined
  if (split) document = { frontmatter: frontmatterEntries(split.header), blocks: blocks(split.lines.slice(split.bodyStart).join('\n'), split.bodyStart) }
  else document = { frontmatter: [], blocks: blocks(markdown, 0) }
  if (cache.size > 200) cache.clear()
  cache.set(key, document)
  return document
}
