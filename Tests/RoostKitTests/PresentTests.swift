import CoreVideo
import Metal
import QuartzCore
import Testing

@testable import RoostKit

@MainActor
@Suite struct PresentTests {
    @Test func `Streams tiles and presents through a layer across resizes`() throws {
        let display = try RemoteDisplay()
        let layer = CAMetalLayer()
        display.attach(layer)
        layer.drawableSize = CGSize(width: 1320, height: 2868)
        let tiles = TileRenderTests()
        let a = CVReadOnlyPixelBuffer(
            unsafeBuffer: try tiles.ycbcrTile(width: 1920, height: 272, y: 128, cb: 128, cr: 128))
        let b = CVReadOnlyPixelBuffer(
            unsafeBuffer: try tiles.ycbcrTile(width: 1920, height: 272, y: 54, cb: 98, cr: 255))
        let placement = RemoteDisplay.Placement(
            screen: CGRect(x: 0, y: 0, width: 440, height: 248), cursor: CGRect(x: 20, y: 20, width: 16, height: 16))
        display.setCursor(
            RemoteCursor(width: 32, height: 32, pixels: [UInt8](repeating: 255, count: 32 * 32 * 4), hotspot: .zero))
        var presented = 0
        let clock = ContinuousClock()
        let start = clock.now
        for frame in 0..<240 {
            if frame == 80 { layer.drawableSize = CGSize(width: 2868, height: 1320) }
            if frame == 160 {
                display.apply(
                    FrameUpdate(
                        width: 64, height: 32,
                        rects: [
                            DirtyRect(
                                x: 0, y: 0, width: 64, height: 32, pixels: [UInt8](repeating: 200, count: 64 * 32 * 4))
                        ]))
            }
            let tile = frame.isMultiple(of: 2) ? a : b
            display.drawTiles(
                stride(from: 0, to: 1080, by: 272).map { RemoteDisplay.Tile(pixelBuffer: tile, row: $0) },
                canvasWidth: 1920, canvasHeight: 1080)
            guard let drawable = layer.nextDrawable() else { continue }
            display.draw(to: drawable, scale: 3) { _ in placement }
            presented += 1
        }
        let elapsed = clock.now - start
        print("presented \(presented) frames, \(elapsed / 240) per frame")
        #expect(presented == 240)
    }
}
