import CryptoKit
import Foundation

/// AES-GCM sealing in which equal contents always seal to equal bytes.
///
/// Saved catalogues and guides compare a refreshed record with its stored one by these bytes, so a refresh rewrites
/// only what changed. A random nonce made every record look new and cost gigabytes of flash writes a day. The nonce
/// is a keyed digest of the contents, so it repeats only together with them and reveals nothing but that equality.
public struct RepeatableSealer: Sendable {
    /// Leading bytes of a sealed record that identify its contents.
    public static let identityLength = 12

    private let key: SymmetricKey
    private let nonceKey: SymmetricKey

    public init(key: SymmetricKey) {
        self.key = key
        nonceKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data("Plozz.RepeatableSealer.nonce.v1".utf8), outputByteCount: 32
        )
    }

    public func seal(_ contents: Data, authenticating context: Data = Data()) throws -> Data {
        var digest = HMAC<SHA256>(key: nonceKey)
        withUnsafeBytes(of: UInt64(context.count).littleEndian) { digest.update(data: Data($0)) }
        digest.update(data: context)
        digest.update(data: contents)
        let nonce = try AES.GCM.Nonce(data: Data(digest.finalize()).prefix(Self.identityLength))
        let box = try AES.GCM.seal(contents, using: key, nonce: nonce, authenticating: context)
        return Data(nonce) + box.ciphertext + box.tag
    }
}
