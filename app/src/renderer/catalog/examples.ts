/**
 * The catalog's composite examples, in the native sidebar's order (PluginCatalogView): each is a
 * page whose JavaScript composite sits beside the Electron composite built from the same sample.
 */
import type { Component } from 'svelte'
import AgentsInfoExample from './examples/AgentsInfoExample.svelte'
import ComposerExample from './examples/ComposerExample.svelte'
import DoneArchiveExample from './examples/DoneArchiveExample.svelte'
import KanbanColumnExample from './examples/KanbanColumnExample.svelte'
import RepositoryChipsExample from './examples/RepositoryChipsExample.svelte'
import SkillsPageExample from './examples/SkillsPageExample.svelte'
import TaskItemExample from './examples/TaskItemExample.svelte'
import TokenStatsExample from './examples/TokenStatsExample.svelte'

export const examples: { id: string; title: string; component: Component }[] = [
  { id: 'task-item', title: 'Task Item', component: TaskItemExample },
  { id: 'agents-info', title: 'Agents Info', component: AgentsInfoExample },
  { id: 'kanban-column', title: 'Kanban Column', component: KanbanColumnExample },
  { id: 'token-stats', title: 'Token Stats', component: TokenStatsExample },
  { id: 'skills-page', title: 'Skills Page', component: SkillsPageExample },
  { id: 'repository-chips', title: 'Repository Chips', component: RepositoryChipsExample },
  { id: 'composer', title: 'Composer', component: ComposerExample },
  { id: 'done-archive', title: 'Done Archive', component: DoneArchiveExample }
]
