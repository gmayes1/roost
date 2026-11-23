import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Failures raised by the clipboard codecs.
public enum HPClipboardError: Error, Equatable {
    case truncated
    case badHeader
}

/// A named alias attached to a pasteboard item.
public struct HPClipboardAlias: Equatable, Sendable {
    public var name: String
    public var value: [UInt8]
}

/// One pasteboard item: a UTI, its aliases and its data.
public struct HPClipboardItem: Equatable, Sendable {
    public var uti: String
    public var aliases: [HPClipboardAlias]
    public var data: [UInt8]

    public init(uti: String, aliases: [HPClipboardAlias] = [], data: [UInt8]) {
        self.uti = uti
        self.aliases = aliases
        self.data = data
    }
}

/// The content chosen from a host pasteboard.
public enum HPClipboardContent: Equatable, Sendable {
    case text(String)
    case png([UInt8])
}

/// A parsed 0x1f ClipboardSend message.
public struct HPClipboardMessage: Equatable, Sendable {
    public var promiseOnly: Bool
    public var uncompressedSize: Int
    public var items: [HPClipboardItem]
}

/// Codec for the 0x1f ClipboardSend message and its inner archive.
public enum HPClipboard {
    public static let headerLength = 16
    public static let utf8Text = "public.utf8-plain-text"
    public static let png = "public.png"

    /// Encodes items as the inner archive.
    public static func encodeArchive(_ items: [HPClipboardItem]) -> [UInt8] {
        var bytes: [UInt8] = []
        HPWire.append32(&bytes, UInt32(items.count))
        for item in items {
            let uti = Array(item.uti.utf8)
            HPWire.append32(&bytes, UInt32(uti.count))
            bytes.append(contentsOf: uti)
            HPWire.append32(&bytes, 0)
            HPWire.append32(&bytes, UInt32(item.aliases.count))
            for alias in item.aliases {
                let name = Array(alias.name.utf8)
                HPWire.append32(&bytes, UInt32(name.count))
                bytes.append(contentsOf: name)
                HPWire.append32(&bytes, UInt32(alias.value.count))
                bytes.append(contentsOf: alias.value)
            }
            HPWire.append32(&bytes, UInt32(item.data.count))
            bytes.append(contentsOf: item.data)
        }
        return bytes
    }

    /// Decodes an inner archive; an empty archive has no items.
    public static func decodeArchive(_ bytes: [UInt8]) throws -> [HPClipboardItem] {
        if bytes.isEmpty { return [] }
        var position = 0
        func readU32() throws -> Int {
            guard bytes.count - position >= 4 else { throw HPClipboardError.truncated }
            defer { position += 4 }
            return Int(HPWire.u32(bytes, position))
        }
        func readBytes(_ count: Int) throws -> [UInt8] {
            guard count >= 0, bytes.count - position >= count else { throw HPClipboardError.truncated }
            defer { position += count }
            return Array(bytes[position..<position + count])
        }
        let itemCount = try readU32()
        var items: [HPClipboardItem] = []
        for _ in 0..<itemCount {
            let uti = String(decoding: try readBytes(try readU32()), as: UTF8.self)
            _ = try readU32()
            let aliasCount = try readU32()
            var aliases: [HPClipboardAlias] = []
            for _ in 0..<aliasCount {
                let name = String(decoding: try readBytes(try readU32()), as: UTF8.self)
                aliases.append(HPClipboardAlias(name: name, value: try readBytes(try readU32())))
            }
            items.append(HPClipboardItem(uti: uti, aliases: aliases, data: try readBytes(try readU32())))
        }
        return items
    }

    /// Builds a complete 0x1f message carrying `items`.
    public static func message(items: [HPClipboardItem], promiseOnly: Bool = false) throws -> [UInt8] {
        let archive = encodeArchive(items)
        let compressed = try HPZlib.compress(archive)
        var bytes: [UInt8] = [0x1f, 0x00, promiseOnly ? 1 : 0, 0x00]
        HPWire.append32(&bytes, 0)
        HPWire.append32(&bytes, UInt32(archive.count))
        HPWire.append32(&bytes, UInt32(compressed.count))
        return bytes + compressed
    }

    /// Builds the 0x1f message that sets the host pasteboard to UTF-8 text, with CRLF normalised to LF.
    public static func textMessage(_ text: String) throws -> [UInt8] {
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n")
        return try message(items: [HPClipboardItem(uti: utf8Text, data: Array(normalised.utf8))])
    }

    /// Builds the 0x1f message that sets the host pasteboard to a PNG image.
    public static func pngMessage(_ data: [UInt8]) throws -> [UInt8] {
        try message(items: [HPClipboardItem(uti: png, data: data)])
    }

    /// The total length of a message whose first 16 bytes are `header`, or nil if the header is malformed.
    public static func totalLength(header: [UInt8]) -> Int? {
        guard header.count >= headerLength, header[0] == 0x1f else { return nil }
        return headerLength + Int(HPWire.u32(header, 12))
    }

    /// Parses one complete 0x1f message (header plus compressed body).
    public static func parse(_ message: [UInt8]) throws -> HPClipboardMessage {
        guard message.count >= headerLength, message[0] == 0x1f else { throw HPClipboardError.badHeader }
        let uncompressed = Int(HPWire.u32(message, 8))
        let compressedLength = Int(HPWire.u32(message, 12))
        guard message.count >= headerLength + compressedLength else { throw HPClipboardError.truncated }
        let inflated = uncompressed == 0 ? [] : try HPZlib.inflate(Array(message[headerLength..<headerLength + compressedLength]))
        return HPClipboardMessage(promiseOnly: message[2] & 1 != 0, uncompressedSize: uncompressed, items: try decodeArchive(inflated))
    }

    /// Chooses what to paste from host items: UTF-8 text, other text flavors, Mac text, then PNG, then TIFF converted to PNG.
    public static func choose(from items: [HPClipboardItem]) -> HPClipboardContent? {
        func normalise(_ text: String) -> String { text.replacingOccurrences(of: "\r\n", with: "\n") }
        if let item = items.first(where: { $0.uti == utf8Text }) {
            return .text(normalise(String(decoding: item.data, as: UTF8.self)))
        }
        for item in items where item.uti.hasPrefix("public.") && item.uti.contains("text") && item.uti != "public.utf8-plain-text" {
            if item.uti.contains("utf16") {
                if let text = decodeUTF16(item.data, bigEndianDefault: item.uti.contains("external")) { return .text(normalise(text)) }
            } else if let text = String(bytes: item.data, encoding: .utf8) {
                return .text(normalise(text))
            }
        }
        if let item = items.first(where: { $0.uti == "com.apple.traditional-mac-plain-text" }),
           let text = String(bytes: item.data, encoding: .macOSRoman) {
            return .text(normalise(text))
        }
        if let item = items.first(where: { $0.uti == png }) { return .png(item.data) }
        if let item = items.first(where: { $0.uti == "public.tiff" }), let converted = pngFromTIFF(item.data) {
            return .png(converted)
        }
        return nil
    }

    /// Decodes UTF-16 honouring a byte-order mark, otherwise little-endian unless `bigEndianDefault`.
    public static func decodeUTF16(_ data: [UInt8], bigEndianDefault: Bool) -> String? {
        var bytes = data
        var bigEndian = bigEndianDefault
        if bytes.count >= 2 {
            if bytes[0] == 0xfe, bytes[1] == 0xff {
                bigEndian = true
                bytes.removeFirst(2)
            } else if bytes[0] == 0xff, bytes[1] == 0xfe {
                bigEndian = false
                bytes.removeFirst(2)
            }
        }
        return String(bytes: bytes, encoding: bigEndian ? .utf16BigEndian : .utf16LittleEndian)
    }

    /// Converts TIFF data to PNG with ImageIO.
    public static func pngFromTIFF(_ tiff: [UInt8]) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(Data(tiff) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Array(output as Data)
    }
}
