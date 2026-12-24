// The atom snapshot canvas capture-atoms.mjs drives (window.phSnapshot): a development and test
// entry, as the native MacAtomSnapshots tool is, which the packaged app leaves out
// (electron-builder.cjs) and main loads only for PLAYHOUSE_ATOM_SNAPSHOTS=1 in an unpackaged app.
import { mount } from 'svelte'
import './design/tokens.css'
import './design/fonts.css'
import './atoms/atoms.css'
import Snapshot from './catalog/Snapshot.svelte'
import { startDesign } from './design/startup'

startDesign()
mount(Snapshot, { target: document.body })
