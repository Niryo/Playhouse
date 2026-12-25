<!--
  The board search (boardSearchBar), built from atoms: a magnifying glass, the field, which takes
  the keyboard as it appears and on each new `focusRequest`, the match count and Clear while it
  has text, and Close. Escape in the field closes it too.
-->
<script lang="ts">
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { TreeBuilder } from './model'

  let { text, matches, focusRequest, change, close }: {
    text: string; matches: number; focusRequest: number; change: (text: string) => void; close: () => void
  } = $props()

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = b.node('Stack', {
      axis: 'h', spacing: 9, group: true, cornerRadius: 12, stroke: 'primary', strokeOpacity: 0.12, strokeWidth: 1,
      material: 'regular', shadow: 10, shadowOpacity: 0.10, shadowY: 3, testID: 'board-search-bar', paddingX: 13, paddingY: 9
    }, [
      b.node('Icon', { name: 'magnifyingglass', size: 14, weight: 'medium', color: 'themeAccent' }),
      b.node('TextField', { text, placeholder: 'Search tasks', autoFocus: true, style: 'plain', size: 14, focusRequest, testID: 'board-search-field' }, [],
        (event, value) => {
          if (event === 'onChange') change(value ?? '')
          else if (event === 'onEscape') close()
        }, ['onChange', 'onEscape']),
      ...(text ? [
        b.node('Text', { text: `${matches} matches`, size: 11, weight: 'medium', color: 'secondary', testID: 'board-search-match-count' }),
        b.node('Button', { testID: 'clear-board-search-button', help: 'Clear search' },
          [b.node('Icon', { name: 'xmark.circle.fill', size: 12, color: 'secondary' })], event => { if (event === 'onPress') change('') }, ['onPress'])
      ] : []),
      b.node('Button', { testID: 'close-board-search-button', label: 'Close search', help: 'Close search' },
        [b.node('Icon', { name: 'xmark', size: 11, weight: 'semibold', color: 'secondary', width: 22, height: 22 })],
        event => { if (event === 'onPress') close() }, ['onPress'])
    ])
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
