import Accelerate
import Foundation

/// BGRA (32-bit little-endian, red shift 16) framebuffer that mirrors the remote screen.
final class Framebuffer {
    private(set) var width: Int
    private(set) var height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    func resize(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    func clamp(x: Int, y: Int, w: Int, h: Int) -> (Int, Int, Int, Int)? {
        let x0 = max(0, x), y0 = max(0, y)
        let x1 = min(width, x + w), y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return nil }
        return (x0, y0, x1 - x0, y1 - y0)
    }

    /// Runs `body` with a vImage view of the rectangle (already clamped) inside the framebuffer.
    private func withBuffer<R>(x: Int, y: Int, w: Int, h: Int, _ body: (inout vImage_Buffer) -> R) -> R {
        pixels.withUnsafeMutableBytes { raw in
            var buffer = vImage_Buffer(
                data: raw.baseAddress! + (y * width + x) * 4,
                height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: width * 4
            )
            return body(&buffer)
        }
    }

    /// Copies `bytes` (rows of `w` 4-byte pixels) into the rectangle and makes it opaque.
    func blit(_ bytes: [UInt8], x: Int, y: Int, w: Int, h: Int) {
        guard let (cx, cy, cw, ch) = clamp(x: x, y: y, w: w, h: h), cx == x, cy == y else { return }
        bytes.withUnsafeBytes { src in
            var source = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: src.baseAddress!),
                height: vImagePixelCount(ch), width: vImagePixelCount(cw), rowBytes: w * 4
            )
            withBuffer(x: cx, y: cy, w: cw, h: ch) { dest in
                _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
                _ = vImageOverwriteChannelsWithScalar_ARGB8888(255, &dest, &dest, 0x1, vImage_Flags(kvImageNoFlags))
            }
        }
    }

    func fill(x: Int, y: Int, w: Int, h: Int, pixel: (UInt8, UInt8, UInt8)) {
        guard let (x, y, w, h) = clamp(x: x, y: y, w: w, h: h) else { return }
        let color: [UInt8] = [pixel.0, pixel.1, pixel.2, 255]
        withBuffer(x: x, y: y, w: w, h: h) { dest in
            _ = vImageBufferFill_ARGB8888(&dest, color, vImage_Flags(kvImageNoFlags))
        }
    }

    func copyRect(fromX: Int, fromY: Int, x: Int, y: Int, w: Int, h: Int) {
        guard fromX >= 0, fromY >= 0, fromX + w <= width, fromY + h <= height,
              x >= 0, y >= 0, x + w <= width, y + h <= height else { return }
        let overlaps = abs(fromX - x) < w && abs(fromY - y) < h
        guard !overlaps else {
            let rows = Array(0..<h)
            let ordered = fromY < y ? rows.reversed() : rows
            pixels.withUnsafeMutableBytes { buffer in
                for row in ordered {
                    let from = buffer.baseAddress! + ((fromY + row) * width + fromX) * 4
                    let to = buffer.baseAddress! + ((y + row) * width + x) * 4
                    to.copyMemory(from: from, byteCount: w * 4)
                }
            }
            return
        }
        pixels.withUnsafeMutableBytes { raw in
            var source = vImage_Buffer(data: raw.baseAddress! + (fromY * width + fromX) * 4, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: width * 4)
            var dest = vImage_Buffer(data: raw.baseAddress! + (y * width + x) * 4, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: width * 4)
            _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
        }
    }

    func region(x: Int, y: Int, w: Int, h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { dst in
            var dest = vImage_Buffer(data: dst.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            withBuffer(x: x, y: y, w: w, h: h) { source in
                _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
            }
        }
        return out
    }
}

/// Decodes ZRLE tile data (already inflated) into the framebuffer. CPIXELs are 3 bytes: B, G, R.
enum ZRLE {
    enum Failure: Error { case truncated, badSubencoding(UInt8) }

    static func decode(_ data: [UInt8], into framebuffer: Framebuffer, x: Int, y: Int, w: Int, h: Int) throws {
        var reader = ByteCursor(data)
        var tileY = y
        while tileY < y + h {
            let tileHeight = min(64, y + h - tileY)
            var tileX = x
            while tileX < x + w {
                let tileWidth = min(64, x + w - tileX)
                try decodeTile(&reader, framebuffer, tileX, tileY, tileWidth, tileHeight)
                tileX += 64
            }
            tileY += 64
        }
    }

    private static func decodeTile(_ r: inout ByteCursor, _ fb: Framebuffer, _ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        let sub = try r.byte()
        var tile = [UInt8](repeating: 255, count: w * h * 4)

        func put(_ index: Int, _ p: (UInt8, UInt8, UInt8)) {
            tile[index * 4] = p.0
            tile[index * 4 + 1] = p.1
            tile[index * 4 + 2] = p.2
        }

        switch sub {
        case 0:
            let packed = try r.bytes(w * h * 3)
            packed.withUnsafeBytes { src in
                tile.withUnsafeMutableBytes { dst in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.baseAddress!), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 3)
                    var dest = vImage_Buffer(data: dst.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                    _ = vImageConvert_RGB888toRGBA8888(&source, nil, 255, &dest, false, vImage_Flags(kvImageNoFlags))
                }
            }
        case 1:
            fb.fill(x: x, y: y, w: w, h: h, pixel: try r.cpixel())
            return
        case 2...16:
            let palette = try (0..<Int(sub)).map { _ in try r.cpixel() }
            let bits = sub == 2 ? 1 : sub <= 4 ? 2 : 4
            let mask = (1 << bits) - 1
            for row in 0..<h {
                var shift = 8
                var current = 0
                for col in 0..<w {
                    if shift == 8 || shift - bits < 0 {
                        current = Int(try r.byte())
                        shift = 8
                    }
                    shift -= bits
                    let index = (current >> shift) & mask
                    guard index < palette.count else { throw Failure.truncated }
                    put(row * w + col, palette[index])
                }
            }
        case 128:
            var i = 0
            while i < w * h {
                let p = try r.cpixel()
                let run = try r.runLength()
                for _ in 0..<run where i < w * h { put(i, p); i += 1 }
            }
        case 130...255:
            let palette = try (0..<Int(sub - 128)).map { _ in try r.cpixel() }
            var i = 0
            while i < w * h {
                let value = try r.byte()
                let index = Int(value & 0x7F)
                guard index < palette.count else { throw Failure.truncated }
                let run = value & 0x80 != 0 ? try r.runLength() : 1
                for _ in 0..<run where i < w * h { put(i, palette[index]); i += 1 }
            }
        default:
            throw Failure.badSubencoding(sub)
        }
        fb.blit(tile, x: x, y: y, w: w, h: h)
    }
}

struct ByteCursor {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func byte() throws -> UInt8 {
        guard offset < bytes.count else { throw ZRLE.Failure.truncated }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func cpixel() throws -> (UInt8, UInt8, UInt8) {
        guard offset + 3 <= bytes.count else { throw ZRLE.Failure.truncated }
        defer { offset += 3 }
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2])
    }

    mutating func bytes(_ count: Int) throws -> ArraySlice<UInt8> {
        guard offset + count <= bytes.count else { throw ZRLE.Failure.truncated }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    mutating func runLength() throws -> Int {
        var total = 1
        while true {
            let b = try byte()
            total += Int(b)
            if b != 255 { return total }
        }
    }
}
