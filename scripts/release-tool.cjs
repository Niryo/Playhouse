const crypto = require('node:crypto')
const fs = require('node:fs')
const { verify } = require('../app/src/main/core/release.cjs')

function privateKey() {
  const seed = Buffer.from(process.env.PLAYHOUSE_RELEASE_PRIVATE_KEY || '', 'base64')
  if (seed.length !== 32) throw new Error('Expected a 32-byte PLAYHOUSE_RELEASE_PRIVATE_KEY.')
  return crypto.createPrivateKey({ type: 'pkcs8', format: 'der',
    key: Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), seed]) })
}

function publicKey(key) {
  return Buffer.from(crypto.createPublicKey(key).export({ format: 'jwk' }).x, 'base64url').toString('base64')
}

const [, , command, file, signer] = process.argv
try {
  switch (command) {
    case 'keygen': {
      const { privateKey: key } = crypto.generateKeyPairSync('ed25519')
      console.log(JSON.stringify({ privateKey: Buffer.from(key.export({ format: 'jwk' }).d, 'base64url').toString('base64'), publicKey: publicKey(key) }))
      break
    }
    case 'public-key': console.log(publicKey(privateKey())); break
    case 'sign': {
      const payload = fs.readFileSync(file)
      if (JSON.parse(payload)?.constructor !== Object) throw new Error('Expected a JSON object.')
      const signature = crypto.sign(null, payload, privateKey())
      console.log(JSON.stringify({ payload: payload.toString('base64'), signature: signature.toString('base64') }))
      break
    }
    case 'verify':
      if (!signer) throw new Error('Missing public key.')
      process.stdout.write(verify(JSON.parse(fs.readFileSync(file)), signer))
      break
    default: throw new Error('Use release-tool keygen | public-key | sign <file> | verify <manifest> <key>')
  }
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
