/** Settings' tabs, as WorkspaceSettingsView has them: each one's title and the width of its form, which macOS's Settings window takes. */
export const settingsTabs = {
  general: { title: 'General', width: 560 },
  'system-prompts': { title: 'System Prompts', width: 640 }
} as const
export type SettingsTab = keyof typeof settingsTabs
