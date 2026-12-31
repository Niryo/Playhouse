const { join, sep } = require('node:path')
const { readdir, realpath, readFile } = require('node:fs/promises')
const { homedir } = require('node:os')
const { fail } = require('./errors.cjs')

async function history(runtime,task,args) {
  const root=args.__claudeConfigDirectory || (runtime.profile.test ? null : join(homedir(),'.claude'))
  const session=task.claudeSessionID
  if (root && /^[\w-]+$/.test(session)) {
    const projects=await realpath(join(root,'projects')).catch(()=>null)
    if (projects && (!runtime.profile.test || projects.startsWith(await realpath(runtime.profile.request.dataDirectory)+sep))) {
      for (const folder of await readdir(projects,{withFileTypes:true})) {
        if (!folder.isDirectory()) continue
        const dir=join(projects,folder.name,session,'subagents')
        if (await realpath(dir).catch(()=>null)!==dir) continue
        for (const file of await readdir(dir,{withFileTypes:true})) {
          if (!file.isFile() || !file.name.endsWith('.meta.json')) continue
          const meta=JSON.parse(await readFile(join(dir,file.name),'utf8'))
          if (!meta.toolUseId || meta.toolUseId!==args.activity?.childThreadID) continue
          const path=join(dir,file.name.replace(/\.meta\.json$/,'.jsonl'))
          if (await realpath(path).catch(()=>null)===path) return parse(await readFile(path,'utf8'))
        }
      }
    }
  }
  fail('not_found','No Claude subagent history.')
}

function parse(content) {
  const messages=[],timelineActivities=[]
  const imageReads=new Map()
  let timelineOrder=0
  for (const line of content.split('\n')) {
    if (!line.trim()) continue
    let record
    try { record=JSON.parse(line) } catch { continue }
    const {role,content:body,id}=record.message??{}
    if (!['assistant','user'].includes(role)) continue
    const blocks=typeof body==='string'?[{type:'text',text:body}]:body
    if (!Array.isArray(blocks)) continue
    for (const [index,block] of blocks.entries()) {
      if (block.type==='text' && !block.text.trimStart().startsWith('<system-reminder>')) {
        const read=record.isMeta && imageReads.get(record.parentUuid)
        if(read && /^\[Image: original \d+x\d+, displayed at /.test(block.text)) {
          read.resultNote=block.text
          continue
        }
        messages.push({role,text:block.text,provider:'claude',id:(id??record.uuid??String(timelineOrder))+'-'+index,
          phase:role==='assistant'?'commentary':undefined,imageDataURLs:[],timelineOrder:++timelineOrder})
      } else if (block.type==='tool_use') {
        timelineActivities.push({id:block.id,title:block.name,tool:block.name,status:'inProgress',afterMessageID:messages.at(-1)?.id,
          summary:block.input?.description, input:block.input?.command, timelineOrder:++timelineOrder})
      } else if (block.type==='tool_result') {
        const tool=timelineActivities.find(item=>item.id===block.tool_use_id)
        if (tool) {
          if(tool.tool==='Read' && Array.isArray(block.content) && block.content.some(part=>part.type==='image'))
            imageReads.set(record.uuid,tool)
          tool.status=block.is_error?'failed':'completed'
          if (!/^mcp/i.test(tool.tool) && typeof block.content==='string') tool.output=block.content
        }
      }
    }
  }
  if (messages.at(-1)?.role==='assistant'&&messages.at(-1).timelineOrder===timelineOrder) messages.at(-1).phase='final_answer'
  return {messages,timelineActivities,activities:timelineActivities,providerBoundaries:[]}
}
module.exports={history}
