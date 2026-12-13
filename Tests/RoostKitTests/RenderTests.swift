import CoreGraphics
import CoreVideo
import Metal
import Synchronization
import Testing

@testable import RoostKit

@MainActor
@Suite struct RenderTests {
    func solid(_ w: Int, _ h: Int, bgr: (UInt8, UInt8, UInt8)) -> [UInt8] {
        var p = [UInt8](repeating: 255, count: w * h * 4)
        for i in stride(from: 0, to: p.count, by: 4) {
            p[i] = bgr.0
            p[i + 1] = bgr.1
            p[i + 2] = bgr.2
        }
        return p
    }

    func renderPixels(_ display: RemoteDisplay, width: Int, height: Int, placement: RemoteDisplay.Placement) throws
        -> [UInt8]
    {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = try #require(display.device.makeTexture(descriptor: d))
        display.render(into: target, scale: 1, placement: placement)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&out, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
    }

    func px(_ p: [UInt8], _ w: Int, _ x: Int, _ y: Int) -> [UInt8] {
        Array(p[((y * w + x) * 4)..<((y * w + x) * 4 + 3)])
    }

    @Test func `Draws screen`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(
                width: 64, height: 32,
                rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        let out = try renderPixels(
            display, width: 128, height: 64,
            placement: .init(screen: CGRect(x: 0, y: 0, width: 128, height: 64), cursor: nil))
        #expect(px(out, 128, 64, 32) == [0, 200, 0])
    }

    @Test func `Draws screen and cursor`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(
                width: 64, height: 32,
                rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.setCursor(RemoteCursor(width: 8, height: 8, pixels: solid(8, 8, bgr: (0, 0, 255)), hotspot: .zero))
        let out = try renderPixels(
            display, width: 128, height: 64,
            placement: .init(
                screen: CGRect(x: 0, y: 0, width: 128, height: 64), cursor: CGRect(x: 10, y: 10, width: 8, height: 8)))
        #expect(px(out, 128, 64, 32) == [0, 200, 0])
        #expect(px(out, 128, 12, 12) == [0, 0, 255])
    }

    @Test func `Dirty rect updates only its region`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(
                width: 64, height: 32,
                rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.apply(
            FrameUpdate(
                width: 64, height: 32,
                rects: [DirtyRect(x: 0, y: 0, width: 8, height: 8, pixels: solid(8, 8, bgr: (255, 0, 0)))]))
        let out = try renderPixels(
            display, width: 64, height: 32,
            placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 32), cursor: nil))
        #expect(px(out, 64, 2, 2) == [255, 0, 0])
        #expect(px(out, 64, 40, 20) == [0, 200, 0])
    }

    func checker(_ w: Int, _ h: Int) -> [UInt8] {
        var p = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w where (x + y).isMultiple(of: 2) {
                let i = (y * w + x) * 4
                p[i] = 0
                p[i + 1] = 0
                p[i + 2] = 0
            }
        }
        return p
    }

    @Test func `Magnified pixels stay crisp squares`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(width: 8, height: 8, rects: [DirtyRect(x: 0, y: 0, width: 8, height: 8, pixels: checker(8, 8))])
        )
        let out = try renderPixels(
            display, width: 64, height: 64,
            placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 64), cursor: nil))
        for (x, y) in [(1, 1), (6, 6), (4, 4), (12, 4), (20, 4), (9, 1), (14, 6)] {
            let value = px(out, 64, x, y)[0]
            let expected: UInt8 = ((x / 8) + (y / 8)).isMultiple(of: 2) ? 0 : 255
            #expect(value == expected, "(\(x), \(y)) is \(value)")
        }
    }

    @Test func `Shrunk detail averages instead of aliasing`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(
                width: 256, height: 256,
                rects: [DirtyRect(x: 0, y: 0, width: 256, height: 256, pixels: checker(256, 256))]))
        let out = try renderPixels(
            display, width: 64, height: 64,
            placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 64), cursor: nil))
        for y in stride(from: 4, to: 60, by: 7) {
            for x in stride(from: 4, to: 60, by: 7) {
                let value = Int(px(out, 64, x, y)[0])
                #expect(abs(value - 128) <= 8, "(\(x), \(y)) is \(value)")
            }
        }
    }

    @Test func `Producers on other threads while frames render`() async throws {
        let display = try RemoteDisplay()
        let wakes = Mutex(0)
        let owner = NSObject()
        display.onChange(owner: owner) { wakes.withLock { $0 += 1 } }
        display.apply(
            FrameUpdate(
                width: 256, height: 128,
                rects: [DirtyRect(x: 0, y: 0, width: 256, height: 128, pixels: solid(256, 128, bgr: (0, 200, 0)))]))
        let tile = CVReadOnlyPixelBuffer(
            unsafeBuffer: try TileRenderTests().ycbcrTile(width: 256, height: 32, y: 128, cb: 128, cr: 128))
        await withDiscardingTaskGroup { group in
            group.addTask {
                for i in 0..<200 {
                    display.drawTiles(
                        [RemoteDisplay.Tile(pixelBuffer: tile, row: (i % 4) * 32)], canvasWidth: 256, canvasHeight: 128)
                }
            }
            group.addTask {
                for i in 0..<200 {
                    let shade = UInt8(i % 256)
                    display.apply(
                        FrameUpdate(
                            width: 256, height: 128,
                            rects: [
                                DirtyRect(
                                    x: 0, y: 0, width: 16, height: 16,
                                    pixels: [UInt8](repeating: shade, count: 16 * 16 * 4))
                            ]))
                    if i.isMultiple(of: 20) {
                        display.setCursor(
                            RemoteCursor(
                                width: 4, height: 4, pixels: [UInt8](repeating: shade, count: 64), hotspot: .zero))
                    }
                }
            }
            for _ in 0..<100 {
                _ = try? renderPixels(
                    display, width: 64, height: 32,
                    placement: .init(
                        screen: CGRect(x: 0, y: 0, width: 64, height: 32),
                        cursor: CGRect(x: 1, y: 1, width: 4, height: 4)))
            }
        }
        #expect(wakes.withLock { $0 } > 400)
    }

    @Test(arguments: 0..<3) func `Producer flushes and frames keep batches in order`(round: Int) async throws {
        let display = try RemoteDisplay()
        let width = 4096
        let height = 2304
        let colours = [solid(width, height, bgr: (200, 0, 0)), solid(width, height, bgr: (0, 0, 200))]
        await withDiscardingTaskGroup { group in
            group.addTask {
                for i in 0..<24 {
                    display.apply(
                        FrameUpdate(
                            width: width, height: height,
                            rects: [DirtyRect(x: 0, y: 0, width: width, height: height, pixels: colours[i % 2])]))
                }
            }
            for _ in 0..<24 {
                _ = try? renderPixels(
                    display, width: 32, height: 18,
                    placement: .init(screen: CGRect(x: 0, y: 0, width: 32, height: 18), cursor: nil))
            }
        }
        let out = try renderPixels(
            display, width: 32, height: 18,
            placement: .init(screen: CGRect(x: 0, y: 0, width: 32, height: 18), cursor: nil))
        #expect(px(out, 32, 16, 9) == [0, 0, 200])
    }

    @Test func `Wake handler stays constant cost over many changes`() async throws {
        let display = try RemoteDisplay()
        let owner = NSObject()
        let wakes = Mutex(0)
        display.onChange(owner: owner) { wakes.withLock { $0 += 1 } }
        await Task.detached {
            for _ in 0..<100_000 { display.setCursor(nil) }
        }.value
        #expect(wakes.withLock { $0 } == 100_000)
    }

    @Test func `Large screen like the Mac Studio`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(
                width: 4096, height: 2304,
                rects: [DirtyRect(x: 0, y: 0, width: 4096, height: 2304, pixels: solid(4096, 2304, bgr: (10, 20, 200)))]
            ))
        display.setCursor(RemoteCursor(width: 32, height: 32, pixels: solid(32, 32, bgr: (0, 0, 255)), hotspot: .zero))
        let out = try renderPixels(
            display, width: 867, height: 553,
            placement: .init(
                screen: CGRect(x: 0, y: 32, width: 867, height: 488),
                cursor: CGRect(x: 800, y: 200, width: 16, height: 16)))
        #expect(px(out, 867, 400, 300) == [10, 20, 200])
    }

    @Test func `Suspended display sends no GPU work until resumed`() throws {
        let display = try RemoteDisplay()
        display.suspend()
        display.apply(
            FrameUpdate(
                width: 64, height: 32,
                rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        let placement = RemoteDisplay.Placement(screen: CGRect(x: 0, y: 0, width: 64, height: 32), cursor: nil)
        let parked = try renderPixels(display, width: 64, height: 32, placement: placement)
        #expect(px(parked, 64, 32, 16) == [0, 0, 0])
        #expect(display.resume() == false)
        let out = try renderPixels(display, width: 64, height: 32, placement: placement)
        #expect(px(out, 64, 32, 16) == [0, 200, 0])
    }

    @Test func `Overflow while suspended is dropped and reported on resume`() throws {
        let display = try RemoteDisplay()
        display.suspend()
        display.apply(
            FrameUpdate(
                width: 4096, height: 4096,
                rects: [DirtyRect(x: 0, y: 0, width: 4096, height: 4096, pixels: solid(4096, 4096, bgr: (1, 2, 3)))]))
        #expect(display.resume() == true)
        #expect(display.resume() == false)
    }

    @Test func `Waiting for an idle display is bounded`() throws {
        let display = try RemoteDisplay()
        display.apply(
            FrameUpdate(
                width: 64, height: 32,
                rects: [DirtyRect(x: 0, y: 0, width: 64, height: 32, pixels: solid(64, 32, bgr: (0, 200, 0)))]))
        display.flush()
        let start = ContinuousClock.now
        #expect(display.waitUntilIdle())
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

@MainActor
@Suite struct TileRenderTests {
    nonisolated func ycbcrTile(width: Int, height: Int, y: UInt8, cb: UInt8, cr: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(pb, 0)).assumingMemoryBound(to: UInt8.self)
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(pb, 1)).assumingMemoryBound(to: UInt8.self)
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
        display.drawTiles(
            [
                RemoteDisplay.Tile(
                    pixelBuffer: CVReadOnlyPixelBuffer(
                        unsafeBuffer: try ycbcrTile(width: 64, height: 40, y: 128, cb: 128, cr: 128)), row: 0),
                RemoteDisplay.Tile(
                    pixelBuffer: CVReadOnlyPixelBuffer(
                        unsafeBuffer: try ycbcrTile(width: 64, height: 40, y: 54, cb: 98, cr: 255)), row: 32),
            ], canvasWidth: 64, canvasHeight: 64)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = try #require(display.device.makeTexture(descriptor: d))
        display.render(
            into: target, scale: 1, placement: .init(screen: CGRect(x: 0, y: 0, width: 64, height: 64), cursor: nil))
        var out = [UInt8](repeating: 0, count: 64 * 64 * 4)
        target.getBytes(&out, bytesPerRow: 256, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
        func px(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(out[(y * 64 + x) * 4 + $0]) } }
        #expect(px(10, 10).allSatisfy { abs($0 - 128) <= 2 })
        #expect(px(10, 31).allSatisfy { abs($0 - 128) <= 2 })
        let red = px(10, 50)
        #expect(red[0] <= 4 && red[1] <= 4 && red[2] >= 250, "\(red)")
    }
}
