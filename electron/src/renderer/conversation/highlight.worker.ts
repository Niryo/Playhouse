/**
 * Syntax highlighting off the main thread. Shiki loads on the first request, with the
 * JavaScript regex engine (no WebAssembly under the window's CSP), and tokenizes with a theme
 * whose six colors stand for the native CodeSyntaxHighlighter's classes (keyword, function,
 * string, comment, number, plain). The reply names each token's class, so the window colors it
 * with the light or dark palette of the moment. A bounded cache keeps recent blocks.
 */
import { createHighlighterCore, type HighlighterCore } from 'shiki/core'
import { createJavaScriptRegexEngine } from 'shiki/engine/javascript'

/** Token classes, in the order the theme's sentinel colors name them. */
const classes = ['p', 'k', 'f', 's', 'c', 'n'] as const
const sentinel = (index: number) => `#00000${index}`
const theme = {
  name: 'playhouse-classes', type: 'dark' as const,
  colors: { 'editor.foreground': sentinel(0), 'editor.background': '#000000' },
  settings: [
    { settings: { foreground: sentinel(0) } },
    { scope: ['keyword', 'storage', 'storage.type', 'storage.modifier', 'keyword.control', 'constant.language', 'variable.language'], settings: { foreground: sentinel(1) } },
    { scope: ['entity.name.function', 'support.function', 'meta.function-call entity.name.function'], settings: { foreground: sentinel(2) } },
    { scope: ['string', 'string.quoted', 'string.template', 'punctuation.definition.string'], settings: { foreground: sentinel(3) } },
    { scope: ['comment', 'punctuation.definition.comment'], settings: { foreground: sentinel(4) } },
    { scope: ['constant.numeric'], settings: { foreground: sentinel(5) } }
  ]
}

/** Fence names the native highlighter knows, and their Shiki grammars. */
const grammars: Record<string, () => Promise<any>> = {
  swift: () => import('shiki/langs/swift.mjs'),
  typescript: () => import('shiki/langs/typescript.mjs'), ts: () => import('shiki/langs/typescript.mjs'),
  javascript: () => import('shiki/langs/javascript.mjs'), js: () => import('shiki/langs/javascript.mjs'),
  tsx: () => import('shiki/langs/tsx.mjs'), jsx: () => import('shiki/langs/jsx.mjs'),
  python: () => import('shiki/langs/python.mjs'), py: () => import('shiki/langs/python.mjs'),
  bash: () => import('shiki/langs/bash.mjs'), sh: () => import('shiki/langs/bash.mjs'), shell: () => import('shiki/langs/bash.mjs'),
  zsh: () => import('shiki/langs/bash.mjs'),
  json: () => import('shiki/langs/json.mjs'), yaml: () => import('shiki/langs/yaml.mjs'), yml: () => import('shiki/langs/yaml.mjs'),
  go: () => import('shiki/langs/go.mjs'), rust: () => import('shiki/langs/rust.mjs'), rs: () => import('shiki/langs/rust.mjs'),
  ruby: () => import('shiki/langs/ruby.mjs'), rb: () => import('shiki/langs/ruby.mjs'),
  java: () => import('shiki/langs/java.mjs'), kotlin: () => import('shiki/langs/kotlin.mjs'),
  c: () => import('shiki/langs/c.mjs'), cpp: () => import('shiki/langs/cpp.mjs'), 'c++': () => import('shiki/langs/cpp.mjs'),
  css: () => import('shiki/langs/css.mjs'), html: () => import('shiki/langs/html.mjs'), sql: () => import('shiki/langs/sql.mjs'),
  diff: () => import('shiki/langs/diff.mjs')
}
const aliases: Record<string, string> = { ts: 'typescript', js: 'javascript', py: 'python', sh: 'bash', shell: 'bash', zsh: 'bash', yml: 'yaml', rs: 'rust', rb: 'ruby', 'c++': 'cpp' }

/** Blocks longer than this stay plain, as the trial's did: tokenizing them costs more than it shows. */
export const maximumLength = 12_000
const cacheLimit = 400

let highlighter: Promise<HighlighterCore> | undefined
const loading = new Map<string, Promise<void>>()
const cache = new Map<string, Span[]>()
/** A run of text of one class; a line break is its own '\n' span. */
export type Span = [string, typeof classes[number]]

async function load(language: string): Promise<string | undefined> {
  const grammar = grammars[language]
  if (!grammar) return undefined
  const name = aliases[language] ?? language
  highlighter ??= createHighlighterCore({ engine: createJavaScriptRegexEngine(), themes: [theme], langs: [] })
  const core = await highlighter
  if (!core.getLoadedLanguages().includes(name)) {
    if (!loading.has(name)) loading.set(name, grammar().then(module => core.loadLanguage(module.default)))
    await loading.get(name)
  }
  return name
}

async function tokens(language: string, code: string): Promise<Span[] | null> {
  if (code.length > maximumLength) return null
  const key = `${language}\n${code}`
  const cached = cache.get(key)
  if (cached) {
    cache.delete(key)
    cache.set(key, cached)
    return cached
  }
  const name = await load(language)
  if (!name) return null
  const core = await highlighter!
  const lines = core.codeToTokensBase(code, { lang: name as any, theme: theme.name })
  const spans: Span[] = []
  lines.forEach((line, index) => {
    if (index) spans.push(['\n', 'p'])
    for (const token of line) {
      const color = (token.color ?? sentinel(0)).toLowerCase()
      const found = classes[Number(color.slice(-1))] ?? 'p'
      const last = spans[spans.length - 1]
      if (last && last[1] === found && last[0] !== '\n') last[0] += token.content
      else spans.push([token.content, found])
    }
  })
  cache.set(key, spans)
  if (cache.size > cacheLimit) cache.delete(cache.keys().next().value!)
  return spans
}

self.onmessage = async (event: MessageEvent<{ id: number; language: string; code: string }>) => {
  const { id, language, code } = event.data
  try {
    self.postMessage({ id, spans: await tokens(language.toLowerCase(), code) })
  } catch {
    self.postMessage({ id, spans: null })
  }
}
