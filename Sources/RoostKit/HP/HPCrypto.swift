import CommonCrypto
import CryptoKit
import Foundation

/// Thin helpers over CommonCrypto and CryptoKit for the High Performance transport.
public enum HPCrypto {
    private static func crypt(
        _ operation: Int, options: Int, key: [UInt8], iv: [UInt8]?, input: [UInt8]
    ) -> [UInt8] {
        precondition([16, 24, 32].contains(key.count), "invalid AES key length")
        precondition(input.count % kCCBlockSizeAES128 == 0, "input must be whole AES blocks")
        guard !input.isEmpty else { return [] }
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let ivBytes = iv ?? []
        let hasIV = iv != nil
        let status = key.withUnsafeBytes { k in
            ivBytes.withUnsafeBytes { v in
                input.withUnsafeBytes { i in
                    output.withUnsafeMutableBytes { o in
                        CCCrypt(
                            CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), CCOptions(options),
                            k.baseAddress, key.count, hasIV ? v.baseAddress : nil,
                            i.baseAddress, input.count, o.baseAddress, o.count, &moved)
                    }
                }
            }
        }
        precondition(status == kCCSuccess, "CCCrypt failed: \(status)")
        output.removeSubrange(moved...)
        return output
    }

    /// AES-128-ECB encrypts whole blocks without padding.
    public static func aes128ECBEncrypt(key: [UInt8], blocks: [UInt8]) -> [UInt8] {
        precondition(key.count == 16)
        return crypt(kCCEncrypt, options: kCCOptionECBMode, key: key, iv: nil, input: blocks)
    }

    /// AES-128-ECB decrypts whole blocks without padding.
    public static func aes128ECBDecrypt(key: [UInt8], blocks: [UInt8]) -> [UInt8] {
        precondition(key.count == 16)
        return crypt(kCCDecrypt, options: kCCOptionECBMode, key: key, iv: nil, input: blocks)
    }

    /// AES-256-ECB encrypts whole blocks without padding.
    public static func aes256ECBEncrypt(key: [UInt8], blocks: [UInt8]) -> [UInt8] {
        precondition(key.count == 32)
        return crypt(kCCEncrypt, options: kCCOptionECBMode, key: key, iv: nil, input: blocks)
    }

    /// AES-128-CBC encrypts without padding and leaves the last ciphertext block in `iv`.
    public static func aes128CBCEncrypt(key: [UInt8], iv: inout [UInt8], plaintext: [UInt8]) -> [UInt8] {
        precondition(key.count == 16 && iv.count == 16)
        let ciphertext = crypt(kCCEncrypt, options: 0, key: key, iv: iv, input: plaintext)
        if ciphertext.count >= 16 { iv = Array(ciphertext.suffix(16)) }
        return ciphertext
    }

    /// AES-128-CBC decrypts without padding and leaves the last ciphertext block in `iv`.
    public static func aes128CBCDecrypt(key: [UInt8], iv: inout [UInt8], ciphertext: [UInt8]) -> [UInt8] {
        precondition(key.count == 16 && iv.count == 16)
        let plaintext = crypt(kCCDecrypt, options: 0, key: key, iv: iv, input: ciphertext)
        if ciphertext.count >= 16 { iv = Array(ciphertext.suffix(16)) }
        return plaintext
    }

    /// XORs `data` with the AES-256-CTR keystream for a 16-byte initial counter block.
    public static func aes256CTRXor(key: [UInt8], iv: [UInt8], data: [UInt8]) -> [UInt8] {
        precondition(key.count == 32 && iv.count == 16)
        guard !data.isEmpty else { return [] }
        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { v in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), v.baseAddress, k.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        precondition(created == kCCSuccess, "CCCryptorCreateWithMode failed: \(created)")
        defer { CCCryptorRelease(cryptor) }
        var output = [UInt8](repeating: 0, count: data.count)
        var moved = 0
        let status = data.withUnsafeBytes { i in
            output.withUnsafeMutableBytes { o in
                CCCryptorUpdate(cryptor, i.baseAddress, data.count, o.baseAddress, o.count, &moved)
            }
        }
        precondition(status == kCCSuccess && moved == data.count, "CCCryptorUpdate failed: \(status)")
        return output
    }

    /// SHA-1 digest.
    public static func sha1(_ data: [UInt8]) -> [UInt8] { Array(Insecure.SHA1.hash(data: data)) }

    /// SHA-256 digest.
    public static func sha256(_ data: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: data)) }

    /// SHA-512 digest.
    public static func sha512(_ data: [UInt8]) -> [UInt8] { Array(SHA512.hash(data: data)) }

    /// HMAC-SHA1 over the concatenation of `parts`.
    public static func hmacSHA1(key: [UInt8], parts: [[UInt8]]) -> [UInt8] {
        var mac = HMAC<Insecure.SHA1>(key: SymmetricKey(data: key))
        for part in parts { mac.update(data: part) }
        return Array(mac.finalize())
    }

    /// HMAC-SHA1 over `data`.
    public static func hmacSHA1(key: [UInt8], data: [UInt8]) -> [UInt8] {
        hmacSHA1(key: key, parts: [data])
    }

    /// Compares two byte arrays without early exit.
    public static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

func hpBigEndian(_ value: UInt32) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
     UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

func hpBigEndian(_ value: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}
