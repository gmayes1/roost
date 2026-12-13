import Foundation

public typealias HPBlockEncrypt = (_ block: [UInt8]) -> [UInt8]

public struct HPPointerButtons: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let left = HPPointerButtons(rawValue: 1)
    public static let right = HPPointerButtons(rawValue: 2)
    public static let middle = HPPointerButtons(rawValue: 4)
    public static let scrollUp = HPPointerButtons(rawValue: 8)
    public static let scrollDown = HPPointerButtons(rawValue: 16)
}

public struct HPDisplayMode: Equatable, Sendable {
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var logicalWidth: Int
    public var logicalHeight: Int
}

public enum HPMessages {
    public static let capabilityMask: [UInt8] = {
        var mask = [UInt8](repeating: 0, count: 32)
        mask[0] = 0xb0
        mask[2] = 0x0c
        mask[3] = 0x03
        mask[4] = 0x90
        mask[10] = 0x40
        return mask
    }()

    public static func viewerInfo() -> [UInt8] {
        var bytes: [UInt8] = [0x21, 0x00]
        HPWire.append16(&bytes, 62)
        HPWire.append16(&bytes, 1)
        HPWire.append32(&bytes, 2)
        for value: UInt32 in [6, 1, 0, 15, 3, 0] { HPWire.append32(&bytes, value) }
        bytes.append(contentsOf: capabilityMask)
        return bytes
    }

    public static let viewerInfoFollowUp: [UInt8] = [
        0x12, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    ]

    public static func viewerInfoWithFollowUp() -> [UInt8] {
        viewerInfo() + viewerInfoFollowUp
    }

    public static let setEncryptionToggle: [UInt8] = [0x12, 0x00, 0x00, 0x02, 0x00, 0x01, 0x00, 0x00]

    public static let encodings: [Int32] = [1010, 1011, 1002, 6, 16, 1104, 1100, -223, 1101, 1105, 1107, 1109, 1110]

    public static func setEncodings() -> [UInt8] {
        var bytes: [UInt8] = [0x02, 0x00]
        HPWire.append16(&bytes, encodings.count)
        for encoding in encodings { HPWire.append32(&bytes, UInt32(bitPattern: encoding)) }
        return bytes
    }

    public static func framebufferUpdateRequest(incremental: Bool, x: Int, y: Int, width: Int, height: Int) -> [UInt8] {
        var bytes: [UInt8] = [0x03, incremental ? 1 : 0]
        HPWire.append16(&bytes, x)
        HPWire.append16(&bytes, y)
        HPWire.append16(&bytes, width)
        HPWire.append16(&bytes, height)
        return bytes
    }

    public static func fullFramebufferUpdateRequest() -> [UInt8] {
        framebufferUpdateRequest(incremental: false, x: 0, y: 0, width: 0xffff, height: 0xffff)
    }

    public static func cursorPollRequest() -> [UInt8] {
        framebufferUpdateRequest(incremental: true, x: 0, y: 0, width: 1, height: 1)
    }

    public static func keyEvent(down: Bool, keysym: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [0x04, down ? 1 : 0, 0, 0]
        HPWire.append32(&bytes, keysym)
        return bytes
    }

    public static func autoPasteboard() -> [UInt8] {
        [0x15, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]
    }

    public static func clipboardRequest(metadataOnly: Bool = false) -> [UInt8] {
        [0x0b, metadataOnly ? 1 : 0, 0, 0, 0, 0, 0, 0]
    }

    private static let modeTemplates: [(Int, Int)] = [
        (1920, 1080), (1440, 900), (1920, 1080), (1440, 810), (1312, 848),
    ]

    public static func displayModes(logicalWidth: Int, logicalHeight: Int, scale: Double) -> [HPDisplayMode] {
        let horizontal = Double(logicalWidth) / 1920
        let vertical = Double(logicalHeight) / 1080
        return modeTemplates.map { template in
            let width = Int(Double(template.0) * horizontal + 0.5)
            let height = Int(Double(template.1) * vertical + 0.5)
            return HPDisplayMode(
                pixelWidth: Int(Double(width) * scale + 0.5),
                pixelHeight: Int(Double(height) * scale + 0.5),
                logicalWidth: width,
                logicalHeight: height
            )
        }
    }

    public static func setDisplayConfiguration(
        logicalWidth: Int, logicalHeight: Int, scale: Double, name: String, hdr: Bool = false
    ) -> [UInt8] {
        let modes = displayModes(logicalWidth: logicalWidth, logicalHeight: logicalHeight, scale: scale)
        let descriptorSize = 0x9c + 28 * modes.count
        var bytes: [UInt8] = [0x1d, 0x00]
        HPWire.append16(&bytes, descriptorSize + 12 - 4)
        HPWire.append16(&bytes, 1)
        HPWire.append16(&bytes, 1)
        HPWire.append32(&bytes, 0)

        var descriptor: [UInt8] = []
        HPWire.append16(&descriptor, descriptorSize)
        var nameBytes = Array(name.utf8.prefix(119))
        nameBytes.append(contentsOf: [UInt8](repeating: 0, count: 120 - nameBytes.count))
        descriptor.append(contentsOf: nameBytes)
        HPWire.append32(&descriptor, 1)
        HPWire.append32(&descriptor, 4)
        HPWire.append32(&descriptor, Float(369.4545593261719).bitPattern)
        HPWire.append32(&descriptor, Float(207.81817626953125).bitPattern)
        HPWire.append32(&descriptor, 3840)
        HPWire.append32(&descriptor, 2160)
        HPWire.append16(&descriptor, 0)
        HPWire.append16(&descriptor, 0)
        HPWire.append32(&descriptor, 7)
        HPWire.append16(&descriptor, modes.count)
        for mode in modes {
            HPWire.append32(&descriptor, UInt32(mode.pixelWidth))
            HPWire.append32(&descriptor, UInt32(mode.pixelHeight))
            HPWire.append32(&descriptor, UInt32(mode.logicalWidth))
            HPWire.append32(&descriptor, UInt32(mode.logicalHeight))
            HPWire.append64(&descriptor, Double(60).bitPattern)
            HPWire.append32(&descriptor, hdr ? 1 : 0)
        }
        bytes.append(contentsOf: descriptor)
        return bytes
    }

    public static func sessionSelectShare(consoleUser: String) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 72)
        body[1] = 0x02
        body[6] = 0x00
        for (index, byte) in consoleUser.utf8.prefix(63).enumerated() { body[8 + index] = byte }
        var bytes: [UInt8] = []
        HPWire.append16(&bytes, body.count)
        return bytes + body
    }

    public static func sessionSelectAlt(username: String, password: String, encrypt: HPBlockEncrypt) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 200)
        body[1] = 0x02
        body[6] = 0x02
        let user = encryptPadded(username, encrypt: encrypt)
        let pass = encryptPadded(password, encrypt: encrypt)
        body.replaceSubrange(0x48..<0x88, with: user)
        body.replaceSubrange(0x88..<0xc8, with: pass)
        var bytes: [UInt8] = []
        HPWire.append16(&bytes, body.count)
        return bytes + body
    }

    private static func encryptPadded(_ text: String, encrypt: HPBlockEncrypt) -> [UInt8] {
        var padded = Array(text.utf8.prefix(64))
        padded.append(contentsOf: [UInt8](repeating: 0, count: 64 - padded.count))
        var output: [UInt8] = []
        for start in stride(from: 0, to: 64, by: 16) {
            output.append(contentsOf: encrypt(Array(padded[start..<start + 16])))
        }
        return output
    }

    public static func pointerEvent(buttons: HPPointerButtons, x: Int, y: Int, encrypt: HPBlockEncrypt) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 16)
        block[10] = 0xff
        block[11] = buttons.rawValue
        block[12] = UInt8(truncatingIfNeeded: x >> 8)
        block[13] = UInt8(truncatingIfNeeded: x)
        block[14] = UInt8(truncatingIfNeeded: y >> 8)
        block[15] = UInt8(truncatingIfNeeded: y)
        return [0x10, 0x00] + encrypt(block)
    }
}
