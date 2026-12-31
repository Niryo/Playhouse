const fs = require('node:fs/promises')
const { constants } = require('node:fs')
const { randomUUID } = require('node:crypto')
const { join } = require('node:path')
const { invalid, fail, uuid } = require('./errors.cjs')
const { seconds } = require('./store.cjs')
const { requireTask } = require('./tasks.cjs')
const limits = { pdf:32000000,html:32000000,mp4:512000000 }
const unique = () => randomUUID().toUpperCase()
const folder = runtime => join(runtime.profile.request.dataDirectory,'ConversationArtifacts')
function paths(runtime,row) {
  const { title,format,sourceURL,turnGeneration } = row
  const id = uuid(row.id,'artifactID')
  if (!Object.hasOwn(limits,format)) invalid('Unknown artifact format.')
  const dir = folder(runtime)
  return { id,title,format,sourceURL:sourceURL ?? undefined,turnGeneration:turnGeneration ?? undefined,
    stagingPath:join(dir,'draft-'+id+'.'+format),
    previewPath:row.revisionID ? join(dir,'preview-'+uuid(row.revisionID,'revisionID')+'.'+format) : undefined }
}
function rows(runtime,id) {
  return runtime.store.db.prepare('SELECT * FROM conversation_artifacts WHERE taskID=? ORDER BY createdAt,rowid').all(id)
}
function valid(data,format) {
  if (format === 'pdf') return data.subarray(0,5).toString() === '%PDF-' && data.subarray(-2048).includes('%%EOF')
  if (format === 'html') {
    const text = new TextDecoder('utf-8',{ fatal:true }).decode(data)
    return /<(?:!doctype\s+html|[a-z][\w-]*)(?:\s|>)/i.test(text)
  }
  return false
}

async function copyVideo(source, path, size) {
  const file = await fs.open(path, 'wx+', 0o600)
  try {
    const buffer = Buffer.alloc(1024 * 1024)
    for (let offset = 0; offset < size;) {
      const { bytesRead } = await source.read(buffer, 0, Math.min(size-offset, buffer.length), offset)
      if (!bytesRead) invalid('Staged file changed during publication.')
      await file.writeFile(buffer.subarray(0, bytesRead))
      offset += bytesRead
    }
    const names = new Set()
    const malformed = () => invalid('The file is not a valid mp4 preview.')
    let boxes = 0
    for (let position = 0; position < size;) {
      const { bytesRead } = await file.read(buffer, 0, 16, position)
      if (bytesRead < 8 || ++boxes > 65536) malformed()
      let length = buffer.readUInt32BE(0)
      if (length === 1) {
        if (bytesRead < 16) malformed()
        length = Number(buffer.readBigUInt64BE(8))
        if (length < 16) malformed()
      } else if (!length) length = size-position
      if (length < 8 || position+length > size) malformed()
      names.add(buffer.toString('latin1', 4, 8))
      position += length
    }
    if (!['ftyp','moov','mdat'].every(name => names.has(name))) malformed()
  } catch (error) {
    await fs.unlink(path).catch(() => {})
    throw error
  } finally { await file.close() }
}

async function publish(runtime,row) {
  const old = paths(runtime,row)
  const revisionID = unique()
  const updated = paths(runtime,{ ...row,revisionID })
  const source = await fs.open(old.stagingPath, constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
    .catch(() => invalid('Write a regular file at the staging path before publishing.'))
  try {
    const info = await source.stat()
    if (!info.isFile() || info.nlink !== 1 || info.size > limits[row.format] || !info.size) invalid('Invalid preview file or size.')
    if (row.format === 'mp4') {
      await copyVideo(source, updated.previewPath, info.size)
    } else {
      const bytes = Buffer.alloc(info.size)
      let offset = 0
      while (offset < bytes.length) {
        const { bytesRead } = await source.read(bytes,offset,bytes.length-offset,offset)
        if (!bytesRead) invalid('Staged file changed during publication.')
        offset += bytesRead
      }
      let ok = false
      try { ok = valid(bytes,row.format) } catch {}
      if (!ok) invalid('The file is not a valid '+row.format+' preview.')
      await fs.writeFile(updated.previewPath,bytes,{ mode:0o600, flag:'wx' })
    }
  } finally { await source.close() }
  try {
    runtime.store.write(tx => tx.update('conversation_artifacts',row.id,{ revisionID }))
  } catch (error) {
    await fs.unlink(updated.previewPath).catch(() => {})
    throw error
  }
  if (old.previewPath) await fs.unlink(old.previewPath).catch(() => {})
  return updated
}

async function dispatch(runtime,command,args) {
  const taskID = uuid(args.taskID)
  if (!runtime.store.get('standalone_chats',taskID)) requireTask(runtime.store,taskID)
  if (command === 'conversation.artifact.list') return rows(runtime,taskID).map(row => paths(runtime,row))
  const dir = folder(runtime)
  await fs.mkdir(dir,{ recursive:true,mode:0o700 })
  if (await fs.realpath(dir) !== dir) invalid('Invalid artifacts directory.')
  if (command === 'conversation.artifact.begin') {
    const title = args.title?.trim()
    const { format,sourceURL } = args
    if (!title || [...title].length > 120 || !Object.hasOwn(limits,format)) invalid('Use a title of 1–120 characters and format pdf, html, or mp4.')
    if (sourceURL != null) {
      const url = URL.parse(sourceURL)
      if (!url || !['https:','http:'].includes(url.protocol) || url.username || url.password || /\s/.test(sourceURL)) invalid('Use an HTTP or HTTPS URL without credentials.')
    }
    const row = { id:unique(),taskID,title,format,createdAt:seconds(),sourceURL:sourceURL ?? null,
      turnGeneration:runtime.turns.get(taskID)?.generation ?? null }
    runtime.store.write(tx => tx.insert('conversation_artifacts',row))
    return paths(runtime,row)
  }
  if (command !== 'conversation.artifact.publish') invalid('Unknown artifact operation.')
  const id = uuid(args.artifactID,'artifactID')
  return require('./allocation.cjs').locked(runtime,'artifact',[id],() => {
    const row = runtime.store.get('conversation_artifacts',id)
    if (row?.taskID !== taskID) fail('not_found','No matching artifact.')
    return publish(runtime,row)
  })
}

async function remove(runtime,id,operation) {
  const artifacts = rows(runtime,id)
  runtime.store.write(tx => {
    for (const row of artifacts) tx.remove('conversation_artifacts',row.id)
    operation(tx)
  })
  if (artifacts.length && await fs.realpath(folder(runtime)).catch(() => '') === folder(runtime)) {
    for (const row of artifacts) {
      const { stagingPath,previewPath } = paths(runtime,row)
      for (const path of [stagingPath,previewPath]) if (path) await fs.unlink(path).catch(() => {})
    }
  }
}
module.exports = { dispatch,remove }
