const { existsSync } = require('node:fs')

module.exports = function details(storePath, error, schemaProbeResult) {
  const keys = Object.keys(error)
  return {
    storePath, storeFileExists:existsSync(storePath), storeWALExists:existsSync(storePath+'-wal'),
    storeSHMExists:existsSync(storePath+'-shm'), errorDescription:error.message,
    error0Domain:error.code ?? error.name, error0Code:error.errcode ?? error.code ?? error.name,
    error0UserInfoKeys:keys.join(','), error0UserInfoKeyCount:keys.length,
    error0UserInfo:JSON.stringify({errcode:error.errcode,errstr:error.errstr}),
    schemaProbeResult, schemaProbeSQLiteCode:error.errcode, schemaProbeSQLiteMessage:error.message
  }
}
