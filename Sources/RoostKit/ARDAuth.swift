import CommonCrypto
import CryptoKit
import Foundation

/// Apple Remote Desktop authentication (RFB security type 30).
public enum ARDAuth {
    public struct Parameters: Sendable {
        public var generator: UInt16
        public var prime: [UInt8]
        public var serverPublicKey: [UInt8]
    }

    public struct Response: Sendable {
        public var ciphertext: [UInt8]
        public var clientPublicKey: [UInt8]
    }

    public enum Failure: Error {
        case credentialsTooLong
        case encryptionFailed(Int32)
    }

    /// Builds the client's reply: 128 bytes of AES-128-ECB ciphertext followed by the client public key.
    public static func respond(
        to parameters: Parameters,
        username: String,
        password: String,
        privateKey: [UInt8]? = nil,
        padding: [UInt8]? = nil
    ) throws -> Response {
        let keyLength = parameters.prime.count
        let prime = BigUInt(bigEndian: parameters.prime)
        let generator = BigUInt(UInt64(parameters.generator))
        let privateBytes = privateKey ?? randomBytes(64)
        let exponent = BigUInt(bigEndian: privateBytes)

        let clientPublic = generator.power(exponent, modulus: prime).bigEndianBytes(count: keyLength)
        let shared = BigUInt(bigEndian: parameters.serverPublicKey)
            .power(exponent, modulus: prime)
            .bigEndianBytes(count: keyLength)
        let key = Array(Insecure.MD5.hash(data: shared))

        var credentials = padding ?? randomBytes(128)
        let user = Array(username.utf8)
        let pass = Array(password.utf8)
        guard user.count < 64, pass.count < 64 else { throw Failure.credentialsTooLong }
        credentials.replaceSubrange(0..<user.count, with: user)
        credentials[user.count] = 0
        credentials.replaceSubrange(64..<(64 + pass.count), with: pass)
        credentials[64 + pass.count] = 0

        return Response(ciphertext: try aesECB(credentials, key: key), clientPublicKey: clientPublic)
    }

    static func aesECB(_ input: [UInt8], key: [UInt8]) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionECBMode),
            key, key.count, nil, input, input.count, &output, output.count, &moved
        )
        guard status == kCCSuccess else { throw Failure.encryptionFailed(status) }
        return output
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices { bytes[index] = .random(in: .min ... .max) }
        return bytes
    }
}
