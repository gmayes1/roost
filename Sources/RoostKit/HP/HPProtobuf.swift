import Foundation

enum HPWire {
    static func u16(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

    static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    static func append16(_ bytes: inout [UInt8], _ value: Int) {
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    static func append32(_ bytes: inout [UInt8], _ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    static func append64(_ bytes: inout [UInt8], _ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }
}

/// Failures raised while reading protobuf data.
public enum HPProtobufError: Error, Equatable {
    case truncated
    case unsupportedWireType(Int)
    case varintOverflow
}

/// One decoded protobuf field; varint fields fill `varint`, other fields fill `bytes`.
public struct HPProtobufField: Equatable, Sendable {
    public var number: Int
    public var wireType: Int
    public var varint: UInt64
    public var bytes: [UInt8]
}

/// Minimal protobuf writer for varint and length-delimited fields.
public struct HPProtobufWriter: Sendable {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    /// Appends a raw base-128 varint.
    public mutating func appendRawVarint(_ value: UInt64) {
        var remaining = value
        while remaining >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: remaining) | 0x80)
            remaining >>= 7
        }
        bytes.append(UInt8(remaining))
    }

    /// Appends already-encoded protobuf bytes unchanged.
    public mutating func appendRaw(_ encoded: [UInt8]) {
        bytes.append(contentsOf: encoded)
    }

    /// Appends a varint field (wire type 0).
    public mutating func appendVarint(field: Int, _ value: UInt64) {
        appendRawVarint(UInt64(field) << 3)
        appendRawVarint(value)
    }

    /// Appends a length-delimited bytes field (wire type 2).
    public mutating func appendBytes(field: Int, _ value: [UInt8]) {
        appendRawVarint(UInt64(field) << 3 | 2)
        appendRawVarint(UInt64(value.count))
        bytes.append(contentsOf: value)
    }

    /// Appends a UTF-8 string field.
    public mutating func appendString(field: Int, _ value: String) {
        appendBytes(field: field, Array(value.utf8))
    }

    /// Appends a nested message built by `build`.
    public mutating func appendMessage(field: Int, _ build: (inout HPProtobufWriter) -> Void) {
        var nested = HPProtobufWriter()
        build(&nested)
        appendBytes(field: field, nested.bytes)
    }
}

/// Minimal protobuf reader that iterates top-level fields.
public struct HPProtobufReader: Sendable {
    private let data: [UInt8]
    private var position = 0

    public init(_ data: [UInt8]) {
        self.data = data
    }

    /// Returns the next field, or nil at the end of the data.
    public mutating func next() throws -> HPProtobufField? {
        guard position < data.count else { return nil }
        let key = try readVarint()
        let number = Int(key >> 3)
        let wireType = Int(key & 7)
        switch wireType {
        case 0:
            return HPProtobufField(number: number, wireType: 0, varint: try readVarint(), bytes: [])
        case 2:
            let length = Int(try readVarint())
            guard length >= 0, data.count - position >= length else { throw HPProtobufError.truncated }
            let value = Array(data[position..<position + length])
            position += length
            return HPProtobufField(number: number, wireType: 2, varint: 0, bytes: value)
        case 1:
            guard data.count - position >= 8 else { throw HPProtobufError.truncated }
            let value = Array(data[position..<position + 8])
            position += 8
            return HPProtobufField(number: number, wireType: 1, varint: 0, bytes: value)
        case 5:
            guard data.count - position >= 4 else { throw HPProtobufError.truncated }
            let value = Array(data[position..<position + 4])
            position += 4
            return HPProtobufField(number: number, wireType: 5, varint: 0, bytes: value)
        default:
            throw HPProtobufError.unsupportedWireType(wireType)
        }
    }

    /// Reads every remaining field.
    public mutating func allFields() throws -> [HPProtobufField] {
        var fields: [HPProtobufField] = []
        while let field = try next() { fields.append(field) }
        return fields
    }

    /// Reads all fields of `data`.
    public static func fields(_ data: [UInt8]) throws -> [HPProtobufField] {
        var reader = HPProtobufReader(data)
        return try reader.allFields()
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard position < data.count else { throw HPProtobufError.truncated }
            let byte = data[position]
            position += 1
            if shift >= 64 { throw HPProtobufError.varintOverflow }
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }
}

extension Array where Element == HPProtobufField {
    /// The first varint value stored under `number`.
    public func firstVarint(_ number: Int) -> UInt64? {
        first { $0.number == number && $0.wireType == 0 }?.varint
    }

    /// The first length-delimited value stored under `number`.
    public func firstBytes(_ number: Int) -> [UInt8]? {
        first { $0.number == number && $0.wireType == 2 }?.bytes
    }
}
