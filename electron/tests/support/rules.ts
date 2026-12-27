import type { Locator, Page } from '@playwright/test'
import { join } from 'node:path'
import { expect, type Playhouse } from './playhouse'
import { clickMenuItem, openSkillsPage, restPointerOffList, revealHint, selectKind, skillsHome } from './skills'

/**
 * The Rules tab's helpers, as PlayhouseUITestSupport01's rules helpers: Claude's configuration
 * and the managed folder in the test bundle's skills home, the rule catalog the CLI reports,
 * opening the Rules list, its hints, badges, switches and menus.
 */

export const rulesClaudeConfig = (playhouse: Playhouse) => join(skillsHome(playhouse), '.claude')
export const rulesManaged = (playhouse: Playhouse) => join(skillsHome(playhouse), 'managed/ClaudeCode')

export function ruleCatalog(playhouse: Playhouse, taskID?: string): Record<string, any> {
  return playhouse.cli('rules', 'list', ...(taskID ? ['--task', taskID] : []))
}

/** Every rule in the catalog by ID, across repositories, global and managed. */
export function rulesByID(catalog: Record<string, any>): Record<string, Record<string, any>> {
  const rules = [...(catalog.repositories ?? []).flatMap((section: any) => section.rules ?? []), ...(catalog.global ?? []), ...(catalog.managed ?? [])]
  return Object.fromEntries(rules.map((rule: any) => [rule.id, rule]))
}

/** A repository rule's ID, as the daemon names it from the repository's stored path. */
export const repoRuleID = (playhouse: Playhouse, repository: string, name: string) => `repo:${playhouse.stored(repository)}#${name}`

export async function openRulesPage(page: Page) {
  await openSkillsPage(page)
  await expect(page.getByTestId('skills-title'), 'The page is titled Skills, Rules & MCP.').toHaveAttribute('aria-label', 'Skills, Rules & MCP')
  await selectKind(page, 'rules')
  await expect(page.getByTestId('rules-page'), 'The Rules picker shows the rules.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('rules-loading'), 'The rules finish loading.').toHaveCount(0, { timeout: 10_000 })
}

export const revealRuleHint = (page: Page, key: string) => revealHint(page, `rule-hint-${key}`, `rule-row-${key}`)

/** A detail shown only in a rule's hover hint (`rule-<field>-<key>`): rests on its row, then returns it. */
export async function hintDetail(page: Page, identifier: string): Promise<Locator> {
  const field = ['summary', 'paths', 'linked', 'native', 'issue', 'always-on', 'shared', 'location'].find(name => identifier.startsWith(`rule-${name}-`))
  if (!field) throw Error(`${identifier} is not a rule hint detail.`)
  await revealRuleHint(page, identifier.slice(`rule-${field}-`.length))
  return page.getByTestId(identifier)
}

/** The agents a rule row's provider icon names (`-both` for every agent), or none when it shows no icon. */
export async function rowProviders(page: Page, key: string): Promise<string[]> {
  const row = page.getByTestId(`rule-row-${key}`)
  await expect(row, `rule-row-${key} is listed.`).toBeVisible({ timeout: 10_000 })
  const base = `rule-provider-${key}-`
  const marks = await row.locator(`[data-testid^="${base}"]`).evaluateAll(elements => elements.map(element => element.getAttribute('data-testid') ?? ''))
  if (marks.length === 0) return []
  const suffix = marks[0].slice(base.length)
  return suffix === 'both' ? ['claude', 'codex', 'opencode'] : suffix.split('-').sort()
}

/** The provider icon on a row, looked up without resting the pointer there. */
export const rowBadge = (page: Page, key: string, suffix: string) => page.getByTestId(`rule-row-${key}`).getByTestId(`rule-provider-${key}-${suffix}`)

export const ruleToggle = (page: Page, key: string) => page.getByTestId(`rule-toggle-${key}`)
export const expectToggle = (page: Page, key: string, on: boolean, message: string, timeout = 10_000) =>
  expect(ruleToggle(page, key), message).toHaveAttribute('aria-checked', on ? 'true' : 'false', { timeout })

/** Whether a row sits in a section of the one sectioned list. */
export const isListed = (page: Page, row: string, section: string) => page.getByTestId(section).getByTestId(row).count().then(count => count > 0)

/** Opens a rule's actions menu once no panel covers it, and checks each row shows once. */
export async function openRuleActions(page: Page, key: string) {
  await expect(page.getByTestId('rule-editor-panel')).toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByTestId('new-rule-panel')).toHaveCount(0, { timeout: 10_000 })
  await restPointerOffList(page)
  await page.getByTestId(`rule-actions-${key}`).click()
  const menu = page.locator('.ph-ctl-menu')
  await expect(menu.getByText('Reveal in Finder'), `${key}'s actions menu opens.`).toBeVisible({ timeout: 5_000 })
  const titles = await menu.locator('.ph-ctl-menu-title').allTextContents()
  expect(new Set(titles).size, `Each menu row is shown once: ${titles}`).toBe(titles.length)
  expect(titles.every(title => title.trim() !== ''), 'No menu row is empty.').toBe(true)
  return menu
}

export const clickRuleMenuItem = (page: Page, key: string, itemID: string) => clickMenuItem(page, `rule-actions-${key}`, itemID)

/** Clicks a control that opens a panel, and waits for the panel. */
export async function openPanel(page: Page, panel: string, control: Locator) {
  await control.click()
  await expect(page.getByTestId(panel), `${panel} opens.`).toBeVisible({ timeout: 10_000 })
}

/** Chooses an option of a pop-up (menu style) Segmented by its label. */
export async function choosePopUp(page: Page, testID: string, label: string) {
  await page.getByTestId(testID).locator('.ph-segmented-popup').click()
  const item = page.getByRole('menuitemcheckbox', { name: label })
  await expect(item, `${testID} offers ${label}.`).toBeVisible({ timeout: 5_000 })
  await item.click()
}

type Box = { x: number; y: number; width: number; height: number }
const frame = async (page: Page, testID: string): Promise<Box> => {
  const box = await page.getByTestId(testID).first().boundingBox()
  expect(box, `${testID} is on screen.`).not.toBeNull()
  return box!
}
const midY = (box: Box) => box.y + box.height / 2

/**
 * assertSkillsModalLayout: the header holds the page's icon, the kind tabs and the close button,
 * then the list's search fills a row beside its New button and the anchors sit on their own row.
 */
export async function assertModalLayout(page: Page, search: string, newButton: string, anchors: string) {
  const [title, close, tabs, field, created, jump, card] = await Promise.all(
    ['skills-title', 'skills-back-button', 'skills-kind-picker', search, newButton, anchors, 'skills-page'].map(id => frame(page, id)))
  expect(Math.abs(midY(close) - midY(title)), 'The close button sits level with the icon in the header.').toBeLessThanOrEqual(4)
  expect(Math.abs(midY(tabs) - midY(title)), 'The tabs sit in the header, beside its icon.').toBeLessThanOrEqual(4)
  expect(tabs.x, "The tabs follow the header's icon.").toBeGreaterThanOrEqual(title.x + title.width)
  expect(tabs.x + tabs.width, "The close button stays at the header's end.").toBeLessThanOrEqual(close.x)
  expect(field.y, 'The search row sits below the header.').toBeGreaterThanOrEqual(tabs.y + tabs.height)
  expect(Math.abs(midY(field) - midY(created)), 'The search and its New button share one row.').toBeLessThanOrEqual(8)
  expect(title.x, "The header's icon stays inside the card.").toBeGreaterThanOrEqual(card.x)
  expect(close.x + close.width, 'The close button stays inside the card.').toBeLessThanOrEqual(card.x + card.width + 1)
  expect(field.x - card.x, "The search starts at its row's start.").toBeLessThan(60)
  expect(created.x - (field.x + field.width), 'The search reaches its New button.').toBeLessThan(24)
  expect(field.width, 'The search fills its row.').toBeGreaterThan(card.width * 0.4)
  expect(created.x + created.width, 'The New button fits inside the card.').toBeLessThanOrEqual(card.x + card.width)
  expect(jump.y, 'The anchors sit on their own row below the search.').toBeGreaterThanOrEqual(field.y + field.height)
}

/** A row's controls fit the narrow card: the row stays inside it and its name keeps room to show. */
export async function assertRowFitsModal(page: Page, row: string, name: string) {
  const [card, rowBox, nameBox] = await Promise.all(['skills-page', row, name].map(id => frame(page, id)))
  expect(rowBox.x, `${row} starts inside the card.`).toBeGreaterThanOrEqual(card.x - 1)
  expect(rowBox.x + rowBox.width, `${row} ends inside the card.`).toBeLessThanOrEqual(card.x + card.width + 1)
  expect(nameBox.x, `${name} shows inside its row.`).toBeGreaterThanOrEqual(rowBox.x - 1)
  expect(nameBox.width, `${name} keeps room to show in the narrow card.`).toBeGreaterThan(40)
}

/** board list's task records. */
export const boardTasks = (playhouse: Playhouse): Record<string, any>[] => playhouse.cli('board', 'list').tasks
