import CoreGraphics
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

    /// Copies `bytes` (rows of `w` 4-byte pixels) into the rectangle.
    func blit(_ bytes: [UInt8], x: Int, y: Int, w: Int, h: Int) {
        let rowBytes = w * 4
        bytes.withUnsafeBufferPointer { src in
            pixels.withUnsafeMutableBufferPointer { dst in
                for row in 0..<h where y + row < height {
                    let visible = min(w, width - x) * 4
                    guard visible > 0 else { continue }
                    let from = src.baseAddress! + row * rowBytes
                    let to = dst.baseAddress! + ((y + row) * width + x) * 4
                    to.update(from: from, count: visible)
                    var alpha = 3
                    while alpha < visible {
                        to[alpha] = 255
                        alpha += 4
                    }
                }
            }
        }
    }

    func fill(x: Int, y: Int, w: Int, h: Int, pixel: (UInt8, UInt8, UInt8)) {
        guard let (x, y, w, h) = clamp(x: x, y: y, w: w, h: h) else { return }
        pixels.withUnsafeMutableBufferPointer { dst in
            for row in y..<(y + h) {
                var offset = (row * width + x) * 4
                for _ in 0..<w {
                    dst[offset] = pixel.0
                    dst[offset + 1] = pixel.1
                    dst[offset + 2] = pixel.2
                    dst[offset + 3] = 255
                    offset += 4
                }
            }
        }
    }

    func copyRect(fromX: Int, fromY: Int, x: Int, y: Int, w: Int, h: Int) {
        guard fromX >= 0, fromY >= 0, fromX + w <= width, fromY + h <= height,
              x >= 0, y >= 0, x + w <= width, y + h <= height else { return }
        let rows = Array(0..<h)
        let ordered = fromY < y ? rows.reversed() : rows
        pixels.withUnsafeMutableBufferPointer { buffer in
            for row in ordered {
                let from = buffer.baseAddress! + ((fromY + row) * width + fromX) * 4
                let to = buffer.baseAddress! + ((y + row) * width + x) * 4
                to.update(from: from, count: w * 4)
            }
        }
    }

    func makeImage() -> CGImage? {
        guard width > 0, height > 0,
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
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
            for i in 0..<(w * h) { put(i, try r.cpixel()) }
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

    mutating func runLength() throws -> Int {
        var total = 1
        while true {
            let b = try byte()
            total += Int(b)
            if b != 255 { return total }
        }
    }
}
