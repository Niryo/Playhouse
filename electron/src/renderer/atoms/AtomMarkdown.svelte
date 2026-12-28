<!--
  Markdown (AtomMarkdown): its text prop or raw string children rendered as formatted blocks, as
  MarkdownDocument splits them and MarkdownStyle sizes them from the body `size` (13 by default):
  semibold headings without their # marks, paragraphs with bold, italic, inline code and links,
  bullet and numbered list items, quotes with a leading bar, all of one prose run in one text
  region (`<testID>-prose-<n>`); each fenced code block (a card named for its language, with a copy
  button), table and rule is its own card between runs. `frontmatter` reads a leading YAML block:
  "table" shows its entries as a two-column table (`<testID>-frontmatter`), "hide" leaves only the
  body. `color` colors the prose; `selectable` lets the reader select the prose (and table cells)
  as one region, whose copy is the shown text. Links are styled but open nothing.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { color } from './color'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import { nodeText, type PluginNode } from './types'
  import { parseMarkdown, segments, type MarkdownBlock } from './content/markdown'
  import { highlighted } from '../conversation/highlight'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()

  const size = $derived(typeof prop.size === 'number' ? prop.size : 13)
  const selectable = $derived(prop.selectable === true)
  // The transcript's replies color code blocks (syntaxHighlight) and open their links (opensLinks).
  const colorsCode = $derived(prop.syntaxHighlight === true)
  const opensLinks = $derived(prop.opensLinks === true)
  // Select All in a transcript reply takes the whole reply, its code cards included, as the native
  // reply's one text view does; a plugin's Markdown selects only the prose run clicked, as natively.
  const tid = $derived(typeof prop.testID === 'string' && prop.testID ? prop.testID : undefined)
  const document = $derived(parseMarkdown(nodeText(node), prop.frontmatter != null))
  const runs = $derived(segments(document.blocks))
  const showFrontmatter = $derived(prop.frontmatter === 'table' && document.frontmatter.length > 0)

  // MarkdownStyle's measures (Swift's rounded() rounds halves away from zero, as Math.round does here for positives).
  const round = Math.round
  const metrics = $derived({
    lineSpacing: round(size / 4),
    paragraph: round(size * 0.875),
    listItem: round(size * 0.375),
    beforeList: round(size * 0.625),
    heading: round(size / 2),
    listIndent: round(size * 1.625),
    listFirstIndent: round(size * 0.375),
    quoteIndent: size,
    block: round(size * 0.45),
    trailingParagraph: round(size * 0.3),
    code: round(size * 0.9),
    table: round(size * 0.9)
  })

  const isList = (block: MarkdownBlock | undefined) => block?.kind === 'listItem' || block?.kind === 'orderedListItem'

  /** The paragraph spacing after a block, as MarkdownProseLayout sets it; none after a run's last block. */
  function after(block: MarkdownBlock, next: MarkdownBlock | undefined): number {
    if (!next) return 0
    if (block.kind === 'heading') return metrics.heading
    if (isList(block)) return isList(next) ? metrics.listItem : metrics.paragraph
    return isList(next) ? metrics.beforeList : metrics.paragraph
  }

  type Item = { block: MarkdownBlock; after: number }
  type Group = { kind: 'block'; item: Item } | { kind: 'list'; ordered: boolean; items: Item[] }

  /** A run's blocks, consecutive list items of one kind grouped into one list element. */
  function groups(blocks: MarkdownBlock[]): Group[] {
    const out: Group[] = []
    blocks.forEach((block, index) => {
      const item = { block, after: after(block, blocks[index + 1]) }
      if (isList(block)) {
        const ordered = block.kind === 'orderedListItem'
        const last = out[out.length - 1]
        if (last?.kind === 'list' && last.ordered === ordered) last.items.push(item)
        else out.push({ kind: 'list', ordered, items: [item] })
      } else out.push({ kind: 'block', item })
    })
    return out
  }

  const headingSize = (level: number) => level === 1 ? size + 3 : level === 2 ? size + 1 : size - 1
  const id = (kind: string, block: { id: number }) => tid ? `${tid}-${kind}-${block.id}` : undefined
  const languageName = (language: string | undefined) => language ? language[0].toUpperCase() + language.slice(1) : 'Code'

  /** Wrapped list lines align past the widest marker, as the native tab stop does. */
  const markerWidth = (text: string) => Math.max(metrics.listIndent, Math.ceil(((text.length - 1) * 0.55 + 0.25) * size) + 10)

  let copied = $state<number | undefined>()
  let copyTimer: ReturnType<typeof setTimeout> | undefined
  function copy(blockID: number, code: string) {
    // The main process writes the pasteboard (Electron's clipboard), which needs no focused,
    // permitted document as navigator.clipboard does.
    void (window.playhouse?.copyText(code) ?? navigator.clipboard?.writeText(code))?.catch(() => {})
    copied = blockID
    clearTimeout(copyTimer)
    copyTimer = setTimeout(() => { copied = undefined }, 1200)
  }

  /** Links are inert in plugin text: the click does nothing. A reply opens http, https and mailto links. */
  function inert(event: MouseEvent) {
    const link = (event.target as Element | null)?.closest?.('a')
    if (!link) return
    event.preventDefault()
    if (opensLinks && event.type === 'click') void window.playhouse.openLink?.(link.getAttribute('href') ?? '')
  }

  const rootStyle = $derived(css(
    `--md-size:${size}px`, `--md-line-spacing:${metrics.lineSpacing}px`, `--md-block:${metrics.block}px`,
    `--md-code:${metrics.code}px`, `--md-table:${metrics.table}px`, `--md-quote-indent:${metrics.quoteIndent}px`,
    `--md-list-first:${metrics.listFirstIndent}px`,
    prop.color != null && `--md-color:${color(prop.color)}`,
    axis === 'h' ? 'flex:1 1 0' : 'align-self:stretch',
    frameStyle(prop, { axis })
  ))
</script>

<!-- svelte-ignore a11y_click_events_have_key_events -->
<div class="ph-atom markdown" class:selectable data-atom="Markdown" role="group" data-selectable-group={selectable && colorsCode ? '' : undefined}
  {...accessibility(prop)} style={rootStyle} onclick={inert} onauxclick={inert}>
  {#if showFrontmatter}
    <div class="frontmatter" data-testid={tid ? `${tid}-frontmatter` : undefined} style={`font-size:${size - 1}px`}>
      {#each document.frontmatter as entry, index (index)}
        <span class="key" style={`font-size:${size - 3}px`}>{entry.key}</span>
        <span class="value">{entry.value}</span>
      {/each}
    </div>
  {/if}
  {#each runs as segment (segment.kind === 'prose' ? `p${segment.blocks[0].id}` : `c${segment.block.id}`)}
    {#if segment.kind === 'prose'}
      {@const last = segment.blocks[segment.blocks.length - 1]}
      <div class="prose" data-testid={tid ? `${tid}-prose-${segment.index}` : undefined} data-selectable-region={selectable ? '' : undefined}
        style={last.kind === 'paragraph' ? `padding-bottom:${metrics.lineSpacing + 2 + metrics.trailingParagraph}px` : undefined}>
        {#each groups(segment.blocks) as group (group.kind === 'list' ? `l${group.items[0].block.id}` : `b${group.item.block.id}`)}
          {#if group.kind === 'list'}
            <svelte:element this={group.ordered ? 'ol' : 'ul'} class="list">
              {#each group.items as { block, after } (block.id)}
                {#if block.kind === 'orderedListItem'}
                  {@const width = markerWidth(`${block.number}.`)}
                  <li data-testid={id('ordered-list-item', block)} data-md-block={block.id} style={`margin-bottom:${after}px;padding-left:${width}px`}
                    ><span class="marker" data-md-marker style={`width:${width - metrics.listFirstIndent}px;margin-left:${metrics.listFirstIndent - width}px`}
                    >{`${block.number}. `}</span>{@html block.html}</li>
                {:else if block.kind === 'listItem'}
                  <li data-testid={id('list-item', block)} data-md-block={block.id} style={`margin-bottom:${after}px;padding-left:${metrics.listIndent}px`}
                    ><span class="marker bullet" data-md-marker style={`width:${metrics.listIndent - metrics.listFirstIndent}px;margin-left:${metrics.listFirstIndent - metrics.listIndent}px`}
                    >{'• '}</span>{@html block.html}</li>
                {/if}
              {/each}
            </svelte:element>
          {:else}
            {@const block = group.item.block}
            {#if block.kind === 'heading'}
              <svelte:element this={`h${Math.min(6, block.level)}`} class="heading" data-testid={id('heading', block)} data-md-block={block.id}
                style={`font-size:${headingSize(block.level)}px;margin-bottom:${group.item.after}px`}>{@html block.html}</svelte:element>
            {:else if block.kind === 'quote'}
              <blockquote class="quote" data-testid={id('quote', block)} data-md-block={block.id} style={`margin-bottom:${group.item.after}px`}>{@html block.html}</blockquote>
            {:else if block.kind === 'paragraph'}
              <p class="paragraph" data-testid={id('paragraph', block)} data-md-block={block.id} style={`margin-bottom:${group.item.after}px`}>{@html block.html}</p>
            {/if}
          {/if}
        {/each}
      </div>
    {:else if segment.block.kind === 'codeBlock'}
      {@const block = segment.block}
      <div class="code-card" data-testid={id('code-block', block)} role="group" aria-label={`${languageName(block.language)} code`}>
        <div class="code-header">
          <PHIcon name="chevron.left.forwardslash.chevron.right" size={12} />
          <span class="language" data-testid={id('code-block-language', block)}>{languageName(block.language)}</span>
          <span class="spacer"></span>
          <button type="button" class="copy" aria-label="Copy code" title="Copy code" data-testid={id('code-block-copy', block)}
            onclick={() => copy(block.id, block.code)}><PHIcon name={copied === block.id ? 'checkmark' : 'doc.on.doc'} size={12} /></button>
        </div>
        <div class="code-divider"></div>
        {#if colorsCode}
          <pre class="code"><code use:highlighted={{ language: block.language, code: block.code }}>{block.code}</code></pre>
        {:else}
          <pre class="code">{block.code}</pre>
        {/if}
      </div>
    {:else if segment.block.kind === 'table'}
      {@const block = segment.block}
      <div class="table-card" data-testid={id('table', block)} data-selectable-region={selectable ? '' : undefined}>
        <table>
          <thead>
            <tr>
              {#each block.headers as header, column (column)}
                <th data-testid={tid ? `${tid}-table-${block.id}-header-${column}` : undefined}
                  style={`text-align:${block.alignments[column] === 'trailing' ? 'right' : block.alignments[column] === 'center' ? 'center' : 'left'}`}>{@html header}</th>
              {/each}
            </tr>
          </thead>
          <tbody>
            {#each block.rows as row, rowIndex (rowIndex)}
              <tr>
                {#each block.headers as _, column (column)}
                  <td data-testid={tid ? `${tid}-table-${block.id}-cell-${rowIndex}-${column}` : undefined}
                    style={`text-align:${block.alignments[column] === 'trailing' ? 'right' : block.alignments[column] === 'center' ? 'center' : 'left'}`}
                    >{@html row[column] ?? ''}</td>
                {/each}
              </tr>
            {/each}
          </tbody>
        </table>
      </div>
    {:else}
      <div class="rule" role="separator" aria-label="Horizontal rule" data-testid={id('rule', segment.block)}><span></span></div>
    {/if}
  {/each}
  <AtomOutline atom="Markdown" />
</div>

<style>
  .markdown {
    display: flex; flex-direction: column; gap: var(--md-block); min-width: 0;
    font-size: var(--md-size); color: var(--md-color, var(--ph-color-primary));
    user-select: none; -webkit-user-select: none; cursor: default;
  }
  .markdown :global(*) { user-select: none; -webkit-user-select: none; }
  .markdown.selectable .prose, .markdown.selectable .prose :global(*),
  .markdown.selectable .table-card, .markdown.selectable .table-card :global(*),
  .markdown.selectable .code-card pre, .markdown.selectable .code-card pre :global(*) { user-select: text; -webkit-user-select: text; cursor: text; }
  .markdown.selectable .prose :global(a) { cursor: pointer; }

  /* The native text view sets its text a line spacing below its top and a little more above its end. */
  .prose {
    line-height: calc(round(1.193em, 1px) + var(--md-line-spacing)); overflow-wrap: break-word;
    padding-top: var(--md-line-spacing); padding-bottom: calc(var(--md-line-spacing) + 2px);
  }
  .prose p, .prose blockquote, .prose ul, .prose ol, .prose li { margin: 0; padding: 0; }
  .heading { margin: 0; font-weight: 600; line-height: calc(round(1.193em, 1px) + var(--md-line-spacing)); }
  .list { list-style: none; }
  .list li { line-height: inherit; }
  .marker { display: inline-block; white-space: pre; box-sizing: border-box; padding-left: 0; }
  .marker.bullet { font-weight: 900; }
  .quote { position: relative; padding-left: var(--md-quote-indent) !important; color: var(--ph-color-secondary); }
  .quote::before {
    content: ''; position: absolute; left: 0; width: 3px;
    top: calc(var(--md-line-spacing) / 2 - 0.5px); bottom: calc(var(--md-line-spacing) / 2 + 0.5px);
    /* secondaryLabelColor.withAlphaComponent(0.4): the label color's alpha replaced, not scaled. */
    background: light-dark(rgb(0 0 0 / 0.4), rgb(255 255 255 / 0.4));
  }
  .prose :global(strong) { font-weight: 700; }
  .prose :global(em) { font-style: italic; }
  .prose :global(code), .table-card :global(code) {
    font-family: var(--ph-font-monospaced); font-size: calc(var(--md-size) - 1px);
    color: light-dark(rgb(168 56 28), rgb(232 201 143)); background: light-dark(rgb(0 0 0 / 0.06), rgb(255 255 255 / 0.09));
    border-radius: 4px; padding: 1px 4px; margin: 0 1px;
  }
  /* An answer's comment label (replaceResponseAnnotationMarkers): accent with a dotted underline once it names a sent comment. */
  .prose :global(.ph-annotation[data-resolved]) {
    color: var(--ph-color-accent); text-decoration: underline dotted; text-underline-offset: 3px; cursor: default;
  }
  /* NSColor.linkColor. */
  .markdown :global(a) { color: var(--ph-markdown-link); text-decoration: underline; cursor: pointer; }

  .frontmatter {
    display: grid; grid-template-columns: max-content 1fr; column-gap: 12px; row-gap: 4px; align-items: baseline;
    padding: 10px; border-radius: 8px; background: color-mix(in srgb, var(--ph-color-primary) 5%, transparent);
    line-height: round(up, 1.193em, 1px);
  }
  .frontmatter .key { font-weight: 600; color: var(--ph-color-secondary); line-height: round(up, 1.193em, 1px); }
  .frontmatter .value { white-space: pre-wrap; overflow-wrap: break-word; }

  .code-card { display: flex; flex-direction: column; background: var(--ph-color-input); border-radius: 10px; }
  .code-header {
    display: flex; align-items: center; gap: 6px; padding: 8px 12px; color: var(--ph-color-secondary);
    font-size: 12px; line-height: 16px;
  }
  .code-header :global(.icon) { font-weight: 600; }
  .language { font-weight: 500; }
  .spacer { flex: 1; }
  .copy {
    all: unset; display: inline-flex; color: inherit; cursor: pointer; border-radius: 3px;
  }
  .copy:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .code-divider { height: 1px; background: color-mix(in srgb, var(--ph-color-separator) 15%, transparent); }
  .code {
    margin: 0; padding: 11px 12px; font-family: var(--ph-font-monospaced); font-size: var(--md-code);
    line-height: round(up, 1.193em, 1px); white-space: pre-wrap; overflow-wrap: anywhere; color: var(--ph-color-primary);
  }

  /* CodeSyntaxHighlighter's palette: keyword, function, string, comment and number. */
  .code :global(.hl-k) { color: light-dark(#9b2393, #c586e8); }
  .code :global(.hl-f) { color: light-dark(#6f1db3, #b180d7); }
  .code :global(.hl-s) { color: light-dark(#c41a16, #98c379); }
  .code :global(.hl-c) { color: light-dark(#6c6c6c, #808080); }
  .code :global(.hl-n) { color: light-dark(#1c00cf, #d19a66); }
  .code code { font: inherit; color: light-dark(#1a1a1a, #d9d9d9); }

  .table-card { position: relative; border-radius: 10px; overflow: hidden; font-size: var(--md-table); }
  .table-card::after {
    content: ''; position: absolute; inset: 0; border-radius: 10px; pointer-events: none;
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-secondary) 25%, transparent);
  }
  .table-card table { width: 100%; border-collapse: collapse; table-layout: fixed; }
  .table-card th, .table-card td { padding: 8px; vertical-align: top; line-height: round(up, 1.193em, 1px); overflow-wrap: break-word; }
  .table-card th { font-weight: 600; background: var(--ph-color-input); }
  .table-card thead tr { border-bottom: 1px solid color-mix(in srgb, var(--ph-color-separator) 30%, transparent); }
  .table-card tbody tr + tr { border-top: 1px solid color-mix(in srgb, var(--ph-color-separator) 12%, transparent); }

  .rule { padding: 4px 0; }
  .rule span { display: block; height: 1px; background: var(--ph-color-separator); }
</style>
