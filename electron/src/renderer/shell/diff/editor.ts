/**
 * The side-by-side diff editor (scripts/monaco-diff/src/diff.js, as the native app bundles it):
 * Monaco's read-only diff editor with the app's insert and remove colors, word wrap, no minimap,
 * and the language each file's extension names. This module is the lazily loaded chunk; nothing
 * imports it until the first diff opens (diff/monaco.ts).
 */
import 'monaco-editor/esm/vs/editor/editor.all.js'
import * as monaco from 'monaco-editor/esm/vs/editor/editor.api.js'
import 'monaco-editor/esm/vs/language/json/monaco.contribution.js'
import EditorWorker from 'monaco-editor/esm/vs/editor/editor.worker.js?worker'
import JSONWorker from 'monaco-editor/esm/vs/language/json/json.worker.js?worker'

// Syntax definitions only, as the native bundle has them: each language registers its tokenizer
// to load when a file of it opens. JSON also has its validation worker, as natively.
import.meta.glob('/node_modules/monaco-editor/esm/vs/basic-languages/*/*.contribution.js', { eager: true })

;(self as unknown as { MonacoEnvironment: monaco.Environment }).MonacoEnvironment = {
  getWorker: (_moduleID: string, label: string) => label === 'json' ? new JSONWorker() : new EditorWorker()
}

export type DiffPayload = { path: string; original: string; modified: string; theme: 'vs' | 'vs-dark' }

function defineTheme(theme: DiffPayload['theme']): string {
  const dark = theme === 'vs-dark'
  const name = dark ? 'playhouse-vs-dark' : 'playhouse-vs'
  monaco.editor.defineTheme(name, {
    base: theme, inherit: true, rules: [],
    colors: {
      'diffEditor.insertedLineBackground': dark ? '#1f3d2a' : '#e6ffed',
      'diffEditor.insertedTextBackground': dark ? '#2ea04366' : '#acf2bd',
      'diffEditor.removedLineBackground': dark ? '#4b2529' : '#ffebe9',
      'diffEditor.removedTextBackground': dark ? '#f8514966' : '#fdb8c0',
      'diffEditorGutter.insertedLineBackground': dark ? '#2ea04366' : '#acf2bd',
      'diffEditorGutter.removedLineBackground': dark ? '#f8514966' : '#fdb8c0',
      'scrollbarSlider.background': dark ? '#79797938' : '#64646438',
      'scrollbarSlider.hoverBackground': dark ? '#79797966' : '#64646466',
      'scrollbarSlider.activeBackground': dark ? '#bfbfbfb3' : '#000000a6'
    }
  })
  return name
}

function languageFor(path: string): string {
  const lower = path.toLowerCase()
  for (const language of monaco.languages.getLanguages()) {
    if ((language.extensions ?? []).some((extension: string) => lower.endsWith(extension.toLowerCase()))) return language.id
  }
  return 'plaintext'
}

/** One diff editor for the session: later diffs swap its models instead of building another. */
export class DiffEditor {
  readonly element = document.createElement('div')
  private editor?: monaco.editor.IStandaloneDiffEditor
  private models: monaco.editor.ITextModel[] = []
  private computed?: Promise<void>

  constructor() {
    this.element.className = 'monaco-host'
    this.element.setAttribute('aria-label', 'Side-by-side code diff')
  }

  setDiff(payload: DiffPayload) {
    const theme = defineTheme(payload.theme)
    monaco.editor.setTheme(theme)
    if (!this.editor) {
      this.editor = monaco.editor.createDiffEditor(this.element, {
        automaticLayout: true, readOnly: true, originalEditable: false, renderSideBySide: true,
        enableSplitViewResizing: true, minimap: { enabled: false }, scrollBeyondLastLine: false,
        renderIndicators: true, diffWordWrap: 'on', theme
      })
    } else {
      this.editor.setModel(null)
    }
    for (const model of this.models) model.dispose()
    const language = languageFor(payload.path)
    const base = monaco.Uri.parse('inmemory://playhouse/' + encodeURIComponent(payload.path))
    const original = monaco.editor.createModel(payload.original, language, base.with({ path: base.path + '.original' }))
    const modified = monaco.editor.createModel(payload.modified, language, base.with({ path: base.path + '.modified' }))
    this.models = [original, modified]
    const editor = this.editor
    this.computed = new Promise(resolve => {
      // An identical pair may compute nothing new; the count is read after a bounded wait either way.
      const timer = setTimeout(() => { done.dispose(); resolve() }, 6000)
      const done = editor.onDidUpdateDiff(() => { clearTimeout(timer); done.dispose(); resolve() })
    })
    editor.setModel({ original, modified })
    editor.layout()
  }

  /** The two sides the editor's own models hold, as the native diff view reports its accessibility value. */
  renderedValue(): string {
    const model = this.editor?.getModel()
    return model ? `Original:\n${model.original.getValue()}\nModified:\n${model.modified.getValue()}` : ''
  }

  /** How many changes Monaco highlighted, once it has calculated the diff. */
  async lineChangeCount(): Promise<number> {
    await this.computed
    return this.editor?.getLineChanges()?.length ?? 0
  }

  layout() { this.editor?.layout() }
}
