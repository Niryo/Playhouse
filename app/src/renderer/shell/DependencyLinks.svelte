<!--
  The task header's dependencies (TaskDependencyLinks), from the same atoms: a Dependencies button
  beside the status opening a popover that lists the tasks this one waits for, in order, each a
  link in its status's color that opens its task, or says there are none; and Add dependencies,
  a sheet that searches the board's other tasks (task dependency choices) and saves the selected
  ones in the order they were chosen (task dependency add). A refused save, such as a cycle,
  stays in the sheet with its reason. The links follow the store as dependencies change status.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { MemberTask, Task } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import type { PluginNode } from '../atoms/types'
  import { accents, TreeBuilder, type Status } from './board/model'

  let { task, open }: { task: Task; open: (taskID: string) => void } = $props()

  let links: MemberTask[] = $state([])
  let showsPopover = $state(false)
  let showsPicker = $state(false)
  let choices: MemberTask[] | undefined = $state()
  let selection: string[] = $state([])
  let search = $state('')
  let error: string | undefined = $state()
  let saving = $state(false)

  async function loadLinks() {
    try { links = await window.playhouse.dependencies(task.id) } catch { /* The next change reads them again. */ }
  }
  onMount(() => {
    void loadLinks()
    return window.playhouse.onChange(() => void loadLinks())
  })

  // The picker's choices follow its search, 150 ms after the last keystroke.
  $effect(() => {
    if (!showsPicker) return
    const query = search.trim()
    let cancelled = false
    const timer = setTimeout(async () => {
      const result = await window.playhouse.dependencyChoices(task.id, query)
      if (cancelled) return
      if (result.ok) choices = result.value
      else error = result.message
    }, query ? 150 : 0)
    return () => { cancelled = true; clearTimeout(timer) }
  })

  function openPicker() {
    showsPopover = false
    choices = undefined
    selection = []
    search = ''
    error = undefined
    showsPicker = true
  }
  function closePicker() { if (!saving) showsPicker = false }

  async function submit() {
    if (saving || selection.length === 0) return
    saving = true
    error = undefined
    const result = await window.playhouse.organize({ op: 'task.dependency.add', taskID: task.id, dependencyIDs: [...selection] })
    saving = false
    if (result.ok) {
      showsPicker = false
      void loadLinks()
    } else {
      error = result.message
    }
  }

  const statusColor = (status: string) => accents[status as Status] ?? accents.Backlog
  function title(b: TreeBuilder, text: string, status: string, selected = false): PluginNode {
    const color = statusColor(status)
    return b.node('Stack', { axis: 'h', spacing: selected ? 5 : 8, align: 'center' }, [
      selected ? b.node('Icon', { name: 'checkmark', size: 11, color, width: 9 })
        : b.node('Stack', { fill: color, capsule: true, width: 6, height: 6, decorative: true }),
      b.node('Text', { text, size: 11, weight: 'semibold', color, lineLimit: 1 })
    ])
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }
    const popover = b.node('Popover', { isPresented: showsPopover, arrowEdge: 'bottom', width: 420, inset: 12 }, [
      b.node('Button', { style: 'bordered', controlSize: 'small', testID: 'task-header-dependencies' }, [b.node('Text', { text: task.dependencyIDs.length ? `Dependencies (${task.dependencyIDs.length})` : 'Add dependency', size: 11 })],
        press(task.dependencyIDs.length ? () => { showsPopover = !showsPopover } : openPicker), ['onPress']),
      b.node('Stack', { spacing: 10, align: 'leading', group: true, testID: 'task-dependencies-popover', fillWidth: true }, [
        links.length === 0
          ? b.node('Text', { text: 'No dependencies', size: 12, color: 'secondary', testID: 'task-dependencies-empty' })
          : b.node('Scroll', { spacing: 7, maxHeight: 250, fillWidth: true }, links.map(link => b.node('Button', {
            style: 'plain', testID: `task-header-dependency-${link.id}`, label: link.title, value: link.status, help: `Open ${link.title} · ${link.status}`
          }, [title(b, link.title, link.status)], press(() => { showsPopover = false; open(link.id) }), ['onPress']))),
        b.node('Button', { style: 'bordered', controlSize: 'small', testID: 'task-dependencies-add' }, [b.node('Text', { text: 'Add dependencies' })],
          press(openPicker), ['onPress'])
      ])
    ], event => { if (event === 'onDismiss') showsPopover = false }, ['onDismiss'])

    const content: PluginNode[] = [
      b.keyed('dependencies-search', 'TextField', { text: search, placeholder: 'Search tasks', testID: 'task-dependencies-search', fillWidth: true }, [],
        (event, value) => { if (event === 'onChange') search = value ?? '' }, ['onChange'])
    ]
    if (choices) {
      content.push(choices.length === 0
        ? b.node('Text', { text: search.trim() ? 'No matching tasks' : 'No tasks available', size: 12, color: 'secondary', testID: 'task-dependencies-no-choices' })
        : b.node('Scroll', { spacing: 2, maxHeight: 300, fillWidth: true }, choices.map(choice => {
          const selected = selection.includes(choice.id)
          return b.node('Button', { style: 'plain', disabled: saving, testID: `task-dependencies-choice-${choice.id}`, label: choice.title, value: selected ? 'Selected' : choice.status, fillWidth: true }, [
            b.node('Stack', { axis: 'h', spacing: 8, fill: 'accent', fillOpacity: selected ? 0.14 : 0, cornerRadius: 6, fillWidth: true, paddingX: 10, paddingY: 9, align: 'center' }, [
              title(b, choice.title, choice.status, selected),
              b.node('Spacer'),
              b.node('Text', { text: choice.status, size: 11, color: 'secondary', fixedSize: true, lineLimit: 1 })
            ])
          ], press(() => { selection = selected ? selection.filter(id => id !== choice.id) : [...selection, choice.id] }), ['onPress'])
        })))
    } else if (!error) {
      content.push(b.node('Spinner'))
    }
    if (error) content.push(b.node('Text', { text: error, size: 12, color: 'red', wrap: true, testID: 'task-dependencies-error', fillWidth: true }))
    content.push(b.node('Stack', { axis: 'h', spacing: 8, fillWidth: true }, [
      b.node('Spacer'),
      b.node('Button', { style: 'bordered', disabled: saving }, [b.node('Text', { text: 'Cancel' })], press(closePicker), ['onPress']),
      b.node('Button', { style: 'prominent', disabled: saving || selection.length === 0, testID: 'task-dependencies-save' },
        [b.node('Text', { text: selection.length ? `Add dependencies (${selection.length})` : 'Add dependencies' })], press(() => void submit()), ['onPress'])
    ]))
    const picker = b.node('Modal', {
      isPresented: showsPicker, title: 'Add dependencies', subtitle: task.title,
      testID: 'task-dependencies-picker', dismissible: !saving, width: 520
    }, // Keyed, as the choices above it in the count change while the reader types in its search field.
      [popover, b.keyed('dependencies-content', 'Stack', { spacing: 16, align: 'leading', fillWidth: true }, content)], event => { if (event === 'onDismiss') closePicker() }, ['onDismiss'])
    return { tree: picker, builder: b }
  })
  setParentAxis('h')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
