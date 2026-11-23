import Compression
import Foundation

/// Failures raised by the zlib helpers.
public enum HPZlibError: Error, Equatable {
    case compressFailed
    case decodeFailed
}

/// RFC 1950 zlib compression and whole-buffer inflation built on the Compression framework's raw deflate.
public enum HPZlib {
    /// The Adler-32 checksum of `data`.
    public static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        var index = 0
        while index < data.count {
            let end = min(index + 5552, data.count)
            while index < end {
                a &+= UInt32(data[index])
                b &+= a
                index += 1
            }
            a %= 65521
            b %= 65521
        }
        return b << 16 | a
    }

    /// Wraps `data` in a zlib stream: 2-byte header, raw deflate, big-endian Adler-32.
    public static func compress(_ data: [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = [0x78, 0x9c]
        if data.isEmpty {
            output.append(contentsOf: [0x03, 0x00])
        } else {
            var capacity = data.count + data.count / 8 + 1024
            while true {
                var buffer = [UInt8](repeating: 0, count: capacity)
                let written = data.withUnsafeBufferPointer { source in
                    buffer.withUnsafeMutableBufferPointer { destination in
                        compression_encode_buffer(destination.baseAddress!, capacity, source.baseAddress!, data.count, nil, COMPRESSION_ZLIB)
                    }
                }
                if written > 0 {
                    output.append(contentsOf: buffer[0..<written])
                    break
                }
                guard capacity < data.count * 4 + 65536 else { throw HPZlibError.compressFailed }
                capacity *= 2
            }
        }
        HPWire.append32(&output, adler32(data))
        return output
    }

    /// Inflates a zlib stream that may be sync-flushed and may lack its end marker and trailer.
    public static func inflate(_ data: [UInt8]) throws -> [UInt8] {
        let inflater = HPInflater()
        return try inflater.inflate(data)
    }
}

/// Incremental zlib inflater that tolerates sync-flushed streams without an end marker.
public final class HPInflater {
    private var stream = compression_stream(
        dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil
    )
    private var started = false
    private var headerRemaining = 2
    private var finished = false

    public init() {}

    deinit {
        if started { compression_stream_destroy(&stream) }
    }

    /// Feeds more compressed bytes and returns the bytes that became available.
    public func inflate(_ input: [UInt8]) throws -> [UInt8] {
        if finished { return [] }
        var source = input[...]
        while headerRemaining > 0, !source.isEmpty {
            source = source.dropFirst()
            headerRemaining -= 1
        }
        if source.isEmpty { return [] }
        if !started {
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw HPZlibError.decodeFailed
            }
            started = true
        }
        var output: [UInt8] = []
        let chunkSize = 1 << 16
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        let bytes = Array(source)
        var failed = false
        var ended = false
        bytes.withUnsafeBufferPointer { src in
            stream.src_ptr = src.baseAddress!
            stream.src_size = src.count
            while true {
                let status = chunk.withUnsafeMutableBufferPointer { dst -> compression_status in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = chunkSize
                    return compression_stream_process(&stream, 0)
                }
                let produced = chunkSize - stream.dst_size
                output.append(contentsOf: chunk[0..<produced])
                if status == COMPRESSION_STATUS_ERROR {
                    failed = true
                    break
                }
                if status == COMPRESSION_STATUS_END {
                    ended = true
                    break
                }
                if stream.src_size == 0 && produced < chunkSize { break }
            }
            stream.src_size = 0
        }
        if ended { finished = true }
        if failed { throw HPZlibError.decodeFailed }
        return output
    }
}
