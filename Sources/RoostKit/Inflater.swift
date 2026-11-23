import Compression
import Foundation

/// Streaming zlib decoder for the single deflate stream that spans every ZRLE rectangle of a session.
final class Inflater {
    enum Failure: Error { case initFailed, decodeFailed }

    private var stream = compression_stream(
        dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil
    )
    private var started = false
    private var skippedHeader = false

    deinit {
        if started { compression_stream_destroy(&stream) }
    }

    func inflate(_ input: [UInt8]) throws -> [UInt8] {
        if !started {
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw Failure.initFailed
            }
            started = true
        }
        var source = input[...]
        if !skippedHeader {
            guard source.count >= 2 else { return [] }
            source = source.dropFirst(2)
            skippedHeader = true
        }

        var output: [UInt8] = []
        let chunkSize = 1 << 18
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        try Array(source).withUnsafeBufferPointer { src in
            stream.src_ptr = src.baseAddress ?? UnsafePointer(bitPattern: 1)!
            stream.src_size = src.count
            repeat {
                let produced: Int = try chunk.withUnsafeMutableBufferPointer { dst in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = chunkSize
                    let status = compression_stream_process(&stream, 0)
                    guard status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END else {
                        throw Failure.decodeFailed
                    }
                    return chunkSize - stream.dst_size
                }
                output.append(contentsOf: chunk[0..<produced])
                if produced == 0 && stream.src_size == 0 { break }
            } while true
        }
        return output
    }
}
