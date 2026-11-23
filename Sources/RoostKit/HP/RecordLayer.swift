import Foundation

/// Errors from the encrypted control-channel record layer.
public enum HPRecordError: Error, Sendable, Equatable {
    case invalidKeyMaterial
    case invalidLength(Int)
    case bodyTooLarge(Int)
    case invalidRekeyPayload
}

/// Unwraps the host's re-key rectangle payload.
public enum HPRekey {
    /// Decrypts the 36-byte re-key payload with the wrap key into the content key and IV.
    public static func unwrap(payload36: [UInt8], wrapKey: [UInt8]) throws -> (contentKey: [UInt8], contentIV: [UInt8]) {
        guard payload36.count == 36, wrapKey.count == 16 else { throw HPRecordError.invalidRekeyPayload }
        let key = HPCrypto.aes128ECBDecrypt(key: wrapKey, blocks: Array(payload36[4..<20]))
        let iv = HPCrypto.aes128ECBDecrypt(key: wrapKey, blocks: Array(payload36[20..<36]))
        return (key, iv)
    }
}

/// Seals control-channel messages into records for one direction.
public struct HPRecordSealer: Sendable {
    private let key: [UInt8]
    private var iv: [UInt8]
    /// Counter assigned to the next record.
    public private(set) var sequence: UInt32

    /// Creates a sealer with the content key, content IV and starting counter.
    public init(contentKey: [UInt8], contentIV: [UInt8], sequence: UInt32 = 0) throws {
        guard contentKey.count == 16, contentIV.count == 16 else { throw HPRecordError.invalidKeyMaterial }
        key = contentKey
        iv = contentIV
        self.sequence = sequence
    }

    /// Wraps `body` into one record: u16 ctLen followed by the ciphertext.
    public mutating func seal(_ body: [UInt8]) throws -> [UInt8] {
        let padCount = (16 - (2 + body.count + 20) % 16) % 16
        let ctLen = 2 + body.count + padCount + 20
        guard ctLen <= 0xfff0 else { throw HPRecordError.bodyTooLarge(body.count) }
        var plaintext = [UInt8]()
        plaintext.reserveCapacity(ctLen)
        plaintext += hpBigEndian(UInt16(body.count))
        plaintext += body
        plaintext += [UInt8](repeating: 0, count: padCount)
        plaintext += HPCrypto.sha1(hpBigEndian(sequence) + plaintext)
        let ciphertext = HPCrypto.aes128CBCEncrypt(key: key, iv: &iv, plaintext: plaintext)
        sequence &+= 1
        return hpBigEndian(UInt16(ctLen)) + ciphertext
    }
}

/// Reassembles and opens control-channel records for one direction.
public struct HPRecordOpener: Sendable {
    private let key: [UInt8]
    private var iv: [UInt8]
    private var buffer: [UInt8] = []
    /// Counter expected on the next record.
    public private(set) var expected: UInt32

    /// Creates an opener with the content key, content IV and starting counter.
    public init(contentKey: [UInt8], contentIV: [UInt8], expected: UInt32 = 0) throws {
        guard contentKey.count == 16, contentIV.count == 16 else { throw HPRecordError.invalidKeyMaterial }
        key = contentKey
        iv = contentIV
        self.expected = expected
    }

    /// Appends TCP bytes and returns the body of every complete record that authenticated.
    public mutating func feed(_ bytes: [UInt8]) throws -> [[UInt8]] {
        buffer += bytes
        var bodies: [[UInt8]] = []
        var offset = 0
        while buffer.count - offset >= 2 {
            let ctLen = Int(buffer[offset]) << 8 | Int(buffer[offset + 1])
            guard ctLen != 0, ctLen % 16 == 0 else {
                buffer.removeAll()
                throw HPRecordError.invalidLength(ctLen)
            }
            guard buffer.count - offset - 2 >= ctLen else { break }
            let ciphertext = Array(buffer[(offset + 2)..<(offset + 2 + ctLen)])
            offset += 2 + ctLen
            if let body = open(ciphertext) { bodies.append(body) }
        }
        buffer.removeSubrange(..<offset)
        return bodies
    }

    private mutating func open(_ ciphertext: [UInt8]) -> [UInt8]? {
        let plaintext = HPCrypto.aes128CBCDecrypt(key: key, iv: &iv, ciphertext: ciphertext)
        let macStart = plaintext.count - 20
        guard macStart >= 2 else {
            expected &+= 1
            return nil
        }
        let bodyLen = Int(plaintext[0]) << 8 | Int(plaintext[1])
        guard 2 + bodyLen <= macStart else {
            expected &+= 1
            return nil
        }
        let signed = Array(plaintext[..<macStart])
        let mac = Array(plaintext[macStart...])
        let base = Int64(expected)
        for delta: Int64 in [0, 1, 2, 3, 4, 5, -1] {
            let candidate = base + delta
            guard candidate >= 0, candidate <= Int64(UInt32.max) else { continue }
            let counter = UInt32(candidate)
            if HPCrypto.constantTimeEqual(HPCrypto.sha1(hpBigEndian(counter) + signed), mac) {
                expected = counter &+ 1
                return Array(plaintext[2..<(2 + bodyLen)])
            }
        }
        expected &+= 1
        return nil
    }
}
