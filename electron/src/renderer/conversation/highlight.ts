/**
 * The window's side of syntax highlighting: one lazily started worker, requests batched by
 * block and cached by language and code, so a block scrolled back into view colors at once.
 * The code shows plain until its tokens arrive (and stays plain for an unknown language or a
 * block too long to tokenize). Colors come from the native palette through CSS classes.
 */
import type { Span } from './highlight.worker'

let worker: Worker | undefined
let next = 0
const pending = new Map<number, (spans: Span[] | null) => void>()
const cache = new Map<string, Span[] | null>()
const cacheLimit = 400

function start(): Worker {
  if (!worker) {
    worker = new Worker(new URL('./highlight.worker.ts', import.meta.url), { type: 'module' })
    worker.onmessage = (event: MessageEvent<{ id: number; spans: Span[] | null }>) => {
      pending.get(event.data.id)?.(event.data.spans)
      pending.delete(event.data.id)
    }
  }
  return worker
}

/** The block's tokens, from the cache when it has them (synchronously), else undefined. */
export function cachedTokens(language: string, code: string): Span[] | null | undefined {
  return cache.get(`${language}\n${code}`)
}

export function highlight(language: string, code: string): Promise<Span[] | null> {
  const key = `${language}\n${code}`
  if (cache.has(key)) return Promise.resolve(cache.get(key)!)
  return new Promise(resolve => {
    const id = ++next
    pending.set(id, spans => {
      cache.set(key, spans)
      if (cache.size > cacheLimit) cache.delete(cache.keys().next().value!)
      resolve(spans)
    })
    start().postMessage({ id, language, code })
  })
}

/** Paints `spans` into `element` as class-colored runs (the text is unchanged, so selection and copy are too). */
export function paint(element: HTMLElement, spans: Span[]) {
  const fragment = document.createDocumentFragment()
  for (const [text, kind] of spans) {
    if (kind === 'p' || text === '\n') { fragment.append(text); continue }
    const span = document.createElement('span')
    span.className = `hl-${kind}`
    span.textContent = text
    fragment.append(span)
  }
  element.replaceChildren(fragment)
}

/**
 * A Svelte action highlighting a code element's text in `language`: idle-time and off the main
 * thread, keeping the plain text until the tokens arrive, and only while the element is mounted.
 */
export function highlighted(element: HTMLElement, parameters: { language?: string; code: string }) {
  let current = parameters
  let alive = true
  function run() {
    const { language, code } = current
    if (!language || !code) return
    const cached = cachedTokens(language, code)
    if (cached) { paint(element, cached); return }
    if (cached === null) return
    void highlight(language, code).then(spans => {
      if (alive && spans && current.code === code && current.language === language) paint(element, spans)
    })
  }
  run()
  return {
    update(next: { language?: string; code: string }) {
      if (next.code === current.code && next.language === current.language) return
      current = next
      element.textContent = next.code
      run()
    },
    destroy() { alive = false }
  }
}
