import Accelerate
import Foundation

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
        let x0 = max(0, x)
        let y0 = max(0, y)
        let x1 = min(width, x + w)
        let y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return nil }
        return (x0, y0, x1 - x0, y1 - y0)
    }

    private func withBuffer<R>(x: Int, y: Int, w: Int, h: Int, _ body: (inout vImage_Buffer) -> R) -> R {
        pixels.withUnsafeMutableBytes { raw in
            var buffer = vImage_Buffer(
                data: raw.baseAddress! + (y * width + x) * 4,
                height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: width * 4
            )
            return body(&buffer)
        }
    }

    func blit(_ bytes: [UInt8], x: Int, y: Int, w: Int, h: Int) {
        bytes.withUnsafeBytes { blit($0, x: x, y: y, w: w, h: h) }
    }

    func blit(_ bytes: UnsafeRawBufferPointer, x: Int, y: Int, w: Int, h: Int) {
        guard let (cx, cy, cw, ch) = clamp(x: x, y: y, w: w, h: h), cx == x, cy == y else { return }
        var source = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: bytes.baseAddress!),
            height: vImagePixelCount(ch), width: vImagePixelCount(cw), rowBytes: w * 4
        )
        withBuffer(x: cx, y: cy, w: cw, h: ch) { dest in
            _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
            _ = vImageOverwriteChannelsWithScalar_ARGB8888(255, &dest, &dest, 0x1, vImage_Flags(kvImageNoFlags))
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
            x >= 0, y >= 0, x + w <= width, y + h <= height
        else { return }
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
            var source = vImage_Buffer(
                data: raw.baseAddress! + (fromY * width + fromX) * 4, height: vImagePixelCount(h),
                width: vImagePixelCount(w), rowBytes: width * 4)
            var dest = vImage_Buffer(
                data: raw.baseAddress! + (y * width + x) * 4, height: vImagePixelCount(h), width: vImagePixelCount(w),
                rowBytes: width * 4)
            _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
        }
    }

    func region(x: Int, y: Int, w: Int, h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { dst in
            var dest = vImage_Buffer(
                data: dst.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            withBuffer(x: x, y: y, w: w, h: h) { source in
                _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
            }
        }
        return out
    }
}

enum ZRLE {
    enum Failure: Error {
        case truncated
        case badSubencoding(UInt8)
    }

    static func decode(_ data: [UInt8], into framebuffer: Framebuffer, x: Int, y: Int, w: Int, h: Int) throws {
        var reader = ByteCursor(data)
        var palette: [UInt32] = []
        try withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64 * 64) { tile in
            var tileY = y
            while tileY < y + h {
                let tileHeight = min(64, y + h - tileY)
                var tileX = x
                while tileX < x + w {
                    let tileWidth = min(64, x + w - tileX)
                    try decodeTile(&reader, framebuffer, tile, &palette, tileX, tileY, tileWidth, tileHeight)
                    tileX += 64
                }
                tileY += 64
            }
        }
    }

    private static func decodeTile(
        _ r: inout ByteCursor, _ fb: Framebuffer, _ tile: UnsafeMutableBufferPointer<UInt32>,
        _ palette: inout [UInt32], _ x: Int, _ y: Int, _ w: Int, _ h: Int
    ) throws {
        let sub = try r.byte()
        let count = w * h
        switch sub {
        case 0:
            try r.bytes(count * 3).withUnsafeBytes { src in
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: src.baseAddress!), height: vImagePixelCount(h),
                    width: vImagePixelCount(w), rowBytes: w * 3)
                var dest = vImage_Buffer(
                    data: tile.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                _ = vImageConvert_RGB888toRGBA8888(&source, nil, 255, &dest, false, vImage_Flags(kvImageNoFlags))
            }
        case 1:
            fb.fill(x: x, y: y, w: w, h: h, pixel: try r.cpixel())
            return
        case 2...16:
            try readPalette(&r, Int(sub), into: &palette)
            let bits = sub == 2 ? 1 : sub <= 4 ? 2 : 4
            let mask = (1 << bits) - 1
            let stride = (w * bits + 7) / 8
            try r.bytes(stride * h).withUnsafeBufferPointer { packed in
                try palette.withUnsafeBufferPointer { palette in
                    for row in 0..<h {
                        for col in 0..<w {
                            let bit = col * bits
                            let index = Int(packed[row * stride + bit >> 3]) >> (8 - bits - bit & 7) & mask
                            guard index < palette.count else { throw Failure.truncated }
                            tile[row * w + col] = palette[index]
                        }
                    }
                }
            }
        case 128:
            var i = 0
            while i < count {
                let pixel = try r.packedPixel()
                let end = min(count, i + (try r.runLength()))
                tile[i..<end].update(repeating: pixel)
                i = end
            }
        case 130...255:
            try readPalette(&r, Int(sub - 128), into: &palette)
            var i = 0
            while i < count {
                let value = try r.byte()
                let index = Int(value & 0x7F)
                guard index < palette.count else { throw Failure.truncated }
                if value & 0x80 == 0 {
                    tile[i] = palette[index]
                    i += 1
                } else {
                    let end = min(count, i + (try r.runLength()))
                    tile[i..<end].update(repeating: palette[index])
                    i = end
                }
            }
        default:
            throw Failure.badSubencoding(sub)
        }
        fb.blit(UnsafeRawBufferPointer(tile), x: x, y: y, w: w, h: h)
    }

    private static func readPalette(_ r: inout ByteCursor, _ count: Int, into palette: inout [UInt32]) throws {
        palette.removeAll(keepingCapacity: true)
        for _ in 0..<count { palette.append(try r.packedPixel()) }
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

    mutating func packedPixel() throws -> UInt32 {
        let (b, g, r) = try cpixel()
        return UInt32(littleEndian: UInt32(b) | UInt32(g) << 8 | UInt32(r) << 16 | 0xFF00_0000)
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
