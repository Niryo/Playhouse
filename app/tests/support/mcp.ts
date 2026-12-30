import type { Locator, Page } from '@playwright/test'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, type Playhouse } from './playhouse'
import { clickMenuItem, codexHome, openSkillsPage, revealHint, selectKind, skillsHome, writeFile } from './skills'

/**
 * The MCP tab's helpers, as PlayhouseUITestSupport01's MCP helpers: Claude Code's state file,
 * Codex's config.toml and the managed file in the test bundle's homes, the catalog the CLI
 * reports, opening the MCP list, its hints, badges, switches and menus.
 */

export const mcpClaudeState = (playhouse: Playhouse) => join(skillsHome(playhouse), '.claude.json')
export const mcpCodexConfig = (playhouse: Playhouse) => join(codexHome(playhouse), 'config.toml')
export const mcpManaged = (playhouse: Playhouse) => join(skillsHome(playhouse), 'managed/ClaudeCode/managed-mcp.json')

/** writeMcpJSON: pretty JSON with sorted keys. */
export function writeMcpJSON(path: string, value: unknown) {
  const sorted = (item: any): any => Array.isArray(item) ? item.map(sorted)
    : item && typeof item === 'object' ? Object.fromEntries(Object.keys(item).sort().map(key => [key, sorted(item[key])])) : item
  writeFile(path, JSON.stringify(sorted(value), null, 2))
}

export const readMcpJSON = (path: string): Record<string, any> => JSON.parse(readFileSync(path, 'utf8'))
export const readText = (path: string) => readFileSync(path, 'utf8')

/** A fixture's JSON-lines log, one object per line; empty while it is missing. */
export function logged(path: string): Record<string, any>[] {
  if (!existsSync(path)) return []
  return readFileSync(path, 'utf8').split('\n').filter(Boolean).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

export function mcpCatalog(playhouse: Playhouse, taskID: string): Record<string, any> {
  return playhouse.cli('mcp', 'list', '--task', taskID)
}

/** Every server in the catalog by ID, across repositories, global and managed. */
export function mcpServersByID(catalog: Record<string, any>): Record<string, Record<string, any>> {
  const servers = [...(catalog.repositories ?? []).flatMap((section: any) => section.servers ?? []), ...(catalog.global ?? []), ...(catalog.managed ?? [])]
  return Object.fromEntries(servers.map((server: any) => [server.id, server]))
}

/** A repository server's ID, as the daemon names it from the repository's stored path. */
export const repoServerID = (playhouse: Playhouse, repository: string, name: string) => `repo:${playhouse.stored(repository)}#${name}`

export async function openMcpPage(page: Page) {
  await openSkillsPage(page)
  await expect(page.getByTestId('skills-title'), 'The page is titled Skills, Rules & MCP.').toHaveAttribute('aria-label', 'Skills, Rules & MCP')
  await selectKind(page, 'mcp')
  await expect(page.getByTestId('mcp-page'), 'The MCP picker shows the servers.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('mcp-loading'), 'The servers finish loading.').toHaveCount(0, { timeout: 10_000 })
}

export const revealMcpHint = (page: Page, key: string) => revealHint(page, `mcp-hint-${key}`, `mcp-row-${key}`)

/** A detail shown only in a server's hover hint (`mcp-<field>-<key>`): rests on its row, then returns it. */
export async function hintDetail(page: Page, identifier: string): Promise<Locator> {
  const field = ['summary', 'transport', 'native', 'env', 'issue', 'limitation', 'always-on', 'shared', 'location'].find(name => identifier.startsWith(`mcp-${name}-`))
  if (!field) throw Error(`${identifier} is not an MCP hint detail.`)
  await revealMcpHint(page, identifier.slice(`mcp-${field}-`.length))
  return page.getByTestId(identifier)
}

/** The agents a server row's provider icon names (`-both` for every agent), or none when it shows no icon. */
export async function rowProviders(page: Page, key: string): Promise<string[]> {
  const row = page.getByTestId(`mcp-row-${key}`)
  await expect(row, `mcp-row-${key} is listed.`).toBeVisible({ timeout: 10_000 })
  const base = `mcp-provider-${key}-`
  const marks = await row.locator(`[data-testid^="${base}"]`).evaluateAll(elements => elements.map(element => element.getAttribute('data-testid') ?? ''))
  if (marks.length === 0) return []
  const suffix = marks[0].slice(base.length)
  return suffix === 'both' ? ['claude', 'codex', 'opencode'] : suffix.split('-').sort()
}

export const rowBadge = (page: Page, key: string, suffix: string) => page.getByTestId(`mcp-row-${key}`).getByTestId(`mcp-provider-${key}-${suffix}`)

export const mcpToggle = (page: Page, key: string) => page.getByTestId(`mcp-toggle-${key}`)
export const expectToggle = (page: Page, key: string, on: boolean, message: string, timeout = 10_000) =>
  expect(mcpToggle(page, key), message).toHaveAttribute('aria-checked', on ? 'true' : 'false', { timeout })

/** accessibleLabelOrValue: an element's label, else its text. */
export async function labelOf(locator: Locator): Promise<string> {
  if (await locator.count() === 0) return ''
  return locator.first().evaluate(element => element.getAttribute('aria-label') ?? element.textContent ?? '')
}

export const clickMcpMenuItem = (page: Page, key: string, itemID: string) => clickMenuItem(page, `mcp-actions-${key}`, itemID)

/** Clicks a server's name, which opens its editor. */
export async function openServer(page: Page, key: string) {
  const name = page.getByTestId(`mcp-name-${key}`)
  await name.scrollIntoViewIfNeeded()
  await name.click()
  await expect(page.getByTestId('mcp-editor-panel'), `Clicking ${key} opens its editor.`).toBeVisible({ timeout: 10_000 })
}

/** Closes the editor with its Cancel or Close button. */
export async function closeEditor(page: Page) {
  await page.getByTestId('mcp-editor-cancel').click()
  await expect(page.getByTestId('mcp-editor-panel')).toHaveCount(0, { timeout: 5_000 })
}
