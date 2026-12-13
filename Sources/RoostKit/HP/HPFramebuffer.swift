import Foundation

public enum HPParseError: Error, Equatable {
    case unknownEncoding(Int32)
    case unknownMessage(UInt8)
    case malformed(String)
}

public struct HPRekeyRectangle: Equatable, Sendable {
    public var generation: UInt32
    public var wrappedKey: [UInt8]
    public var wrappedIV: [UInt8]
}

public struct HPCursorRectangle: Equatable, Sendable {
    public var hotspotX: Int
    public var hotspotY: Int
    public var width: Int
    public var height: Int
    public var cacheId: UInt32
    public var compressed: [UInt8]
}

public struct HPDisplayRect: Equatable, Sendable {
    public var top: Int
    public var left: Int
    public var bottom: Int
    public var right: Int

    public var width: Int { right - left }
    public var height: Int { bottom - top }
}

public struct HPDisplayRecord: Equatable, Sendable {
    public var horizontalScale: Double
    public var verticalScale: Double
    public var displayID: UInt32
    public var logical: HPDisplayRect
    public var pixel: HPDisplayRect
}

public struct HPDisplayLayout: Equatable, Sendable {
    public var version: Int
    public var scaledWidth: Int
    public var scaledHeight: Int
    public var backingWidth: Int
    public var backingHeight: Int
    public var flags: UInt32
    public var displays: [HPDisplayRecord]

    public static func parse(_ data: [UInt8]) -> HPDisplayLayout? {
        guard data.count >= 20 else { return nil }
        let count = HPWire.u16(data, 18)
        var displays: [HPDisplayRecord] = []
        for index in 0..<count {
            let base = 20 + 56 * index
            guard base + 56 <= data.count else { break }
            func rect(_ offset: Int) -> HPDisplayRect {
                HPDisplayRect(
                    top: HPWire.u16(data, base + offset), left: HPWire.u16(data, base + offset + 2),
                    bottom: HPWire.u16(data, base + offset + 4), right: HPWire.u16(data, base + offset + 6)
                )
            }
            let logical = rect(20)
            let pixel = rect(28)
            guard pixel.right > pixel.left, pixel.bottom > pixel.top else { continue }
            var horizontal: UInt64 = 0
            var vertical: UInt64 = 0
            for byte in 0..<8 {
                horizontal = horizontal << 8 | UInt64(data[base + byte])
                vertical = vertical << 8 | UInt64(data[base + 8 + byte])
            }
            displays.append(
                HPDisplayRecord(
                    horizontalScale: Double(bitPattern: horizontal), verticalScale: Double(bitPattern: vertical),
                    displayID: HPWire.u32(data, base + 16), logical: logical, pixel: pixel
                ))
        }
        return HPDisplayLayout(
            version: HPWire.u16(data, 0),
            scaledWidth: HPWire.u16(data, 2), scaledHeight: HPWire.u16(data, 4),
            backingWidth: HPWire.u16(data, 6), backingHeight: HPWire.u16(data, 8),
            flags: HPWire.u32(data, 14), displays: displays
        )
    }
}

public enum HPRectangle: Equatable, Sendable {
    case rekey(HPRekeyRectangle)
    case answer([UInt8])
    case skipped(encoding: Int32, length: Int)
    case cursor(HPCursorRectangle)
    case layout(HPDisplayLayout)
}

public struct HPFramebufferUpdate: Equatable, Sendable {
    public var rectangles: [HPRectangle]

    public static func parse(_ bytes: [UInt8], from start: Int = 0) throws -> (
        update: HPFramebufferUpdate, consumed: Int
    )? {
        guard bytes.count - start >= 4 else { return nil }
        guard bytes[start] == 0x00 else { throw HPParseError.unknownMessage(bytes[start]) }
        let count = HPWire.u16(bytes, start + 2)
        var position = start + 4
        var rectangles: [HPRectangle] = []
        for _ in 0..<count {
            guard bytes.count - position >= 12 else { return nil }
            let x = HPWire.u16(bytes, position)
            let y = HPWire.u16(bytes, position + 2)
            let width = HPWire.u16(bytes, position + 4)
            let height = HPWire.u16(bytes, position + 6)
            let encoding = Int32(bitPattern: HPWire.u32(bytes, position + 8))
            position += 12
            switch encoding {
            case 1103:
                guard bytes.count - position >= 36 else { return nil }
                rectangles.append(
                    .rekey(
                        HPRekeyRectangle(
                            generation: HPWire.u32(bytes, position),
                            wrappedKey: Array(bytes[position + 4..<position + 20]),
                            wrappedIV: Array(bytes[position + 20..<position + 36])
                        )))
                position += 36
            case 1010, 1011, 1002, 1105, 1107, 1109, 1110:
                guard bytes.count - position >= 2 else { return nil }
                let length = HPWire.u16(bytes, position)
                guard bytes.count - position - 2 >= length else { return nil }
                let payload = Array(bytes[position + 2..<position + 2 + length])
                position += 2 + length
                switch encoding {
                case 1010:
                    rectangles.append(.answer(payload))
                case 1105:
                    guard let layout = HPDisplayLayout.parse(payload) else {
                        throw HPParseError.malformed("layout shorter than 20 bytes")
                    }
                    rectangles.append(.layout(layout))
                default:
                    rectangles.append(.skipped(encoding: encoding, length: length))
                }
            case 1104:
                guard bytes.count - position >= 8 else { return nil }
                let cacheId = HPWire.u32(bytes, position)
                let length = Int(HPWire.u32(bytes, position + 4))
                guard bytes.count - position - 8 >= length else { return nil }
                rectangles.append(
                    .cursor(
                        HPCursorRectangle(
                            hotspotX: x, hotspotY: y, width: width, height: height, cacheId: cacheId,
                            compressed: Array(bytes[position + 8..<position + 8 + length])
                        )))
                position += 8 + length
            default:
                throw HPParseError.unknownEncoding(encoding)
            }
        }
        return (HPFramebufferUpdate(rectangles: rectangles), position - start)
    }
}

public struct HPMiscStatus: Equatable, Sendable {
    public var length: Int
    public var version: Int
    public var command: Int

    public var isClipboardChanged: Bool { command == 2 }
    public var isTick: Bool { command == 12 }
    public var isSessionChanged: Bool { command == 11 }
}

public enum HPHostMessage: Equatable, Sendable {
    case framebufferUpdate(HPFramebufferUpdate)
    case miscStatus(HPMiscStatus)
    case clipboard(HPClipboardMessage)
    case bell
}

public struct HPHostStream: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
    }

    public mutating func appendRecord(_ body: [UInt8]) {
        if buffer.count >= HPClipboard.headerLength, buffer[0] == 0x1f,
            let total = HPClipboard.totalLength(header: buffer), buffer.count < total
        {
            buffer.append(contentsOf: body.prefix(total - buffer.count))
        } else {
            buffer.append(contentsOf: body)
        }
    }

    public var pendingCount: Int { buffer.count }

    public mutating func next() throws -> HPHostMessage? {
        guard let first = buffer.first else { return nil }
        switch first {
        case 0x00:
            guard let (update, consumed) = try HPFramebufferUpdate.parse(buffer) else { return nil }
            buffer.removeFirst(consumed)
            return .framebufferUpdate(update)
        case 0x14:
            guard buffer.count >= 4 else { return nil }
            let length = HPWire.u16(buffer, 2)
            guard buffer.count >= 4 + length else { return nil }
            let status = HPMiscStatus(
                length: length,
                version: length >= 2 ? HPWire.u16(buffer, 4) : 0,
                command: length >= 4 ? HPWire.u16(buffer, 6) : 0
            )
            buffer.removeFirst(4 + length)
            return .miscStatus(status)
        case 0x1f:
            guard buffer.count >= HPClipboard.headerLength, let total = HPClipboard.totalLength(header: buffer) else {
                return nil
            }
            guard buffer.count >= total else { return nil }
            let raw = Array(buffer[0..<total])
            buffer.removeFirst(total)
            return .clipboard(try HPClipboard.parse(raw))
        case 0x02:
            buffer.removeFirst()
            return .bell
        default:
            throw HPParseError.unknownMessage(first)
        }
    }
}

public struct HPSessionSelectPrompt: Equatable, Sendable {
    public static let length = 76
    public var capabilityFlags: UInt32
    public var consoleUser: String

    public static func isPrompt(prefix: [UInt8]) -> Bool {
        prefix.count >= 4 && prefix[0] == 0x00 && prefix[1] == 0x4a && prefix[2] == 0x00 && prefix[3] == 0x01
    }

    public static func parse(_ bytes: [UInt8]) -> HPSessionSelectPrompt? {
        guard bytes.count >= length, isPrompt(prefix: bytes) else { return nil }
        let nameBytes = bytes[12..<76].prefix { $0 != 0 }
        return HPSessionSelectPrompt(
            capabilityFlags: HPWire.u32(bytes, 4), consoleUser: String(decoding: nameBytes, as: UTF8.self))
    }

    public func isAvailable(command: Int) -> Bool {
        capabilityFlags & (1 << UInt32(command)) != 0
    }
}

public struct HPServerInit: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var name: String

    public static func parse(_ bytes: [UInt8]) -> (value: HPServerInit, consumed: Int)? {
        guard bytes.count >= 24 else { return nil }
        let nameLength = Int(HPWire.u32(bytes, 20))
        guard nameLength <= 1 << 20, bytes.count - 24 >= nameLength else { return nil }
        let name = String(decoding: bytes[24..<24 + nameLength], as: UTF8.self)
        return (HPServerInit(width: HPWire.u16(bytes, 0), height: HPWire.u16(bytes, 2), name: name), 24 + nameLength)
    }
}
