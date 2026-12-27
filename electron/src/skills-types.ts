/**
 * The Skills, Rules & MCP page's records, as the daemon's `skills.*`, `rules.*` and `mcp.*`
 * commands report them (SkillCatalogModels.swift, RuleCatalog.swift, McpCatalogModels.swift).
 */

export type Provider = 'claude' | 'codex' | 'opencode'

/** One daemon command the page runs; main/skills.ts checks its arguments. */
export type SkillsOperation = { command: string; args: Record<string, unknown> }

export type SkillLocation = { path: string; layout: string; isSymlink?: boolean }

export type SkillRecord = {
  id: string; name: string; description: string; scope: 'repo' | 'global' | 'builtin' | 'private'
  repositoryPath?: string; rootPath?: string; folderPath?: string; locations: SkillLocation[]; providers: Provider[]
  enabled: boolean; editable: boolean; availableOutsidePlayhouse: boolean; conflict: boolean; issue?: string
  invocationName?: string; shadowedBy?: string; providerNote?: string
}

export type SkillRepository = { repositoryPath: string; rootPath: string; name: string; skills: SkillRecord[] }

export type SkillCatalog = { repositories: SkillRepository[]; global: SkillRecord[]; builtin: SkillRecord[]; providerTiming?: string }

export type RuleLocation = { path: string; layout: string; isSymlink?: boolean }

export type RuleRecord = {
  id: string; name: string; summary: string; scope: 'repo' | 'global' | 'managed'; repositoryPath?: string; rootPath?: string
  filePath: string; locations: RuleLocation[]; paths: string[]; nativeProviders: Provider[]; providers: Provider[]
  sharedWith: Provider[]; alwaysOnFor: Provider[]; enabled: boolean; editable: boolean; availableOutsidePlayhouse: boolean
  linkable: boolean; byteCount: number; issue?: string
}

export type RuleRepository = { repositoryPath: string; rootPath: string; name: string; rules: RuleRecord[] }

export type RuleCatalog = { repositories: RuleRepository[]; global: RuleRecord[]; managed: RuleRecord[] }

export type McpLocation = { path: string; layout: string; editable: boolean }

export type McpServerRecord = {
  id: string; name: string; scope: 'repo' | 'global' | 'managed'; repositoryPath?: string; rootPath?: string
  transport: 'stdio' | 'http' | 'sse'; summary: string; envNames: string[]; headerNames: string[]; locations: McpLocation[]
  nativeProviders: Provider[]; providers: Provider[]; sharedWith: Provider[]; alwaysOnFor: Provider[]; enabled: boolean
  editable: boolean; availableOutsidePlayhouse: boolean; linkable: boolean; conflict: boolean; issue?: string; limitation?: string
}

export type McpRepository = { repositoryPath: string; rootPath: string; name: string; servers: McpServerRecord[] }

export type McpCatalog = {
  repositories: McpRepository[]; global: McpServerRecord[]; managed: McpServerRecord[]; problems: { path: string; message: string }[]
}

export type McpServerConfig = {
  transport: 'stdio' | 'http' | 'sse'; command?: string; args?: string[]; env?: Record<string, string>; url?: string; headers?: Record<string, string>
}

export type McpServerStatus = { name: string; status: string; needsSignIn: boolean }

/** One provider's sign-in answer as `mcp.status` streams it (McpProviderStatusUpdate). */
export type McpProviderStatusUpdate = { provider: Provider; statuses: McpServerStatus[]; probing: string[]; complete: boolean; error?: string }

/** Every provider's sign-in answer (McpStatusReport): statuses, errors and probing servers by provider. */
export type McpStatusReport = {
  claude: McpServerStatus[]; codex: McpServerStatus[]; opencode: McpServerStatus[]
  errors: Record<string, string>; probing: Record<string, string[]>
}
