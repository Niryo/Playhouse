import { spawnSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { captureElement, expect, test, type Playhouse } from './support/playhouse'
import { openCatalog, selectAtom } from './support/catalog'
import { decodePNG, pixel } from './support/pixels'

const CASE = 'test_markdown_atom_renders_formatted_markdown'

type Node = { type: string; props?: Record<string, unknown>; text?: string; children?: Node[] }
type Render = { errors: string[]; tree: Node }

function markdownNode(testID: string, tree: Node): Node | undefined {
  if (tree.props?.testID === testID) return tree
  for (const child of tree.children ?? []) {
    const found = markdownNode(testID, child)
    if (found) return found
  }
}
const markdownStrings = (node: Node) => (node.children ?? []).filter(child => child.type === '#text').map(child => child.text ?? '').join('')

/** Renders a plugin source with the CLI, as the native renderMarkdownPlugin. */
function renderMarkdownPlugin(playhouse: Playhouse, source: string, failing = false): Render {
  const file = join(playhouse.root, `plugin-markdown-${Math.random().toString(36).slice(2, 10)}.js`)
  writeFileSync(file, source)
  if (!failing) return playhouse.cli<Render>('plugin', 'render', '--file', file)
  // A plugin with errors still reports its render, with exit status 1.
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), ['plugin', 'render', '--file', file], { env: playhouse.env, encoding: 'utf8' })
  expect(result.status, `${source} exits 1`).toBe(1)
  return JSON.parse(result.stdout.trim().split('\n').pop() ?? '{}').result as Render
}

/** The text a locator shows, as the native static text's label. */
const shown = (scope: Locator, text: string | RegExp) => scope.getByText(text, { exact: typeof text === 'string' })

const clipboard = (app: ElectronApplication) => app.evaluate(({ clipboard }) => clipboard.readText())
const setClipboard = (app: ElectronApplication, text: string) => app.evaluate(({ clipboard }, value) => clipboard.writeText(value), text)
const press = (page: Page, key: string) => page.keyboard.press(`ControlOrMeta+${key}`)

// case-contract: test_markdown_atom_renders_formatted_markdown | The Plugin Catalog lists the Markdown atom, whose page renders Markdown atoms into formatted native text with no plugin error: its skill sample shows its frontmatter as a table of its entries (release-notes) with no raw --- fences, a heading without its # marks that is taller than the body text, a paragraph whose bold, italic and inline code show without their markers, bullet and numbered list items, a quote with a leading bar, all in one selectable text view whose select-all copy takes the heading, list and quote together as shown text (no Markdown marks, frontmatter or code), while a Markdown without selectable lets nothing be selected or copied; a Swift code block card, a table with its cells and the text after a rule; a Markdown whose frontmatter is hide shows only its body, and a Markdown given raw string children renders them as Markdown (a heading without its ## marks). `plugin render` reports a Markdown atom from its text prop or from its string children with no errors and its props as given, including the raw quote marker in the catalog source, while a frontmatter other than table or hide, a mistyped size or selectable, an atom child, or an event the atom doesn't raise is reported in errors with exit 1.
test('test_markdown_atom_renders_formatted_markdown', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-atom-Markdown'), 'The Plugin Catalog lists the Markdown atom.').toBeVisible()
  await selectAtom(catalog, 'Markdown')
  const skill = catalog.getByTestId('markdown-skill')
  await expect(skill, 'The Markdown page renders its atoms.').toBeVisible({ timeout: 10_000 })
  await expect(catalog.getByTestId('plugin-error'), 'The Markdown page renders without a plugin error.').toHaveCount(0)
  await expect(shown(catalog.getByTestId('markdown-skill-frontmatter'), 'release-notes'), 'The frontmatter shows as a table of its entries.')
    .toBeVisible()
  expect(await skill.innerText(), "The raw frontmatter fences don't show.").not.toContain('---')
  const heading = shown(skill, 'Release notes')
  await expect(heading, 'The heading shows without its # marks.').toBeVisible()
  await expect(shown(skill, '# Release notes'), "The heading's marks don't show.").toHaveCount(0)
  await expect(shown(skill, 'Summarize merged changes from git log, briefly.'), 'Bold, italic and inline code show without their markers.')
    .toBeVisible()
  const item = skill.locator('li').filter({ hasText: /^•\s*Group changes by area\.$/ })
  await expect(item, 'A bullet list item renders.').toBeVisible()
  expect((await heading.boundingBox())!.height, 'The heading is larger than the body text.')
    .toBeGreaterThan((await item.boundingBox())!.height)
  await expect(skill.locator('li').filter({ hasText: /^1\.\s+Collect the changes$/ }), 'A numbered list item renders with its number.')
    .toBeVisible()
  // The heading, paragraph, list items and quote share one selectable text region, while the code
  // block stays in its own card.
  const prose = skill.locator('[data-testid^="markdown-skill-prose-"]').first()
  await expect(prose, 'The prose renders as one text view.').toBeVisible()
  const proseText = await prose.innerText()
  for (const text of ['Release notes', 'Summarize merged changes', 'Group changes by area.', 'Collect the changes', 'Keep it short.']) {
    expect(proseText, `The prose run holds ${text}`).toContain(text)
  }
  expect(proseText, 'The code block is not part of the prose text.').not.toContain('changes.map')
  const quote = shown(skill, 'Keep it short.')
  await expect(quote, 'A quote renders without its > mark.').toBeVisible()
  // Sample the middle of the 3-point bar and the blank gutter before the quote text.
  const proseBox = (await prose.boundingBox())!
  const quoteBox = (await quote.boundingBox())!
  const bitmap = decodePNG(await prose.screenshot({ scale: 'css' }))
  const y = Math.round(quoteBox.y + quoteBox.height / 2 - proseBox.y)
  const [bar, gutter] = [pixel(bitmap, 1, y), pixel(bitmap, 7, y)]
  expect(Math.abs(bar[0] - gutter[0]) / 255, "The quote's leading bar contrasts with its gutter.").toBeGreaterThan(0.08)

  await prose.click()
  await press(catalog, 'a')
  await captureElement(skill, CASE, 'markdown-prose-selected')
  await setClipboard(app, '')
  await press(catalog, 'c')
  await expect.poll(() => clipboard(app)).not.toBe('')
  const copied = await clipboard(app)
  expect(copied.includes('Release notes') && copied.includes('Group changes by area.') && copied.includes('Keep it short.'),
    `Selecting the prose and copying takes the heading, the list and the quote together: ${copied}`).toBe(true)
  expect(copied.includes('# ') || copied.includes('name:') || copied.includes('release-notes') || copied.includes('**') ||
    copied.includes('changes.map'),
    `The copy is the text as shown, without Markdown marks, frontmatter or the code card: ${copied}`).toBe(false)

  const hidden = catalog.getByTestId('markdown-hidden-frontmatter')
  // A Markdown without selectable shows its text but doesn't let it be selected.
  const unselectable = hidden.locator('[data-testid^="markdown-hidden-frontmatter-prose-"]').first()
  await expect(unselectable, "The non-selectable Markdown's prose renders as a text view.").toBeVisible()
  await setClipboard(app, 'unselectable-sentinel')
  await unselectable.dblclick()
  await press(catalog, 'a')
  await press(catalog, 'c')
  expect(await catalog.evaluate(() => getSelection()?.toString() ?? ''), 'Nothing is selected in a non-selectable Markdown.').toBe('')
  expect(await clipboard(app), 'Double-clicking and selecting all in a non-selectable Markdown selects nothing to copy.')
    .toBe('unselectable-sentinel')
  await expect(shown(skill, 'Swift'), 'A fenced block shows as a code card named for its language.').toBeVisible()
  await expect(shown(skill, 'Area'), 'A table shows its header.').toBeVisible()
  await expect(shown(skill, 'App'), 'A table shows its cells.').toBeVisible()
  await expect(shown(skill, 'The end.'), 'The text after a rule renders.').toBeVisible()
  await expect(shown(hidden, 'Only the body shows.'), 'A Markdown with frontmatter hide shows its body.').toBeVisible()
  await expect(shown(hidden, 'hidden'), "Hidden frontmatter doesn't show.").toHaveCount(0)
  await expect(catalog.getByTestId('markdown-hidden-frontmatter-frontmatter')).toHaveCount(0)
  await expect(shown(catalog.getByTestId('markdown-children'), 'From string children'), 'Raw string children render as Markdown.')
    .toBeVisible()
  await captureElement(catalog.getByTestId('plugin-catalog-surface'), CASE, 'markdown-atom-page')
  await captureElement(skill, CASE, 'markdown-skill-sample')

  const page = playhouse.cli<Render>('plugin', 'render', '--page', 'Markdown')
  expect(page.errors, 'The Markdown catalog page renders without errors').toEqual([])
  const skillProps = markdownNode('markdown-skill', page.tree)?.props ?? {}
  expect(skillProps.frontmatter).toBe('table')
  expect(skillProps.selectable).toBe(true)
  expect(String(skillProps.text)).toMatch(/^---\nname: release-notes\n/)
  expect(String(skillProps.text), 'The catalog source keeps its raw quote marker.').toContain('\n> Keep it short.')
  const hiddenProps = markdownNode('markdown-hidden-frontmatter', page.tree)?.props ?? {}
  expect(hiddenProps.frontmatter).toBe('hide')
  expect(hiddenProps.size).toBe(11)
  expect(hiddenProps.color).toBe('secondary')
  const childrenNode = markdownNode('markdown-children', page.tree)!
  expect(childrenNode.type).toBe('Markdown')
  expect(markdownStrings(childrenNode), "A Markdown's raw string children are its source.")
    .toBe('## From string children\nA Markdown atom also reads its raw strings.')

  const rendered = renderMarkdownPlugin(playhouse, 'Playhouse.render(h(Markdown, { text: "# Title\\n**bold** and `code`", size: 14, testID: "doc" }));')
  expect(rendered.errors, 'A plugin renders a Markdown atom from its text prop').toEqual([])
  const doc = markdownNode('doc', rendered.tree)!
  expect(doc.type).toBe('Markdown')
  expect(doc.props?.text).toBe('# Title\n**bold** and `code`')
  expect(doc.props?.size).toBe(14)
  const fromStrings = renderMarkdownPlugin(playhouse, 'Playhouse.render(h(Markdown, { testID: "doc" }, "- one\\n", "- two"));')
  expect(fromStrings.errors, 'A plugin renders a Markdown atom from string children').toEqual([])
  expect(markdownStrings(markdownNode('doc', fromStrings.tree)!)).toBe('- one\n- two')

  for (const [source, message] of [
    ['Playhouse.render(h(Markdown, { frontmatter: "show" }, "x"));', '<Markdown> has an invalid prop: frontmatter: expected "table" or "hide", found "show"'],
    ['Playhouse.render(h(Markdown, { size: "large" }, "x"));', '<Markdown> has an invalid prop: size: expected a number, found a string'],
    ['Playhouse.render(h(Markdown, { selectable: "yes" }, "x"));', '<Markdown> has an invalid prop: selectable: expected a boolean, found a string'],
    ['Playhouse.render(h(Markdown, null, h(Text, null, "x")));', "<Markdown> can't hold <Text>"],
    ['Playhouse.render(h(Markdown, { onLink: function () {} }, "x"));', '<Markdown> has no event "onLink"']
  ]) {
    const failed = renderMarkdownPlugin(playhouse, source, true)
    expect(failed.errors.some(error => error.includes(message)), `${source} reports ${message}: ${JSON.stringify(failed)}`).toBe(true)
  }
})
