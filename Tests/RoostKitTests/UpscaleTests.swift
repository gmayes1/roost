import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Metal
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import RoostKit

@MainActor
@Suite struct UpscaleTests {
    static let points = CGSize(width: 480, height: 320)
    static let displayScale = 3.0

    func desktop(scale: Double) throws -> [UInt8] {
        let width = Int(Self.points.width * scale)
        let height = Int(Self.points.height * scale)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(
                CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(origin: .zero, size: Self.points))
            context.setFillColor(gray: 0.12, alpha: 1)
            context.fill(CGRect(x: 240, y: 0, width: 240, height: 320))
            for (column, ink) in [(8.0, 0.0), (248.0, 0.95)] {
                var y = 300.0
                for size in [9.0, 11, 13, 13, 15, 17, 22, 28] {
                    let font = CTFontCreateUIFontForLanguage(.system, size, nil)!
                    let text = NSAttributedString(
                        string: "let frame = decoder.submit(batch) // 0123",
                        attributes: [
                            NSAttributedString.Key(kCTFontAttributeName as String): font,
                            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                                gray: ink, alpha: 1),
                        ])
                    context.saveGState()
                    context.clip(to: CGRect(x: column, y: 0, width: 224, height: 320))
                    context.textPosition = CGPoint(x: column, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(text), context)
                    context.restoreGState()
                    y -= size * 1.9
                }
            }
        }
        return pixels
    }

    func target(_ display: RemoteDisplay) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(Self.points.width * Self.displayScale),
            height: Int(Self.points.height * Self.displayScale), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        return try #require(display.device.makeTexture(descriptor: descriptor))
    }

    func read(_ texture: MTLTexture) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(
            &out, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height),
            mipmapLevel: 0)
        return out
    }

    func update(_ pixels: [UInt8], scale: Double) -> FrameUpdate {
        let width = Int(Self.points.width * scale)
        let height = Int(Self.points.height * scale)
        return FrameUpdate(
            width: width, height: height, rects: [DirtyRect(x: 0, y: 0, width: width, height: height, pixels: pixels)])
    }

    func psnr(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var sum = 0.0
        for i in a.indices where i % 4 != 3 {
            let d = Double(a[i]) - Double(b[i])
            sum += d * d
        }
        return 10 * log10(255 * 255 / max(sum / Double(a.count / 4 * 3), 1e-9))
    }

    func save(_ pixels: [UInt8], _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["ROOST_UPSCALE_OUTPUT"] else { return }
        let width = Int(Self.points.width * Self.displayScale)
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(
            CGImage(
                width: width, height: pixels.count / width / 4, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = URL(filePath: folder).appending(path: "\(name).png")
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test(arguments: [2.0, 1.5, 1.0]) func `Sharpened text is closer to native`(scale: Double) throws {
        let truth = try desktop(scale: Self.displayScale)
        let source = update(try desktop(scale: scale), scale: scale)
        let placement = RemoteDisplay.Placement(screen: CGRect(origin: .zero, size: Self.points), cursor: nil)
        var scores: [Bool: Double] = [:]
        for sharpens in [false, true] {
            let display = try RemoteDisplay()
            display.sharpensUpscaling = sharpens
            display.apply(source)
            let texture = try target(display)
            for _ in 0..<2 { display.render(into: texture, scale: Self.displayScale, placement: placement) }
            #expect(display.isSharpening == sharpens)
            let out = read(texture)
            scores[sharpens] = psnr(out, truth)
            try save(out, "\(scale)-\(sharpens ? "metalfx" : "current")")
        }
        try save(truth, "native")
        let plain = try #require(scores[false])
        let sharp = try #require(scores[true])
        print("upscale from \(scale)x: current \(plain) dB, MetalFX \(sharp) dB")
        #expect(sharp > plain)
    }

    @Test func `New pixels reach a sharpened picture`() throws {
        let display = try RemoteDisplay()
        let texture = try target(display)
        let placement = RemoteDisplay.Placement(screen: CGRect(origin: .zero, size: Self.points), cursor: nil)
        let count = Int(Self.points.width * Self.points.height) * 4
        for value: UInt8 in [40, 40, 200, 90] {
            display.apply(update([UInt8](repeating: value, count: count), scale: 1))
            display.render(into: texture, scale: Self.displayScale, placement: placement)
            #expect(abs(Int(read(texture)[count / 2]) - Int(value)) <= 1)
        }
        #expect(display.isSharpening)
    }

    @Test func `A resized or zoomed picture falls back until it settles`() throws {
        let display = try RemoteDisplay()
        let texture = try target(display)
        display.apply(update(try desktop(scale: 2), scale: 2))
        var sharpened: [Bool] = []
        for zoom in [1.0, 1.0, 1.1, 1.2, 1.2, 4, 4, 0.5, 0.5] {
            let size = CGSize(width: Self.points.width * zoom, height: Self.points.height * zoom)
            display.render(
                into: texture, scale: Self.displayScale,
                placement: .init(screen: CGRect(origin: .zero, size: size), cursor: nil))
            sharpened.append(display.isSharpening)
        }
        #expect(sharpened == [false, true, false, false, true, false, false, false, false])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ROOST_UPSCALE_OUTPUT"] != nil), arguments: [false, true])
    func `GPU time at the Duo's size`(sharpens: Bool) throws {
        let display = try RemoteDisplay()
        display.sharpensUpscaling = sharpens
        let times = Mutex<[Double]>([])
        display.onGPUTime { time in times.withLock { $0.append(time) } }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 2853, height: 2007, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .private
        let texture = try #require(display.device.makeTexture(descriptor: descriptor))
        let pixels = [UInt8](repeating: 128, count: 1902 * 1338 * 4)
        var wall: [Duration] = []
        for _ in 0..<60 {
            display.apply(
                FrameUpdate(
                    width: 1902, height: 1338, rects: [DirtyRect(x: 0, y: 0, width: 1902, height: 1338, pixels: pixels)]
                ))
            wall.append(
                ContinuousClock().measure {
                    display.render(
                        into: texture, scale: 3,
                        placement: .init(screen: CGRect(x: 0, y: 0, width: 951, height: 669), cursor: nil))
                })
        }
        Thread.sleep(forTimeInterval: 0.2)
        let sorted = times.withLock { $0.sorted() }
        try #require(!sorted.isEmpty)
        print(
            "sharpens \(sharpens): GPU median \(sorted[sorted.count / 2] * 1000) ms, first frames \(wall.prefix(4)), median wall \(wall.sorted()[30])"
        )
    }
}
