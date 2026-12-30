<!--
  The Composer example (ComposerComparison): Composer.js above the conversation's composer box
  (composer/model.ts composerTree) built from the same sample model, each in the page's 764-point
  column, with the same demo state as the JavaScript page: the draft, the mode, the provider, the
  model and effort, the popovers and the last action. The box's editor is the conversation's own
  CodeMirror ChatEditor in its slot; its Skills button (the conversation's plugins slot) and its
  schedule button (whose popover content stays native) are the same atoms the JavaScript page
  composes. Identifiers take the "native-" prefix.
-->
<script lang="ts">
  import type { PluginNode } from '../../atoms/types'
  import { TreeBuilder } from '../../shell/board/model'
  import ChatEditor from '../../shell/composer/ChatEditor.svelte'
  import { composerTree, type ComposerItem, type ComposerModel } from '../../shell/composer/model'
  import ExamplePage from '../ExamplePage.svelte'
  import { prefixed, samples } from '../samples'
  import Demo from './Demo.svelte'

  const sample = samples.composer as ComposerModel & { model: NonNullable<ComposerModel['model']>; schedule: NonNullable<ComposerModel['schedule']> }

  let draft = $state('')
  let mode = $state<'default' | 'plan' | 'goal'>('default')
  let provider = $state('claude')
  let modelID = $state('claude-sonnet-5-5')
  let effort = $state('medium')
  let pickerOpen = $state(false)
  let scheduleOpen = $state(false)
  let optimized = $state(false)
  let last = $state('none')

  const goal = $derived(mode === 'goal')
  const plan = $derived(mode === 'plan')
  const placeholder = $derived(goal ? 'Set a goal to keep pursuing' : sample.placeholder)

  const model = $derived.by((): ComposerModel => {
    const picked = sample.model.models.find(option => option.id === modelID)!
    const effortChoice = sample.model.effortChoices.find(choice => choice.value === effort)!
    const title = provider === 'codex' ? 'Codex' : 'Claude'
    return {
      ...sample, placeholder, plugins: true,
      plan: { ...sample.plan, on: plan },
      optimizedContext: { ...sample.optimizedContext!, on: optimized },
      goal: { ...sample.goal!, on: goal },
      startImplementing: plan ? sample.startImplementing : undefined,
      provider: { ...sample.provider, title, value: provider, label: `Provider: ${title}`,
        items: sample.provider.items.map((item: ComposerItem) => ({ ...item, checked: item.id === provider })) },
      model: { ...sample.model, name: picked.title, effort: effortChoice.label, label: `Model: ${picked.title}, effort: ${effortChoice.label}`,
        open: pickerOpen, selectedEffort: effort, models: sample.model.models.map(option => ({ ...option, checked: option.id === modelID })) },
      schedule: { ...sample.schedule, open: scheduleOpen },
      primary: { ...sample.primary, disabled: draft.trim() === '' && !goal }
    }
  })

  function send() { last = `send ${draft}`; draft = '' }

  /** The Skills button the conversation's plugins slot holds (Composer.js SkillsButton). */
  const skillsButton = (b: TreeBuilder) => b.node('Button', { testID: 'open-skills-button', label: 'Skills', help: 'Skills' }, [
    b.node('Icon', { name: 'sparkles' })
  ], () => { last = 'skills' }, ['onPress'])

  /** The schedule button and its popover, whose content stays native (Composer.js ScheduleButton). */
  function scheduleButton(b: TreeBuilder): PluginNode {
    const on = model.schedule!.on
    return b.keyed('schedule-popover', 'Popover', { isPresented: scheduleOpen, arrowEdge: 'top', inset: 0, spacing: 0, testID: 'schedule-popover' }, [
      b.node('Button', { testID: 'schedule-task-button', label: 'Schedule', value: on ? 'On' : 'Off', help: model.schedule!.help }, [
        b.node('Panel', { fill: 'accent', fillOpacity: on ? 0.14 : 0, cornerRadius: 13, width: 26, height: 26, padding: 0 }, [
          b.node('Icon', { name: on ? 'clock.fill' : 'clock', size: 12, weight: 'medium', color: on ? 'accent' : 'secondary' })
        ])
      ], () => { last = scheduleOpen ? 'schedule closed' : 'schedule open'; scheduleOpen = !scheduleOpen }, ['onPress']),
      b.node('Text', { text: 'The schedule hint stays native.', size: 12, padding: 12, testID: 'schedule-hint' })
    ], event => { if (event === 'onDismiss') { scheduleOpen = false; last = 'schedule closed' } }, ['onDismiss'])
  }

  /** `node` with its plugins and schedule slots filled by atoms. */
  function filled(node: PluginNode, fill: Record<string, () => PluginNode>): PluginNode {
    if (node.type === '#slot' && node.text && fill[node.text]) return fill[node.text]()
    return node.children ? { ...node, children: node.children.map(child => filled(child, fill)) } : node
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const box = composerTree(model, {
      attach: () => { last = 'attach' },
      togglePlan: () => { last = plan ? 'plan off' : 'plan on'; mode = plan ? 'default' : 'plan' },
      toggleOptimizedContext: () => { last = optimized ? 'optimized context off' : 'optimized context on'; optimized = !optimized },
      toggleGoal: () => { last = goal ? 'goal off' : 'goal on'; mode = goal ? 'default' : 'goal' },
      startImplementing: () => { mode = 'default'; last = 'start implementing' },
      showRepositoryPicker: () => { last = 'repository picker' },
      provider: id => { provider = id; last = `provider ${id}` },
      toggleModelPicker: () => { last = pickerOpen ? 'model picker closed' : 'model picker open'; pickerOpen = !pickerOpen },
      dismissModelPicker: () => { pickerOpen = false; last = 'model picker closed' },
      selectModel: id => { modelID = id; last = `model ${id}` },
      selectEffort: value => { effort = value; last = `effort ${value}` },
      toggleSchedule: () => {}, dismissSchedule: () => {}, queue: () => {},
      primary: () => send()
    }, b).tree
    // The box fills its 764-point column, as the conversation's fills the composer's (the JavaScript
    // box gets there through its Editor atom, which stretches; the native editor slot can't widen it).
    box.props = { ...box.props, fillWidth: true }
    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: 'native-last-action' }),
      b.node('Stack', { axis: 'v', width: 764 }, [prefixed(filled(box, { plugins: () => skillsButton(b), schedule: () => scheduleButton(b) }), 'native-')])
    ])
    return { tree, builder: b }
  })
</script>

{#snippet editor()}
  <!-- The ChatEditor's own identifiers are fixed; this names the box's editor for the comparison. -->
  <div class="editor" data-testid="native-message-composer-scroll-view">
    <ChatEditor text={draft} {placeholder} change={text => { if (text !== draft) { draft = text; last = 'edit' } }} submit={() => { last = `submit ${draft}`; draft = '' }} steer={() => { last = 'steer' }} />
  </div>
{/snippet}

<ExamplePage title="Composer" page="Composer" id="composer" width={784} stacked>
  {#snippet native()}<Demo {built} slots={{ editor }} />{/snippet}
</ExamplePage>

<style>
  .editor { align-self: stretch; width: 100%; min-width: 0; }
</style>
