<!--
  The Done Archive example (DoneArchiveComparison): DoneArchive.js above the board's Done archive
  panel (DoneArchive.svelte's DoneArchivePanel tree, mirrored here from the sample model rather
  than the daemon's done tasks), opened by the board header's archive button into a 340-point
  SidePanel over a 560 by 460 point stand-in for the board, open at first. It keeps its own open
  state and search, as the native demo does; its identifiers take the "native-" prefix.
-->
<script lang="ts">
  import { accents, TreeBuilder } from '../../shell/board/model'
  import ExamplePage from '../ExamplePage.svelte'
  import { samples } from '../samples'
  import Demo from './Demo.svelte'

  type Row = {
    id: string; title: string; date: string
    pullRequests?: { create?: { title: string; busy: boolean; label: string; help: string }; links: { number: number; url: string; repository: string; state: string }[] }
  }
  const sample = samples.doneArchive as { rows: Row[]; loadedValue: string }
  let open = $state(true)
  let search = $state('')
  let reachedEnd = $state(false)
  let last = $state('none')

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const p = 'native-'
    const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }
    const query = search.trim().toLowerCase()
    const rows = query ? sample.rows.filter(row => row.title.toLowerCase().includes(query)) : sample.rows

    // DoneArchive.svelte's panel content, from the sample's rows.
    const content = [
      b.node('Stack', { axis: 'h', padding: 16, fillWidth: true }, [
        b.node('Text', { text: 'Done tasks', size: 14, weight: 'semibold', testID: `${p}done-archive-title` }),
        b.node('Spacer'),
        b.node('Button', { testID: `${p}close-done-archive-button`, label: 'Close done tasks', help: 'Close done tasks' },
          [b.node('Icon', { name: 'xmark' })], press(() => { open = false; last = 'close' }), ['onPress'])
      ]),
      b.node('Divider'),
      b.node('Stack', { axis: 'v', fillWidth: true, padding: 12 }, [
        b.node('Stack', { axis: 'h', spacing: 8, fill: 'primary', fillOpacity: 0.045, cornerRadius: 9, fillWidth: true, padding: 10 }, [
          b.node('Icon', { name: 'magnifyingglass', color: 'secondary' }),
          b.keyed('search', 'TextField', { text: search, placeholder: 'Search tasks and conversations', style: 'plain', testID: `${p}done-archive-search` }, [],
            (event, value) => { if (event === 'onChange') { search = value ?? ''; last = `search ${search}` } }, ['onChange']),
          ...(search ? [b.node('Button', { testID: `${p}clear-archive-search-button`, label: 'Clear archive search', help: 'Clear archive search' },
            [b.node('Icon', { name: 'xmark.circle.fill', color: 'secondary' })], press(() => { search = ''; last = 'search ' }), ['onPress'])] : [])
        ])
      ])
    ]
    if (rows.length === 0) {
      content.push(b.node('Stack', { axis: 'v', align: 'center', fillOpacity: 0, fillWidth: true, fillHeight: true }, [
        b.node('Spacer'),
        b.node('Text', { text: 'No matching tasks', size: 12, color: 'secondary', testID: `${p}done-archive-empty-state` }),
        b.node('Spacer')
      ]))
    } else {
      content.push(b.node('Scroll', { spacing: 5, testID: `${p}done-archive-list`, value: sample.loadedValue, fillHeight: true }, [
        b.node('Stack', { spacing: 5, align: 'leading', fillWidth: true }, rows.map(row => b.node('Stack', { axis: 'h', spacing: 0, paddingX: 10, fillWidth: true }, [
          b.node('Button', { testID: `${p}done-archive-task-${row.id}`, help: `Open task: ${row.title}`, fillWidth: true }, [
            b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true, padding: 10 }, [
              b.node('Icon', { name: 'checkmark.circle.fill', color: accents.Done }),
              b.node('Stack', { axis: 'v', spacing: 3, align: 'leading' }, [
                b.node('Text', { text: row.title, size: 12, weight: 'medium', lineLimit: 1 }),
                b.node('Text', { text: row.date, size: 10, color: 'secondary' })
              ]),
              b.node('Spacer', { minLength: 0 })
            ])
          ], press(() => { open = false; last = `open ${row.title}` }), ['onPress']),
          ...(row.pullRequests ? [
            b.node('Stack', { axis: 'h', spacing: 5, fixedSize: true }, [
              ...(row.pullRequests.create ? [(create => b.node('Button', {
                style: 'borderless', emphasis: 4, disabled: create.busy, testID: `${p}done-archive-create-pr-${row.id}`,
                label: create.label, help: create.help, width: 30, height: 30
              }, [create.busy ? b.node('Spinner', { size: 'mini' }) : b.node('Text', { text: create.title, size: 10, weight: 'semibold' })],
              press(() => { last = `create pr ${row.title}` }), ['onPress']))(row.pullRequests.create)] : []),
              ...row.pullRequests.links.map(link =>
                b.node('Link', { url: link.url, emphasis: 5, testID: `${p}done-archive-pr-link-${row.id}-${link.number}`, value: link.state, help: `${link.repository} · ${link.state}`, minWidth: 30, minHeight: 30 },
                  [b.node('Text', { text: `#${link.number}`, size: 10, weight: 'semibold', design: 'monospaced' })]))
            ]),
            b.node('Stack', { width: 10 })
          ] : [])
        ])))
      ], event => { if (event === 'onEndReached') reachedEnd = true }, ['onEndReached']))
    }

    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      b.node('Stack', { axis: 'h', spacing: 8 }, [
        b.node('Text', { text: 'Board header button', size: 11, color: 'secondary' }),
        // The board header's archive button (DoneArchiveButton).
        b.node('Button', { style: 'bordered', testID: `${p}done-archive-button`, label: 'Done tasks', help: 'Browse completed tasks' },
          [b.node('Icon', { name: 'archivebox', size: 14, weight: 'semibold', width: 30, height: 30 })],
          press(() => { last = open ? 'toggle closed' : 'toggle open'; open = !open }), ['onPress']),
        b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: `${p}last-action` }),
        b.node('Text', { text: reachedEnd ? 'End reached' : 'End not reached', size: 11, color: 'secondary', testID: `${p}end-reached` })
      ]),
      b.keyed('panel', 'SidePanel', { isPresented: open, width: 340, testID: `${p}done-archive-panel` }, [
        b.node('Stack', { axis: 'v', spacing: 0, fill: 'window', cornerRadius: 10, width: 560, height: 460, group: true, testID: `${p}done-archive-board` }, [
          b.node('Text', { text: 'The board', size: 12, color: 'tertiary' })
        ]),
        b.node('Stack', { axis: 'v', spacing: 0, fillWidth: true, fillHeight: true }, content)
      ])
    ])
    return { tree, builder: b }
  })
</script>

<ExamplePage title="Done Archive" page="DoneArchive" id="done-archive" width={580} stacked>
  {#snippet native()}<Demo {built} />{/snippet}
</ExamplePage>
