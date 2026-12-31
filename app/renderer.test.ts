import {test} from 'node:test'
import assert from 'node:assert/strict'
import {relativeTime} from './src/renderer/shell/board/schedule'
import {parseMarkdown,segments} from './src/renderer/atoms/content/markdown'
import {buildTimeline} from './src/renderer/conversation/timeline'

test('schedule times use the local calendar across midnight and New Year',()=>{
  const date=(day:number,h:number,m:number)=>new Date(2026,11,day,h,m)
  const format=(day:number,h:number,m:number)=>relativeTime(date(day,h,m),date(29,12,0))
  assert.equal(format(29,0,5),'Today 00:05')
  assert.equal(format(29,12,30),'Today 12:30')
  assert.equal(format(30,9,0),'Tomorrow 09:00')
  assert.equal(format(32,17,15),new Intl.DateTimeFormat(undefined,{weekday:'short',day:'numeric',month:'short'}).format(date(32,17,15))+', 17:15')
})
test('Markdown keeps block order, source lines, tables and selectable prose',()=>{
  const source=['# Title','','A **paragraph**','','- bullet','','1. numbered','','> quoted','','~~~js','let i=0','~~~','','A | B',':--- | ---:','x | y','','---'].join('\n')
  const document=parseMarkdown(source,false)
  assert.equal(parseMarkdown(source,false),document)
  const {blocks}=document
  assert.deepEqual(blocks.map(b=>b.kind),['heading','paragraph','listItem','orderedListItem','quote','codeBlock','table','rule'])
  assert.deepEqual(blocks.map(b=>b.id),[0,2,4,6,8,10,14,18])
  assert.equal(blocks[5].kind==='codeBlock' && blocks[5].language,'js')
  assert.deepEqual(blocks[6].kind==='table' && blocks[6].alignments,['leading','trailing'])
  assert.deepEqual(segments(blocks).map(s=>s.kind),['prose','card','card','card'])
  const header='---\ntitle: Example\n---\nText'
  assert.deepEqual(parseMarkdown(header,true).frontmatter,[{key:'title',value:'Example'}])
  assert.deepEqual(parseMarkdown(header,false).frontmatter,[])
})
test('older provider boundaries and goals wait for their anchored message',()=>{
  const messages=Array.from({length:612},(_,i)=>({id:String(i+1),role:'assistant',text:'Answer',display:{text:'Answer'},turnID:String(i+1)}))
  const row={id:'switch',provider:'claude',afterMessageID:'12'}
  for(const earlierCount of [532,0]) {
    const {blocks}=buildTimeline({messages:messages.slice(earlierCount),earlierCount,timelineActivities:[],
      activities:[],toolCallCounts:{},providerBoundaries:[row],goalAchievements:[{...row,id:'goal'}],responding:false} as Parameters<typeof buildTimeline>[0])
    for(const key of ['goals','boundaries'] as const)
      assert.deepEqual(blocks.filter(b=>b[key].length).map(b=>b.key),earlierCount?[]:['12'])
    assert.equal(blocks.at(-1)?.key,'612')
  }
})
