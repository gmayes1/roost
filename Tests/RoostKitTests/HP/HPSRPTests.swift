import CryptoKit
import Foundation
import Security
import Testing

@testable import RoostKit

@Suite struct HPSRPTests {
    static func hex(_ s: String) -> [UInt8] {
        stride(from: 0, to: s.count, by: 2).map { i in
            let a = s.index(s.startIndex, offsetBy: i)
            return UInt8(s[a..<s.index(a, offsetBy: 2)], radix: 16)!
        }
    }

    static let n = hex(
        "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7edee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3be39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa051015728e5a8aaac42dad33170d04507a33a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864d87602733ec86a64521f2b18177b200cbbe117577a615d6c770988c0bad946e208e24fa074e5ab3143db5bfce0fd108e4b82d120a92108011a723c12a787e6d788719a10bdba5b2699c327186af4e23c1a946834b6150bda2583e9ca2ad44ce8dbbbc2db04de8ef92e8efc141fbecaa6287c59474e6bc05d99b2964fa090c3a2233ba186515be7ed1f612970cee2d7afb81bdd762170481cd0069127d5b05aa993b4ea988d8fddc186ffb7dc90a6c08f4df435c934063199ffffffffffffffff"
    )
    static let b = hex(
        "5f7ad7d3d2ee0b870ea2456b76fdab1a120130e812734bc0a297ba68b8b3dd34425e834aa25eecc3b94be09c4d5d4641600ea6e5d234f377755513fa7e8004af286e6fb5715b683534672f9e9982b89652181b319a39d0612647180918b6d91cf3a6f48d442721c30a0783d97ecc69e87c4cbbb47bde05509c17af0fb5f068fbd8997a24ee64c5671338aad308ae6c8914e78005080100469de8459f20d9cb97f62578a2acf2f65893a81a54fb0d8bb761cd990c2edf73fcb1a32c65c8a5a05aae4ed8b01e79e26b7cca117aa5da951b1afe70dfb08f00b0e7c6d37617fe338eb5a5e69fe2e4bef467f3e0dace6492b3f8de2c5d11bfde802c5ca562afbbb7abf38325467916944f371f6a64f7a0d9299c80f418efdc6b00d39c34924ce74c30c363e6e9cc345cd4bf7817fd634fc28afe0fb1e641de22f5618e6d3224f8f77bd664b44db855b0e5bb775aea9dc3ff76494f6d34d484d9bfcd75bf01c7691d8ee595aca8b528051f39b2a0d7d24bf8375bf33af6791f3182348fa930b17da0b822b1ca3e2aca9e7bf596ffbd4eeca925e7b744134359e46180e90fb1ae4ddb3cf5fce484702ff6ad26383ad31288409ec01e1fed97d55100eb1c42bbcfc33c36f4dc84ef30acb45db80d2a77a944815c1a0b280b8ad65d4d6a83bd9ce03591fb5894431339bdd0cfefcf6f3d7e7d3be3a8d9101b845b3e9dc431178137e7d43a"
    )
    static let salt = (0..<32).map { UInt8($0) }
    static let options = Array("mda=SHA-512,replay_detection,conf+int=ChaCha20-Poly1305,kdf=SALTED-SHA512-PBKDF2".utf8)

    @Test func `Proof matches independent implementation`() throws {
        let challenge = HPSRPClient.Challenge(
            modulus: Self.n, generator: [5], salt: Self.salt, serverPublic: Self.b, iterations: 1000,
            options: Self.options)
        let privateKey = (0..<64).map { UInt8((11 * $0 + 5) % 256) }
        let proof = try HPSRPClient.prove(challenge, password: "correct horse", privateKey: privateKey)
        #expect(
            proof.clientPublic
                == Self.hex(
                    "9434f17b67278595b1acfcd1361c5f0c4c62f3c34fd19afbd885125f82e19aa811df0c75b93f5ca980e3d8e8f7dad185f29fa572ac0f3c68cdcc7890c80b56d035cef4bb7c723b3379136b2612b56e05a86baf7e429a323bd4e75c3cdb9a8a2000e97e5e2b8ce56bf0e97c87997e231b7bfefbb5e86bf511fff3b46dea931dad6496b70c028cd72c41b9316c93dc054115c9dbc0e511eab68bd6520e38108aec80b29f399176ed13376f6bd4df18810a76f9faf919dfc7171bf656d24635f12d94ed095386803347e8e12c0aba2c391c3f03c634631cbc52d1fa392c4006d30b37e90745bcab6753a483d7c3bbe792000c19902511b398d57158fa86c382bc29bfbd5e387999e746509679684b7925c3478ef707603bc9db2f8f0869c315aded07b69749a7272a265e454eb3fd401f02329b71391d26c557efef3824af0d631f5653ed91abbeabbf29deab11cf9aaf3be482175e29c7eb5f0d845fdf6b203e862eec94d32d2af62472e84482af3e6a3105c58a087a835fac7cc09b74ee201292e0d4121e66bc48da1696d716c70f18a9fd1c67ca0d4308981c7e8c0f0d8fd522c01cb130ca04f7fba9f88d458ad7904e2220d6e06fa9491aac83920ff0d776202d46150a5a879a5e7eed865b2faf7c6975947191e95f036635c9a69c572615687390d54ab583e9365975116bcb9150c5df42424eb3eac22621d69bfd28f2ee5a"
                ))
        #expect(
            proof.sessionKey
                == Self.hex(
                    "36f3ec620ba782c4a3050e74154e0e459c85be33864cf6dcefceebce11fee72074eca147526f3d41a7821d885ca1675515e0f022e11bf8f341d150a0459ae8f9"
                ))
        #expect(
            proof.m1
                == Self.hex(
                    "f3066d6f13656e175e32fc35040c24cfa9066c633c6dd1f710bac5f3f7e74cbbfa2ede388e5cee20c705ef8c75c8e70e826924df083ed4affc4001c21bd80da8"
                ))
        #expect(proof.wrapKey == Self.hex("a0be8fbd528a78eb2f303d3a657d8947"))
    }

    @Test func `Parses challenge layout`() throws {
        var body: [UInt8] = [3] + [0, 0, 4, 0x8d] + [0, 0, 4, 0x89] + [0]
        body += [0x02, 0x01, 0x00] + Self.n
        body += [0x00, 0x01, 0x05]
        body += [32] + Self.salt
        body += [0x02, 0x00] + Self.b
        body += [0, 0, 0, 0, 0, 0, 0x03, 0xe8]
        body += [0, UInt8(Self.options.count)] + Self.options
        #expect(body.count == 1165)
        let challenge = try HPSRPClient.parseChallenge(body)
        #expect(challenge.modulus == Self.n)
        #expect(challenge.generator == [5])
        #expect(challenge.salt == Self.salt)
        #expect(challenge.serverPublic == Self.b)
        #expect(challenge.iterations == 1000)
        #expect(challenge.options == Self.options)
    }

    @Test func `Short challenge means legacy path`() {
        #expect(throws: HPSRPClient.Failure.challengeTooShort(12)) {
            try HPSRPClient.parseChallenge([UInt8](repeating: 0, count: 12))
        }
    }

    @Test func `Proof message layout`() throws {
        let proof = HPSRPClient.Proof(
            clientPublic: [UInt8](repeating: 1, count: 512), m1: [UInt8](repeating: 2, count: 64), sessionKey: [],
            wrapKey: [])
        let message = HPSRPClient.proofMessage(proof, options: Self.options)
        #expect(message.count == 1080)
        #expect(Array(message[0..<4]) == [0, 0, 0x04, 0x34])
        #expect(Array(message[4..<12]) == [1, 0] + Array("RSA1".utf8) + [0, 2])
        #expect(Array(message[12..<18]) == [0x02, 0xaa, 0, 0, 0x02, 0xa6])
    }

    @Test func `Identity round trips through RSA`() throws {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        var error: Unmanaged<CFError>?
        let privateKey = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
        let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
        let pkcs1 = [UInt8](try #require(SecKeyCopyExternalRepresentation(publicKey, &error)) as Data)
        let algorithm: [UInt8] = [
            0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00,
        ]
        func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
            let n = content.count
            let length: [UInt8] =
                n < 128 ? [UInt8(n)] : n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 0xff)]
            return [tag] + length + content
        }
        let spki = der(0x30, algorithm + der(0x03, [0] + pkcs1))
        let message = try HPSRPClient.identityMessage(username: "mayes", serverKeyDER: spki)
        #expect(message.count == 654)
        let cipher = Array(message[14..<270])
        let plain = [UInt8](
            try #require(SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, Data(cipher) as CFData, &error))
                as Data)
        #expect(plain == [0, 0, 0, 12, 0, 0, 0, 5] + Array("mayes".utf8) + [0, 0, 0])
        #expect(message[270...].allSatisfy { $0 == 0 })
    }
}
