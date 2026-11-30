import CoreGraphics
import CoreVideo
import Metal
import Testing
@testable import RoostKit

@MainActor
@Suite struct RenderTests {
    func solid(_ w: Int, _ h: Int, bgr: (UInt8, UInt8, UInt8)) -> [UInt8] {
        var p = [UInt8](repeating: 255, count: w * h * 4)
        for i in stride(from: 0, to: p.count, by: 4) { p[i] = bgr.0; p[i + 1] = bgr.1; p[i + 2] = bgr.2 }
        return p
    }

    func renderPixels(_ display: RemoteDisplay, width: Int, height: Int, placement: RemoteDisplay.Placement) -> [UInt8] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = display.device.makeTexture(descriptor: d)!
        display.render(into: target, scale: 1, placement: placement)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&out, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
    }

    func px(_ p: [UInt8], _ w: Int, _ x: Int, _ y: Int) -> [UInt8] { Array(p[((y * w + x) * 4)..<((y * w + x) * 4 + 3)]) }

    @Test func `Draws screen`() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        let out = renderPixels(display, width: 128, height: 64, placement: .init(screen: CGRect(x: 0, y: 0, width: 128, height: 64), cursor: nil, nearest: true))
        #expect(px(out, 128, 64, 32) == [0, 200, 0])
    }

    @Test func `Draws screen and cursor`() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.setCursor(RemoteCursor(width: 8, height: 8, pixels: solid(8, 8, bgr: (0, 0, 255)), hotspot: .zero))
        let out = renderPixels(display, width: 128, height: 64, placement: .init(screen: CGRect(x: 0, y: 0, width: 128, height: 64), cursor: CGRect(x: 10, y: 10, width: 8, height: 8), nearest: true))
        #expect(px(out, 128, 64, 32) == [0, 200, 0])
        #expect(px(out, 128, 12, 12) == [0, 0, 255])
    }

    @Test func `Dirty rect updates only its region`() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 8, height: 8, pixels: solid(8, 8, bgr: (255, 0, 0)))]))
        let out = renderPixels(display, width: 64, height: 32, placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 32), cursor: nil, nearest: true))
        #expect(px(out, 64, 2, 2) == [255, 0, 0])
        #expect(px(out, 64, 40, 20) == [0, 200, 0])
    }

    @Test func `Large screen like the Mac Studio`() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 4096, height: 2304, rects: [DirtyRect(x: 0, y: 0, width: 4096, height: 2304, pixels: solid(4096, 2304, bgr: (10, 20, 200)))]))
        display.setCursor(RemoteCursor(width: 32, height: 32, pixels: solid(32, 32, bgr: (0, 0, 255)), hotspot: .zero))
        let out = renderPixels(display, width: 867, height: 553, placement: .init(screen: CGRect(x: 0, y: 32, width: 867, height: 488), cursor: CGRect(x: 800, y: 200, width: 16, height: 16), nearest: false))
        #expect(px(out, 867, 400, 300) == [10, 20, 200])
    }
}

@MainActor
@Suite struct TileRenderTests {
    func ycbcrTile(width: Int, height: Int, y: UInt8, cb: UInt8, cr: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &buffer)
        let pb = buffer!
        CVPixelBufferLockBaseAddress(pb, [])
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let luma = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            for col in 0..<width {
                luma[row * lumaRow + col] = y
                chroma[row * chromaRow + col * 2] = cb
                chroma[row * chromaRow + col * 2 + 1] = cr
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    @Test func `Tiles stack and convert BT.709 full range`() throws {
        let display = try RemoteDisplay()
        display.drawTile(ycbcrTile(width: 64, height: 40, y: 128, cb: 128, cr: 128), row: 0, canvasWidth: 64, canvasHeight: 64)
        display.drawTile(ycbcrTile(width: 64, height: 40, y: 54, cb: 98, cr: 255), row: 32, canvasWidth: 64, canvasHeight: 64)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = display.device.makeTexture(descriptor: d)!
        display.render(into: target, scale: 1, placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 64), cursor: nil, nearest: true))
        var out = [UInt8](repeating: 0, count: 64 * 64 * 4)
        target.getBytes(&out, bytesPerRow: 256, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
        func px(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(out[(y * 64 + x) * 4 + $0]) } }
        #expect(px(10, 10).allSatisfy { abs($0 - 128) <= 2 })
        #expect(px(10, 31).allSatisfy { abs($0 - 128) <= 2 })
        let red = px(10, 50)
        #expect(red[0] <= 4 && red[1] <= 4 && red[2] >= 250, "\(red)")
    }
}
