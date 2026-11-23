import CommonCrypto
import CryptoKit
import Foundation
import Security

/// SRP-4096-SHA512-PBKDF2 client for RFB security type 33, authtype 2 (spec §1.4).
public struct HPSRPClient: Sendable {
    public struct Challenge: Sendable, Equatable {
        public var modulus: [UInt8]
        public var generator: [UInt8]
        public var salt: [UInt8]
        public var serverPublic: [UInt8]
        public var iterations: UInt64
        public var options: [UInt8]
    }

    public struct Proof: Sendable {
        public var clientPublic: [UInt8]
        public var m1: [UInt8]
        public var sessionKey: [UInt8]
        public var wrapKey: [UInt8]
    }

    public enum Failure: Error, Equatable, LocalizedError {
        public var errorDescription: String? {
            switch self {
            case .challengeTooShort(let n): "the Mac's login challenge was too short (\(n) bytes)"
            case .malformedChallenge(let why): "unexpected login challenge: \(why)"
            case .iterationsTooHigh(let n): "login challenge asked for \(n) iterations"
            case .badServerPublic: "the Mac sent an invalid login key"
            case .pbkdf2(let status): "password hashing failed (\(status))"
            }
        }
        case challengeTooShort(Int)
        case malformedChallenge(String)
        case iterationsTooHigh(UInt64)
        case badServerPublic
        case pbkdf2(Int32)
    }

    static let padLength = 512

    /// Parses the S1 body (everything after the u32 total length).
    public static func parseChallenge(_ body: [UInt8]) throws -> Challenge {
        guard body.count >= 1000 else { throw Failure.challengeTooShort(body.count) }
        var r = HPByteReader(body)
        _ = try r.bytes(try modulusLengthOffset(body))
        let nLength = Int(try r.u16())
        var modulus = try r.bytes(nLength)
        while modulus.first == 0, modulus.count > padLength { modulus.removeFirst() }
        let generator = try r.bytes(Int(try r.u16()))
        let salt = try r.bytes(Int(try r.u8()))
        let serverPublic = try r.bytes(Int(try r.u16()))
        let iterations = try r.u64()
        let options = try r.bytes(Int(try r.u16()))
        guard iterations <= 1_000_000 else { throw Failure.iterationsTooHigh(iterations) }
        return Challenge(modulus: modulus, generator: generator, salt: salt, serverPublic: serverPublic, iterations: iterations, options: options)
    }

    /// Finds the u16 length of N: 512 or 513 bytes, followed by a one-byte generator.
    /// The header before it is skipped by structure rather than a fixed offset, since hosts differ in the bytes ahead of it.
    static func modulusLengthOffset(_ body: [UInt8]) throws -> Int {
        for offset in 8...24 where offset + 2 <= body.count {
            let length = Int(body[offset]) << 8 | Int(body[offset + 1])
            guard length == padLength || length == padLength + 1 else { continue }
            let g = offset + 2 + length
            guard g + 3 <= body.count, body[g] == 0, body[g + 1] == 1 else { continue }
            return offset
        }
        throw Failure.malformedChallenge("no modulus in header " + body.prefix(16).map { String(format: "%02x", $0) }.joined())
    }

    /// Computes A, M1 and the session keys. `privateKey` is 64 random bytes unless a test supplies them.
    public static func prove(_ challenge: Challenge, password: String, privateKey: [UInt8]? = nil) throws -> Proof {
        let n = BigUInt(bigEndian: challenge.modulus)
        let g = BigUInt(bigEndian: challenge.generator)
        let b = BigUInt(bigEndian: challenge.serverPublic)
        guard !(b % n).isZero else { throw Failure.badServerPublic }
        let nBytes = n.bigEndianBytes(count: padLength)
        let padG = g.bigEndianBytes(count: padLength)

        let dk = try pbkdf2(password: Array(password.utf8), salt: challenge.salt, iterations: challenge.iterations)
        let inner = sha512(Array(":".utf8) + dk)
        let x = BigUInt(bigEndian: sha512(challenge.salt + inner)) % n
        let k = BigUInt(bigEndian: sha512(nBytes + padG))

        let random = privateKey ?? (0..<64).map { _ in UInt8.random(in: .min ... .max) }
        let a = BigUInt(bigEndian: random) % (n - BigUInt(1)) + BigUInt(1)
        let bigA = g.power(a, modulus: n)
        let padA = bigA.bigEndianBytes(count: padLength)

        let u = BigUInt(bigEndian: sha512(padA + challenge.serverPublic))
        let kv = (k * g.power(x, modulus: n)) % n
        let reducedB = b % n
        let base = reducedB < kv ? reducedB + n - kv : reducedB - kv
        let s = base.power(a + u * x, modulus: n)
        let key = sha512(s.bigEndianBytes(count: padLength))

        let hn = sha512(nBytes), hg = sha512(padG)
        let xored = zip(hn, hg).map { $0 ^ $1 }
        let m1 = sha512(xored + sha512([]) + challenge.salt + padA + challenge.serverPublic + key)
        let wrap = Array(SHA256.hash(data: key).prefix(16))
        return Proof(clientPublic: padA, m1: m1, sessionKey: key, wrapKey: wrap)
    }

    /// C1: RSA-encrypted identity envelope, 654 bytes on the wire.
    public static func identityMessage(username: String, serverKeyDER: [UInt8]) throws -> [UInt8] {
        let user = Array(username.utf8)
        var inner = srpBE32(UInt32(user.count)) + user + [0, 0, 0]
        inner = srpBE32(UInt32(inner.count)) + inner
        let cipher = try HPRSA.encryptPKCS1(inner, spki: serverKeyDER)
        var body: [UInt8] = [1, 0] + Array("RSA1".utf8) + [0, 2] + srpBE16(UInt16(cipher.count)) + cipher
        body += [UInt8](repeating: 0, count: 650 - body.count)
        return srpBE32(650) + body
    }

    /// C2: the proof message, 1080 bytes on the wire.
    public static func proofMessage(_ proof: Proof, options: [UInt8]) -> [UInt8] {
        let clientRandom = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
        var sd = srpBE16(512) + proof.clientPublic + [64] + proof.m1
        sd += srpBE16(UInt16(options.count)) + options + [16] + clientRandom
        var body: [UInt8] = [1, 0] + Array("RSA1".utf8) + [0, 2]
        body += srpBE16(UInt16(sd.count + 4)) + srpBE32(UInt32(sd.count)) + sd
        body += [UInt8](repeating: 0, count: 1076 - body.count)
        return srpBE32(1076) + body
    }

    static func pbkdf2(password: [UInt8], salt: [UInt8], iterations: UInt64) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 128)
        let status = password.withUnsafeBufferPointer { pw in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                pw.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }, pw.count,
                salt, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), UInt32(iterations),
                &out, out.count
            )
        }
        guard status == kCCSuccess else { throw Failure.pbkdf2(status) }
        return out
    }

    static func sha512(_ bytes: [UInt8]) -> [UInt8] { Array(SHA512.hash(data: bytes)) }
}

/// RSA PKCS#1 v1.5 encryption with a host key given as DER SubjectPublicKeyInfo (spec §1.3).
public enum HPRSA {
    public enum Failure: Error { case badKey, encrypt(String) }

    public static func encryptPKCS1(_ plaintext: [UInt8], spki: [UInt8]) throws -> [UInt8] {
        let pkcs1 = try rsaPublicKey(fromSPKI: spki)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(Data(pkcs1) as CFData, attributes as CFDictionary, &error) else {
            throw Failure.badKey
        }
        guard let out = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(plaintext) as CFData, &error) else {
            throw Failure.encrypt(error.map { "\($0.takeRetainedValue())" } ?? "unknown")
        }
        return [UInt8](out as Data)
    }

    /// Extracts the PKCS#1 RSAPublicKey from a SubjectPublicKeyInfo; returns the input if it already is one.
    static func rsaPublicKey(fromSPKI der: [UInt8]) throws -> [UInt8] {
        var r = HPDERReader(der)
        let outer = try r.element(tag: 0x30)
        var seq = HPDERReader(outer)
        let first = try seq.peekTag()
        guard first == 0x30 else { return der }
        _ = try seq.element(tag: 0x30)
        let bits = try seq.element(tag: 0x03)
        guard bits.first == 0 else { throw Failure.badKey }
        return Array(bits.dropFirst())
    }
}

struct HPDERReader {
    let bytes: [UInt8]
    var offset = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func peekTag() throws -> UInt8 {
        guard offset < bytes.count else { throw HPRSA.Failure.badKey }
        return bytes[offset]
    }

    mutating func element(tag: UInt8) throws -> [UInt8] {
        guard offset + 2 <= bytes.count, bytes[offset] == tag else { throw HPRSA.Failure.badKey }
        offset += 1
        var length = Int(bytes[offset]); offset += 1
        if length & 0x80 != 0 {
            let count = length & 0x7f
            guard count <= 4, offset + count <= bytes.count else { throw HPRSA.Failure.badKey }
            length = bytes[offset..<(offset + count)].reduce(0) { $0 << 8 | Int($1) }
            offset += count
        }
        guard offset + length <= bytes.count else { throw HPRSA.Failure.badKey }
        defer { offset += length }
        return Array(bytes[offset..<(offset + length)])
    }
}

/// Big-endian cursor over a byte array.
public struct HPByteReader {
    public enum Failure: Error { case truncated }
    let bytes: [UInt8]
    public private(set) var offset = 0
    public init(_ bytes: [UInt8]) { self.bytes = bytes }
    public var remaining: Int { bytes.count - offset }

    public mutating func bytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= bytes.count else { throw Failure.truncated }
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }
    public mutating func u8() throws -> UInt8 { try bytes(1)[0] }
    public mutating func u16() throws -> UInt16 { try bytes(2).reduce(0) { $0 << 8 | UInt16($1) } }
    public mutating func u32() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
    public mutating func u64() throws -> UInt64 { try bytes(8).reduce(0) { $0 << 8 | UInt64($1) } }
}

fileprivate func srpBE16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
fileprivate func srpBE32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (24 - 8 * UInt32($0))) & 0xff) } }
