const crypto = require('node:crypto')
const publicKey = "Baq+1gP87LOKiAZYPjLXVIq9E6+Xe5fhz69l7cT2rUI="

function verify(manifest, key = publicKey) {
  const payload = Buffer.from(manifest.payload, 'base64')
  const signature = Buffer.from(manifest.signature, 'base64')
  const signer = crypto.createPublicKey({ format: 'jwk', key: {
    kty: 'OKP', crv: 'Ed25519', x: Buffer.from(key, 'base64').toString('base64url')
  } })
  if (!crypto.verify(null, payload, signer, signature)) throw new Error('Invalid release signature.')
  return payload
}

module.exports = { publicKey, verify }
