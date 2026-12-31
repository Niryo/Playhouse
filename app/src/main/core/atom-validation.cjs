const schema = require('./atoms.json')
const containers = new Set('Stack Button Link Card Disclosure Panel Scroll PressArea Overlay Popover Modal Page SidePanel'.split(' '))

function validate(node) {
  const { type, props, children, events } = node
  if (type === '#text') return
  if (!Object.hasOwn(schema, type)) throw Error('Unknown atom <' + type + '>')
  const atom = schema[type]
  if(type==="Markdown"&&props.frontmatter!=null&&!["table","hide"].includes(props.frontmatter)) {
    throw Error('<Markdown> has an invalid prop: frontmatter: expected "table" or "hide", found '+JSON.stringify(props.frontmatter))
  }
  const fields = { ...schema.common.props, ...atom.props }
  for (const name of events ?? []) {
    if (!atom.events?.includes(name)) throw Error('<' + type + '> has no event "' + name + '"')
  }
  for (const key of Object.keys(props)) {
    if (!Object.hasOwn(fields, key)) throw Error('<' + type + '> has no prop "' + key + '"')
  }
  function check(key, kind, value) {
    if (kind.endsWith('?')) {
      if (value == null) return
      kind = kind.slice(0, -1)
    }
    const prefix = '<' + type + '> has an invalid prop: ' + key + ': '
    if (value == null) throw Error(prefix + 'missing')
    function expected(description) {
      const found = typeof value === 'string' ? 'a string' : typeof value === 'boolean' ? 'a boolean' : JSON.stringify(value)
      throw Error(prefix + 'expected ' + description + ', found ' + found)
    }
    if (kind.startsWith('[')) {
      if (!Array.isArray(value)) expected('an array')
      value.forEach((entry, index) => check(key + '.' + index, kind.slice(1, -1), entry))
    } else if (kind === 'String') {
      if (typeof value !== 'string') expected('a string')
    } else if (kind === 'Double') {
      if (typeof value !== 'number') expected('a number')
    } else if (kind === 'Int') {
      if (!Number.isSafeInteger(value)) expected('a whole number')
    } else if (kind === 'Bool') {
      if (typeof value !== 'boolean') expected('a boolean')
    } else if (atom.nested) {
      if (typeof value !== 'object') expected('an object')
      for (const [name, field] of Object.entries(atom.nested)) check(key + '.' + name, field, value[name])
    }
  }
  for (const [key, kind] of Object.entries(fields)) check(key, kind, props[key])
  if (type === 'Image' && !/^(?:https?:\/\/[^/\s]+|file:\/\/\/|data:image\/)/i.test(props.url)) {
    throw Error('<Image> has an invalid prop: url: expected an absolute https, http, file or data:image URL, found ' + JSON.stringify(props.url))
  }
  if (type === 'Button' && typeof props.shortcut === 'string') shortcut(props.shortcut)
  for (const child of children) {
    if (child.type !== '#text' && !containers.has(type)) throw Error('<' + type + "> can't hold <" + child.type + '>')
    validate(child)
  }
}
module.exports = { validate }

function shortcut(spec) {
  if (['default','cancel'].includes(spec)) return
  const parts = spec.toLowerCase().split('+')
  if (spec.endsWith('++')) parts.splice(-2,2,'+')
  const key = parts.pop()
  const modifiers = ['ctrl','option','shift','cmd']
  const mods = modifiers.filter(mod=>parts.includes(mod))
  if (mods.length !== parts.length || !mods.some(mod=>mod!=='shift') ||
      !(key.length===1 || ['escape','return','tab','space','delete'].includes(key))) {
    throw Error('<Button> has an invalid shortcut ' + JSON.stringify(spec))
  }
  const reserved = ['cmd+n','cmd+q','c+cmd+shift','cmd+d+shift','`+ctrl','cmd+p+shift','cmd+r+shift',
    'cmd+ctrl+s','cmd+k+shift','[+cmd','.+cmd']
  if (reserved.includes([...mods,key].sort().join('+'))) {
    const symbols = {cmd:'⌘',ctrl:'⌃',option:'⌥',shift:'⇧'}
    const display = mods.map(m=>symbols[m]).join('') + key.toUpperCase()
    throw Error("<Button> can't take the shortcut " + JSON.stringify(spec) + " (" + display + "): Playhouse uses it.")
  }
}
