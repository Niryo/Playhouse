import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(CPlayhouseCrypto)
import CPlayhouseCrypto
#endif

/// Verifies the same Ed25519 release signatures with each platform's crypto library.
package enum ReleaseSignature {
    package static func isValid(_ signature: Data, for payload: Data, publicKey: Data) -> Bool {
        guard publicKey.count == 32, signature.count == 64 else { return false }
        #if canImport(CryptoKit)
        let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        return key?.isValidSignature(signature, for: payload) == true
        #elseif canImport(CPlayhouseCrypto)
        return publicKey.withUnsafeBytes { key in
            payload.withUnsafeBytes { message in
                signature.withUnsafeBytes { proof in
                    playhouse_ed25519_verify(
                        key.bindMemory(to: UInt8.self).baseAddress, key.count,
                        message.bindMemory(to: UInt8.self).baseAddress, message.count,
                        proof.bindMemory(to: UInt8.self).baseAddress, proof.count
                    ) == 1
                }
            }
        }
        #else
        return false
        #endif
    }
}
