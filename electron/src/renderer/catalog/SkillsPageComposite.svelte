<!--
  The Plugin Catalog's Skills Page, Electron side (NativeSkillsPageDemo in PluginCatalogView.swift):
  the Skills modal's header and gallery built from the same atom trees the app's Skills page draws
  (shell/skills/gallery.ts), from the catalog page's sample model (`skillsPage`) with the "native-"
  prefix, beside the JavaScript page (SkillsPage.js). It keeps the same demo state as the JS page:
  the kind picker, the group the anchors last scrolled to, the search, the collapsed groups, each
  skill's Enable/Disable and the selection, and a readout names the last action.
-->
<script lang="ts">
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { TreeBuilder } from '../shell/board/model'
  import { gallery, header, text, type GalleryActions } from '../shell/skills/gallery'
  import { selectionCount, type PageModel, type Row } from '../shell/skills/model'

  let { skillsPage }: { skillsPage: PageModel } = $props()

  let open = $state(true)
  let kind: string | undefined = $state()
  let scrollTo: string | undefined = $state()
  let scrollRequest = $state(0)
  let search: string | undefined = $state()
  let selection: string[] | undefined = $state()
  let switched: Record<string, boolean> = $state({})
  let collapsed: Record<string, boolean> = $state({})
  let last = $state('none')

  /** The demo's state applied to the sample, as SkillsPageView applies it to the catalog. */
  const model: PageModel = $derived.by(() => {
    const groups = skillsPage.groups.map(group => ({
      ...group,
      collapsed: collapsed[group.value] ?? group.collapsed,
      sections: group.sections.map(section => ({
        ...section, rows: section.rows.map(row => switched[row.id] == null ? row : { ...row, enabled: switched[row.id] })
      }))
    }))
    const chosen = groups.flatMap(group => group.sections).flatMap(section => section.rows).filter(row => selection?.includes(row.id))
    return {
      ...skillsPage, prefix: 'native-', kind: kind ?? skillsPage.kind, scrollTo: scrollTo ?? skillsPage.scrollTo, scrollRequest,
      search: search ?? skillsPage.search, selection, selectionCount: selectionCount(chosen.length), canFixSelection: chosen.some(row => row.fixable), groups
    }
  })

  const row = (id: string): Row | undefined => model.groups.flatMap(group => group.sections).flatMap(section => section.rows).find(each => each.id === id)

  const actions: GalleryActions = {
    back: () => { open = false; last = 'back' },
    selectKind: value => { kind = value; last = `kind ${value}` },
    jump: value => { collapsed = { ...collapsed, [value]: false }; scrollTo = value; scrollRequest += 1; last = `jump ${value}` },
    search: value => { search = value; last = `search ${value}` },
    newSkill: () => { last = 'new skill' },
    fixSelected: () => { last = `fix ${selection?.length ?? 0} selected` },
    deleteSelected: () => { last = `delete ${selection?.length ?? 0} selected` },
    endSelection: () => { selection = undefined; last = 'done selecting' },
    press: id => {
      const shown = row(id)
      if (!shown) return
      if (selection) {
        if (!shown.editable) return
        const chosen = selection.includes(id)
        selection = chosen ? selection.filter(each => each !== id) : [...selection, id]
        last = `${chosen ? 'deselect' : 'select'} ${shown.name}`
      } else last = `${shown.opensOnClick ? 'open' : 'press'} ${shown.name}`
    },
    longPress: id => {
      const shown = row(id)
      if (!shown?.editable) return
      const chosen = selection ?? []
      selection = chosen.includes(id) ? chosen : [...chosen, id]
      last = `select ${shown.name}`
    },
    fix: id => { last = `fix ${row(id)?.name ?? id}` },
    toggleGroup: value => {
      const group = model.groups.find(each => each.value === value)
      if (!group) return
      collapsed = { ...collapsed, [value]: !group.collapsed }
      last = `${group.collapsed ? 'expand' : 'collapse'} ${value}`
    },
    menu: (id, item) => {
      const shown = row(id)
      if (!shown) return
      if (item === 'toggle') {
        switched = { ...switched, [id]: !shown.enabled }
        last = `toggle ${shown.name} ${shown.enabled ? 'off' : 'on'}`
      } else last = item === 'use' ? `use ${shown.name}` : `menu ${shown.name} ${item}`
    }
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const page = open ? b.node('Panel', { spacing: 0, fill: 'window', fillOpacity: 1, cornerRadius: 14, width: 403, height: 520, padding: 0, testID: 'native-skills-page' }, [
      header(b, { prefix: 'native-', title: model.title, kind: model.kind, kinds: model.kinds, selecting: model.selection != null, panelOpen: model.panelOpen }, actions),
      b.node('Divider'),
      model.kind === 'skills' ? gallery(b, model, actions)
        : text(b, 'The Rules and MCP lists stay native.', { size: 12, color: 'secondary', padding: 20, testID: 'native-skills-native-list' })
    ]) : undefined
    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      b.node('Stack', { axis: 'h', spacing: 8 }, [
        text(b, 'Skills button', { size: 11, color: 'secondary' }),
        b.node('Button', { testID: 'native-open-skills-button', label: 'Skills', help: 'Skills' }, [b.node('Icon', { name: 'sparkles' })],
          event => { if (event === 'onPress') { open = true; last = 'open' } }, ['onPress']),
        text(b, `Last: ${last}`, { size: 11, color: 'secondary', testID: 'native-last-action' })
      ]),
      ...(page ? [page] : [])
    ])
    return { tree, builder: b }
  })

  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<AtomNode node={built.tree} />
