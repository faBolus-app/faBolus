import CFabolusLink
import CryptoKit
import Foundation
import TandemAuth

// Outside the enum, since a C callback can capture nothing.
private final class Jpake {
    let context: EcJpakeContext
    init(_ context: EcJpakeContext) { self.context = context }
}

private func data(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Data {
    guard let bytes, count > 0 else { return Data() }
    return Data(bytes: bytes, count: count)
}

/// The phone's ciphers for the link: CryptoKit's, and TandemKit's EC-JPAKE. The watch has Mbed TLS's.
enum LinkCiphers {
    static func table() -> fbl_crypto {
        fbl_crypto(
            ctx: nil,
            random: { _, out, count in
                guard let out else { return false }
                return SecRandomCopyBytes(kSecRandomDefault, count, out) == errSecSuccess
            },
            hmac_sha256: { _, key, keyCount, bytes, count, out in
                guard let out else { return false }
                let mac = HMAC<SHA256>.authenticationCode(
                    for: data(bytes, count), using: SymmetricKey(data: data(key, keyCount)))
                Data(mac).copyBytes(to: out, count: 32)
                return true
            },
            seal: { _, key, nonce, aad, aadCount, plain, count, out in
                guard let out, let nonce = try? AES.GCM.Nonce(data: data(nonce, 12)),
                    let box = try? AES.GCM.seal(
                        data(plain, count), using: SymmetricKey(data: data(key, 16)), nonce: nonce,
                        authenticating: data(aad, aadCount))
                else { return false }
                box.ciphertext.copyBytes(to: out, count: count)
                box.tag.copyBytes(to: out + count, count: box.tag.count)
                return true
            },
            open: { _, key, nonce, aad, aadCount, sealed, count, out in
                guard let out, count >= 16, let nonce = try? AES.GCM.Nonce(data: data(nonce, 12)),
                    let box = try? AES.GCM.SealedBox(
                        nonce: nonce, ciphertext: data(sealed, count - 16), tag: data(sealed! + count - 16, 16)),
                    let plain = try? AES.GCM.open(
                        box, using: SymmetricKey(data: data(key, 16)), authenticating: data(aad, aadCount))
                else { return false }
                plain.copyBytes(to: out, count: plain.count)
                return true
            },
            jpake_new: { _, role, secret, count in
                guard
                    let context = try? EcJpakeContext(
                        role: role == FBL_PHONE ? .client : .server, secret: [UInt8](data(secret, count)))
                else { return nil }
                return Unmanaged.passRetained(Jpake(context)).toOpaque()
            },
            jpake_write: { _, jpake, round, out, capacity, written in
                guard let jpake, let out, let written else { return false }
                let context = Unmanaged<Jpake>.fromOpaque(jpake).takeUnretainedValue().context
                guard let bytes = try? (round == 1 ? context.writeRoundOne() : context.writeRoundTwo()),
                    bytes.count <= capacity
                else { return false }
                Data(bytes).copyBytes(to: out, count: bytes.count)
                written.pointee = bytes.count
                return true
            },
            jpake_read: { _, jpake, round, bytes, count in
                guard let jpake else { return false }
                let context = Unmanaged<Jpake>.fromOpaque(jpake).takeUnretainedValue().context
                let message = [UInt8](data(bytes, count))
                return (try? (round == 1 ? context.readRoundOne(message) : context.readRoundTwo(message))) != nil
            },
            jpake_derive: { _, jpake, out in
                guard let jpake, let out else { return false }
                let context = Unmanaged<Jpake>.fromOpaque(jpake).takeUnretainedValue().context
                guard let secret = try? context.deriveSecret(), secret.count == 32 else { return false }
                Data(secret).copyBytes(to: out, count: 32)
                return true
            },
            jpake_free: { _, jpake in
                guard let jpake else { return }
                Unmanaged<Jpake>.fromOpaque(jpake).release()
            })
    }
}
