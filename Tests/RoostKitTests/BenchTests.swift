import CoreVideo
import Testing

@testable import RoostKit

@Suite struct BenchTests {
    enum Shade { case magenta, white, black, backdrop }

    func shades(counter: Int, clicks: Int, origin: (Int, Int), scale: Int, width: Int, height: Int) -> [Shade] {
        var out = [Shade](repeating: .backdrop, count: width * height)
        let bits =
            BenchPattern.bits(counter, count: 16) + BenchPattern.bits(clicks, count: 8)
            + [Bool](repeating: false, count: 8)
        let size = BenchPattern.size
        for y in 0..<Int(size.height) * scale {
            for x in 0..<Int(size.width) * scale {
                let px = origin.0 + x
                let py = origin.1 + y
                guard px < width, py < height else { continue }
                var shade = Shade.magenta
                let point = CGPoint(x: CGFloat(x) / CGFloat(scale), y: CGFloat(y) / CGFloat(scale))
                for index in 0..<32 {
                    let frame = BenchPattern.cellFrame(column: index % 8, row: index / 8)
                    if frame.contains(point) { shade = bits[index] ? .white : .black }
                }
                out[py * width + px] = shade
            }
        }
        return out
    }

    func update(_ shades: [Shade], width: Int, height: Int) -> FrameUpdate {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for (i, shade) in shades.enumerated() {
            let bgr: (UInt8, UInt8, UInt8) =
                switch shade {
                case .magenta: (255, 0, 255)
                case .white: (250, 250, 250)
                case .black: (5, 5, 5)
                case .backdrop: (200, 120, 30)
                }
            pixels[i * 4] = bgr.0
            pixels[i * 4 + 1] = bgr.1
            pixels[i * 4 + 2] = bgr.2
        }
        return FrameUpdate(
            width: width, height: height,
            rects: [DirtyRect(x: 0, y: 0, width: width, height: height, pixels: pixels)])
    }

    func tile(_ shades: [Shade], width: Int, rows: Range<Int>) throws -> RemoteDisplay.Tile {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, rows.count, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange, nil, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(pb, 0)).assumingMemoryBound(to: UInt8.self)
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(pb, 1)).assumingMemoryBound(to: UInt8.self)
        for (ly, y) in rows.enumerated() {
            for x in 0..<width {
                let ycc: (UInt8, UInt8, UInt8) =
                    switch shades[y * width + x] {
                    case .magenta: (73, 226, 244)
                    case .white: (250, 128, 128)
                    case .black: (6, 128, 128)
                    case .backdrop: (120, 90, 170)
                    }
                luma[ly * lumaRow + x] = ycc.0
                chroma[ly * chromaRow + x * 2] = ycc.1
                chroma[ly * chromaRow + x * 2 + 1] = ycc.2
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return RemoteDisplay.Tile(pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: pb), row: rows.lowerBound)
    }

    @Test func `Gray code round trips`() {
        for value in [0, 1, 2, 255, 1000, 65535] {
            #expect(BenchPattern.value(BenchPattern.bits(value, count: 16)) == value)
        }
    }

    @Test func `Finds and reads the pattern in VNC updates at Retina scale`() {
        let probe = PatternProbe()
        let (w, h) = (1200, 700)
        probe.observe(
            update(
                shades(counter: 4321, clicks: 7, origin: (130, 90), scale: 2, width: w, height: h), width: w, height: h)
        )
        probe.observe(
            update(
                shades(counter: 4322, clicks: 8, origin: (130, 90), scale: 2, width: w, height: h), width: w, height: h)
        )
        let snapshot = probe.snapshot()
        let box = try? #require(snapshot.box)
        #expect(abs((box?.minX ?? 0) - 130) <= 3)
        #expect(snapshot.counters.map(\.value) == [4321, 4322])
        #expect(snapshot.clicks.map(\.value) == [7, 8])
    }

    @Test func `Reads the pattern across stacked HP tiles`() throws {
        let probe = PatternProbe()
        let (w, h) = (960, 640)
        let frame = shades(counter: 99, clicks: 3, origin: (200, 150), scale: 1, width: w, height: h)
        let tiles = try [0..<160, 160..<320, 320..<480, 480..<640].map { try tile(frame, width: w, rows: $0) }
        probe.observe(tiles: tiles, canvasWidth: w, canvasHeight: h)
        let next = shades(counter: 100, clicks: 3, origin: (200, 150), scale: 1, width: w, height: h)
        probe.observe(tiles: [try tile(next, width: w, rows: 160..<320)], canvasWidth: w, canvasHeight: h)
        let snapshot = probe.snapshot()
        #expect(snapshot.box != nil)
        #expect(snapshot.counters.map(\.value) == [99, 100])
        #expect(snapshot.clicks.map(\.value) == [3])
    }

    @Test func `Finds the pattern when HP sends one band per update`() throws {
        let probe = PatternProbe()
        let (w, h) = (960, 640)
        let frame = shades(counter: 77, clicks: 5, origin: (200, 150), scale: 1, width: w, height: h)
        for rows in [0..<160, 160..<320, 320..<480, 480..<640] {
            probe.observe(tiles: [try tile(frame, width: w, rows: rows)], canvasWidth: w, canvasHeight: h)
        }
        let next = shades(counter: 78, clicks: 5, origin: (200, 150), scale: 1, width: w, height: h)
        probe.observe(tiles: [try tile(next, width: w, rows: 160..<320)], canvasWidth: w, canvasHeight: h)
        let snapshot = probe.snapshot()
        #expect(snapshot.box != nil)
        #expect(snapshot.counters.last?.value == 78)
    }

    @Test func `Rates count skipped frames`() throws {
        let marks = [0, 1, 2, 4, 5].enumerated().map {
            PatternProbe.Mark(value: $0.element, time: Double($0.offset) / 60, sequence: $0.offset)
        }
        let rate = try #require(BenchReport.rate(marks, from: 0, to: 1))
        #expect(rate.skippedFrames == 1)
        #expect(rate.distinctFrames == 5)
    }

    @Test func `A stall counts against the received rate`() throws {
        let marks = (0..<60).map { PatternProbe.Mark(value: $0, time: Double($0) / 60, sequence: $0) }
        let rate = try #require(BenchReport.rate(marks, from: 0, to: 10))
        #expect(rate.receivedFPS < 7)
        #expect(rate.arrivalFPS > 59)
    }

    @Test func `A counter misread does not inflate the source rate`() throws {
        let marks = [10, 11, 9, 12, 13].enumerated().map {
            PatternProbe.Mark(value: $0.element, time: Double($0.offset) / 60, sequence: $0.offset)
        }
        let rate = try #require(BenchReport.rate(marks, from: 0, to: 1))
        #expect(rate.misreads == 1)
        #expect(rate.sourceFPS < 61)
    }

    @Test func `A misread first mark does not poison the whole window`() throws {
        let marks = ([40000] + Array(100..<160)).enumerated().map {
            PatternProbe.Mark(value: $0.element, time: Double($0.offset) / 60, sequence: $0.offset)
        }
        let rate = try #require(BenchReport.rate(marks, from: 0, to: 2))
        #expect(rate.misreads == 2)
        #expect(rate.sourceFPS > 55)
    }

    @Test func `Decode to present pairs each frame with the first draw that included it`() throws {
        let decoded = [1, 2, 3].map { PatternProbe.Mark(value: $0, time: Double($0) * 0.016, sequence: $0) }
        let presented = [2, 3].map { PatternProbe.Mark(value: 0, time: Double($0) * 0.016 + 0.02, sequence: $0) }
        let gap = try #require(BenchReport.decodeToPresent(decoded, presented, from: 0, to: 1))
        #expect(gap.count == 3)
        #expect(abs(gap.p50 - 20) < 0.001)
        #expect(abs(gap.max - 36) < 0.001)
    }

    @Test func `The counter wraps at 16 bits`() throws {
        let marks = [65534, 65535, 0, 1].enumerated().map {
            PatternProbe.Mark(value: $0.element, time: Double($0.offset) / 60, sequence: $0.offset)
        }
        let rate = try #require(BenchReport.rate(marks, from: 0, to: 1))
        #expect(rate.misreads == 0)
        #expect(rate.skippedFrames == 0)
    }
}
