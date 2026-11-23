import CoreGraphics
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

    @Test func drawsScreen() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        let out = renderPixels(display, width: 128, height: 64, placement: .init(screen: CGRect(x: 0, y: 0, width: 128, height: 64), cursor: nil, nearest: true))
        #expect(px(out, 128, 64, 32) == [0, 200, 0])
    }

    @Test func drawsScreenAndCursor() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.setCursor(RemoteCursor(width: 8, height: 8, pixels: solid(8, 8, bgr: (0, 0, 255)), hotspot: .zero))
        let out = renderPixels(display, width: 128, height: 64, placement: .init(screen: CGRect(x: 0, y: 0, width: 128, height: 64), cursor: CGRect(x: 10, y: 10, width: 8, height: 8), nearest: true))
        #expect(px(out, 128, 64, 32) == [0, 200, 0])
        #expect(px(out, 128, 12, 12) == [0, 0, 255])
    }

    @Test func dirtyRectUpdatesOnlyItsRegion() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.apply(FrameUpdate(width: 64, height: 32, rects: [DirtyRect(x: 0, y: 0, width: 8, height: 8, pixels: solid(8, 8, bgr: (255, 0, 0)))]))
        let out = renderPixels(display, width: 64, height: 32, placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 32), cursor: nil, nearest: true))
        #expect(px(out, 64, 2, 2) == [255, 0, 0])
        #expect(px(out, 64, 40, 20) == [0, 200, 0])
    }

    @Test func largeScreenLikeTheMacStudio() throws {
        let display = try RemoteDisplay()
        display.apply(FrameUpdate(width: 4096, height: 2304, rects: [DirtyRect(x: 0, y: 0, width: 4096, height: 2304, pixels: solid(4096, 2304, bgr: (10, 20, 200)))]))
        display.setCursor(RemoteCursor(width: 32, height: 32, pixels: solid(32, 32, bgr: (0, 0, 255)), hotspot: .zero))
        let out = renderPixels(display, width: 867, height: 553, placement: .init(screen: CGRect(x: 0, y: 32, width: 867, height: 488), cursor: CGRect(x: 800, y: 200, width: 16, height: 16), nearest: false))
        #expect(px(out, 867, 400, 300) == [10, 20, 200])
    }
}
