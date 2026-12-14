import CoreGraphics
import CoreVideo
import QuartzCore
import Synchronization

public final class PatternProbe: Sendable {
    public struct Mark: Sendable, Codable, Equatable {
        public var value: Int
        public var time: Double
        public var sequence: Int
    }

    public struct Snapshot: Sendable {
        public var box: CGRect?
        public var canvas: CGSize
        public var counters: [Mark]
        public var clicks: [Mark]
        public var presented: [Mark]
        public var sequence: Int
    }

    enum Pixel: Int { case magenta, dark, light, other }

    typealias Bounds = (minX: Int, minY: Int, maxX: Int, maxY: Int)

    struct Band {
        var bounds: Bounds
        var hits: Int
    }

    struct State {
        var canvas = (width: 0, height: 0)
        var box: CGRect?
        var cells = [Bool?](repeating: nil, count: BenchPattern.columns * 3)
        var cellTimes = [Double](repeating: 0, count: BenchPattern.columns * 3)
        var cellRejects = [Int](repeating: 0, count: BenchPattern.columns * 3)
        var latestTiles: [Int: RemoteDisplay.Tile] = [:]
        var leads: [Double] = []
        var lates: [Double] = []
        var counters: [Mark] = []
        var clicks: [Mark] = []
        var presented: [Mark] = []
        var sequence = 0
        var misses = 0
        var updates = 0
        var tally = [0, 0, 0, 0]
        var bands: [Int: Band] = [:]
        var format = ""

        mutating func reset(width: Int, height: Int) {
            canvas = (width, height)
            box = nil
            bands = [:]
            cells = [Bool?](repeating: nil, count: cells.count)
            misses = 0
        }
    }

    private let state = Mutex(State())
    private static let logLimit = 200_000
    private static let scanStep = 4

    public init() {}

    public var watermark: Int { state.withLock { $0.sequence } }

    public func snapshot() -> Snapshot {
        state.withLock {
            Snapshot(
                box: $0.box, canvas: CGSize(width: $0.canvas.width, height: $0.canvas.height),
                counters: $0.counters, clicks: $0.clicks, presented: $0.presented, sequence: $0.sequence)
        }
    }

    public var box: CGRect? { state.withLock { $0.box } }

    public var diagnostics: String {
        state.withLock {
            "updates=\($0.updates) canvas=\($0.canvas.width)x\($0.canvas.height) box=\($0.box.map { "\($0)" } ?? "none") counters=\($0.counters.count) clicks=\($0.clicks.count) misses=\($0.misses) format=\($0.format) magenta/dark/light/other=\($0.tally.map(String.init).joined(separator: "/"))"
        }
    }

    public func cellReport(now: Double) -> String {
        state.withLock { s in
            (0..<Self.cellCount).map { index in
                let bit = s.cells[index].map { $0 ? "1" : "0" } ?? "?"
                let age = s.cellTimes[index] > 0 ? Int((now - s.cellTimes[index]) * 1000) : -1
                return "\(bit)/\(age)/\(s.cellRejects[index])"
            }.joined(separator: " ")
        }
    }

    public func noteStages(started: Double, target: Double, presented: Double) {
        guard target > 0, presented > 0 else { return }
        state.withLock { s in
            guard s.leads.count < Self.logLimit else { return }
            s.leads.append((target - started) * 1000)
            s.lates.append((presented - target) * 1000)
        }
    }

    public var stages: (leads: [Double], lates: [Double]) { state.withLock { ($0.leads, $0.lates) } }

    public var latestTiles: [RemoteDisplay.Tile] {
        state.withLock { s in s.latestTiles.sorted { $0.key < $1.key }.map(\.value) }
    }

    public var hasCounter: Bool { state.withLock { !$0.counters.isEmpty } }

    public var lastClick: Int? { state.withLock { $0.clicks.last?.value } }

    public func click(after time: Double) -> Mark? {
        state.withLock { s in s.clicks.last.flatMap { $0.time >= time ? $0 : nil } }
    }

    public func presentation(of sequence: Int) -> Mark? {
        state.withLock { s in
            guard let last = s.presented.last, last.sequence >= sequence else { return nil }
            var low = 0
            var high = s.presented.count - 1
            while low < high {
                let mid = (low + high) / 2
                if s.presented[mid].sequence >= sequence { high = mid } else { low = mid + 1 }
            }
            return s.presented[low]
        }
    }

    public func presented(upTo sequence: Int, at time: Double) {
        guard time > 0 else { return }
        state.withLock { s in
            if let last = s.presented.last, last.sequence >= sequence { return }
            s.presented.append(Mark(value: 0, time: time, sequence: sequence))
            if s.presented.count > Self.logLimit { s.presented.removeFirst(s.presented.count / 2) }
        }
    }

    static func classify(r: Int, g: Int, b: Int) -> Pixel {
        if r > 180, b > 180, g < 90 { return .magenta }
        let spread = max(r, g, b) - min(r, g, b)
        guard spread < 70 else { return .other }
        return (r + g + b) / 3 >= 128 ? .light : .dark
    }

    static func classify(y: Int, cb: Int, cr: Int) -> Pixel {
        if cb > 180, cr > 180 { return .magenta }
        guard abs(cb - 128) < 40, abs(cr - 128) < 40 else { return .other }
        return y >= 128 ? .light : .dark
    }

    private static var cellCount: Int { BenchPattern.columns * 3 }

    private static func cellPosition(_ index: Int) -> (column: Int, row: Int) {
        (index % BenchPattern.columns, index / BenchPattern.columns)
    }

    private static func validate(_ bounds: Bounds, hits: Int) -> CGRect? {
        let step = CGFloat(scanStep)
        let box = CGRect(
            x: CGFloat(bounds.minX) - step / 2, y: CGFloat(bounds.minY) - step / 2,
            width: CGFloat(bounds.maxX - bounds.minX) + step, height: CGFloat(bounds.maxY - bounds.minY) + step)
        guard box.width >= 60, box.height >= 30 else { return nil }
        let expected = BenchPattern.size.width / BenchPattern.size.height
        guard abs(box.width / box.height - expected) / expected < 0.08 else { return nil }
        let area = box.width * box.height / (step * step)
        guard CGFloat(hits) > area * 0.12 else { return nil }
        return box
    }

    public func observe(_ update: FrameUpdate) {
        let now = CACurrentMediaTime()
        state.withLock { s in
            if s.canvas != (update.width, update.height) { s.reset(width: update.width, height: update.height) }
            s.updates += 1
            var touched = false
            for rect in update.rects where rect.width > 0 && rect.height > 0 {
                do {
                    let px = rect.pixels.span
                    func pixel(_ x: Int, _ y: Int) -> Pixel {
                        let i = ((y - rect.y) * rect.width + (x - rect.x)) * 4
                        guard i >= 0, i + 2 < px.count else { return .other }
                        return Self.classify(r: Int(px[i + 2]), g: Int(px[i + 1]), b: Int(px[i]))
                    }
                    if s.box == nil {
                        var bounds = (minX: Int.max, minY: Int.max, maxX: Int.min, maxY: Int.min)
                        var hits = 0
                        for y in stride(from: rect.y, to: rect.y + rect.height, by: Self.scanStep) {
                            for x in stride(from: rect.x, to: rect.x + rect.width, by: Self.scanStep)
                            where pixel(x, y) == .magenta {
                                hits += 1
                                bounds = (
                                    min(bounds.minX, x), min(bounds.minY, y), max(bounds.maxX, x), max(bounds.maxY, y)
                                )
                            }
                        }
                        if hits > 0 { s.box = Self.validate(bounds, hits: hits) }
                    }
                    guard let box = s.box else { continue }
                    let frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
                    if Self.sample(&s, box: box, inside: frame, at: now, read: pixel) { touched = true }
                }
            }
            if touched { Self.decode(&s, at: now) }
        }
    }

    public func observe(tiles: [RemoteDisplay.Tile], canvasWidth: Int, canvasHeight: Int) {
        let now = CACurrentMediaTime()
        state.withLock { s in
            if s.canvas != (canvasWidth, canvasHeight) { s.reset(width: canvasWidth, height: canvasHeight) }
            s.updates += 1
            for tile in tiles { s.latestTiles[tile.row] = tile }
            if s.box == nil {
                for tile in tiles {
                    s.format = Self.describe(tile)
                    var band = Band(bounds: (Int.max, Int.max, Int.min, Int.min), hits: 0)
                    Self.read(tile, canvasWidth: canvasWidth, canvasHeight: canvasHeight) { frame, pixel in
                        for y in stride(from: Int(frame.minY), to: Int(frame.maxY), by: Self.scanStep) {
                            for x in stride(from: 0, to: Int(frame.maxX), by: Self.scanStep) {
                                let kind = pixel(x, y)
                                s.tally[kind.rawValue] += 1
                                guard kind == .magenta else { continue }
                                band.hits += 1
                                band.bounds = (
                                    min(band.bounds.minX, x), min(band.bounds.minY, y), max(band.bounds.maxX, x),
                                    max(band.bounds.maxY, y)
                                )
                            }
                        }
                    }
                    s.bands[tile.row] = band.hits > 0 ? band : nil
                }
                let hits = s.bands.values.reduce(0) { $0 + $1.hits }
                if hits > 0 {
                    let bounds = s.bands.values.reduce((Int.max, Int.max, Int.min, Int.min) as Bounds) {
                        (
                            min($0.minX, $1.bounds.minX), min($0.minY, $1.bounds.minY),
                            max($0.maxX, $1.bounds.maxX), max($0.maxY, $1.bounds.maxY)
                        )
                    }
                    s.box = Self.validate(bounds, hits: hits)
                }
            }
            guard let box = s.box else { return }
            var touched = false
            for tile in tiles {
                Self.read(tile, canvasWidth: canvasWidth, canvasHeight: canvasHeight) { frame, pixel in
                    if Self.sample(&s, box: box, inside: frame, at: now, read: pixel) { touched = true }
                }
            }
            if touched { Self.decode(&s, at: now) }
        }
    }

    private static func describe(_ tile: RemoteDisplay.Tile) -> String {
        tile.pixelBuffer.withUnsafeBuffer { buffer in
            let type = CVPixelBufferGetPixelFormatType(buffer)
            let code = String(
                decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: type >> $0) }, as: UTF8.self)
            return
                "\(code) planes=\(CVPixelBufferGetPlaneCount(buffer)) \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
        }
    }

    private static func read(
        _ tile: RemoteDisplay.Tile, canvasWidth: Int, canvasHeight: Int,
        _ body: (CGRect, (Int, Int) -> Pixel) -> Void
    ) {
        tile.pixelBuffer.withUnsafeBuffer { buffer in
            guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
            else { return }
            let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
            let chroma = chromaBase.assumingMemoryBound(to: UInt8.self)
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let width = min(CVPixelBufferGetWidthOfPlane(buffer, 0), canvasWidth)
            let height = min(CVPixelBufferGetHeightOfPlane(buffer, 0), canvasHeight - tile.row)
            guard width > 0, height > 0 else { return }
            let row = tile.row
            body(CGRect(x: 0, y: row, width: width, height: height)) { x, y in
                let ly = y - row
                guard x >= 0, x < width, ly >= 0, ly < height else { return .other }
                return classify(
                    y: Int(luma[ly * lumaRow + x]), cb: Int(chroma[ly * chromaRow + x * 2]),
                    cr: Int(chroma[ly * chromaRow + x * 2 + 1]))
            }
        }
    }

    private static func sample(
        _ s: inout State, box: CGRect, inside frame: CGRect, at time: Double, read: (Int, Int) -> Pixel
    ) -> Bool {
        var touched = false
        for index in 0..<cellCount {
            let (column, row) = cellPosition(index)
            let center = BenchPattern.cellCenter(column: column, row: row, in: box)
            guard frame.contains(center) else { continue }
            touched = true
            switch read(Int(center.x), Int(center.y)) {
            case .light:
                s.cells[index] = true
                s.cellTimes[index] = time
            case .dark:
                s.cells[index] = false
                s.cellTimes[index] = time
            case .magenta, .other:
                s.cellRejects[index] += 1
                s.misses += 1
                if s.misses > 60 { s.reset(width: s.canvas.width, height: s.canvas.height) }
                return false
            }
        }
        if touched { s.misses = 0 }
        return touched
    }

    private static func decode(_ s: inout State, at time: Double) {
        let cells = s.cells.compactMap { $0 }
        guard cells.count == cellCount else { return }
        s.sequence += 1
        let counter = BenchPattern.value(Array(cells[0..<BenchPattern.counterBits]))
        let click = BenchPattern.value(Array(cells[16..<(16 + BenchPattern.clickBits)]))
        if s.counters.last?.value != counter {
            s.counters.append(Mark(value: counter, time: time, sequence: s.sequence))
            if s.counters.count > logLimit { s.counters.removeFirst(s.counters.count / 2) }
        }
        if s.clicks.last?.value != click {
            s.clicks.append(Mark(value: click, time: time, sequence: s.sequence))
        }
    }
}
