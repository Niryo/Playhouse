<!--
  The Rename sheet (RenameTaskSheet), built from the same atoms: the dialog title, the title field
  (filled with the current title) and Cancel and Save; Save is off while the trimmed title is
  blank and saves the trimmed title. Escape cancels; Return in the field saves.
-->
<script lang="ts">
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { TreeBuilder } from './model'

  let { title: initial, save, cancel, dialogTitle = 'Rename task', actionTitle = 'Save', placeholder = 'Task title' }: {
    title: string; save: (title: string) => void; cancel: () => void
    dialogTitle?: string; actionTitle?: string; placeholder?: string
  } = $props()

  // svelte-ignore state_referenced_locally
  let title = $state(initial)
  const normalized = $derived(title.trim())

  function submit() {
    if (normalized) save(normalized)
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const sheet = b.node('Stack', { spacing: 16, align: 'leading', width: 420, paddingX: 24, paddingY: 24 }, [
      b.node('Text', { text: dialogTitle, size: 19, weight: 'semibold', design: 'rounded' }),
      b.node('TextField', { text: title, placeholder, testID: 'rename-task-title-field', fillWidth: true, autoFocus: true }, [], (event, value) => {
        if (event === 'onChange') title = value ?? ''
        else if (event === 'onSubmit') submit()
      }, ['onChange', 'onSubmit']),
      b.node('Stack', { axis: 'h' }, [
        b.node('Spacer'),
        b.node('Button', { style: 'automatic', shortcut: 'cancel', help: 'Cancel' }, [b.node('Text', { text: 'Cancel' })],
          event => { if (event === 'onPress') cancel() }, ['onPress']),
        b.node('Button', { style: 'prominent', disabled: !normalized, testID: 'save-task-rename-button', help: actionTitle },
          [b.node('Text', { text: actionTitle })], event => { if (event === 'onPress') submit() }, ['onPress'])
      ])
    ])
    const tree = b.node('Modal', { isPresented: true, inset: 0, spacing: 0, testID: 'rename-task-sheet', label: dialogTitle },
      [b.node('Stack', { width: 0, height: 0 }), sheet], event => { if (event === 'onDismiss') cancel() }, ['onDismiss'])
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="presenter"><AtomNode node={built.tree} /></div>

<style>
  .presenter { position: absolute; width: 0; height: 0; overflow: hidden; }
</style>
