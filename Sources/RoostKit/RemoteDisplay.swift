import CoreVideo
import Metal
import MetalFX
import QuartzCore
import Synchronization

public final class RemoteDisplay: Sendable {
    public struct Placement: Equatable, Sendable {
        public var screen: CGRect
        public var cursor: CGRect?

        public init(screen: CGRect, cursor: CGRect?) {
            self.screen = screen
            self.cursor = cursor
        }
    }

    public struct Tile: Sendable {
        public let pixelBuffer: CVReadOnlyPixelBuffer
        public let row: Int

        public init(pixelBuffer: CVReadOnlyPixelBuffer, row: Int) {
            self.pixelBuffer = pixelBuffer
            self.row = row
        }
    }

    public enum Failure: Error { case setup(String) }

    fileprivate struct Upload: Sendable {
        let buffer: Owned<MTLBuffer>
        let offset: Int
        let x: Int, y: Int, width: Int, height: Int
    }

    fileprivate struct Inbox: ~Copyable {
        var canvas = (width: 0, height: 0)
        var tiles: [Int: CVReadOnlyPixelBuffer] = [:]
        var uploads: [Upload] = []
        var staging: [Owned<MTLBuffer>] = []
        var stagingCursor = 0
        var stagedBytes = 0
        var freeStaging: [Owned<MTLBuffer>] = []
        var cursor: RemoteCursor??
        var hasContent = false
        var suspended = false
        var lostUpdates = false

        mutating func dropQueued() {
            tiles.removeAll()
            dropUploads()
        }

        mutating func dropUploads() {
            uploads.removeAll()
            recycle(staging)
            staging.removeAll()
            stagingCursor = 0
            stagedBytes = 0
        }

        mutating func recycle(_ buffers: [Owned<MTLBuffer>]) {
            freeStaging.append(contentsOf: buffers)
            if freeStaging.count > 4 { freeStaging.removeFirst(freeStaging.count - 4) }
        }
    }

    fileprivate struct Batch: Sendable {
        var canvas: (width: Int, height: Int)
        var tiles: [(row: Int, buffer: CVReadOnlyPixelBuffer)]
        var uploads: [Upload]
        var staging: [Owned<MTLBuffer>]
        var cursor: RemoteCursor??
        var probeMark = 0
        var isEmpty: Bool { tiles.isEmpty && uploads.isEmpty && cursor == nil }
    }

    public let device: MTLDevice
    private let inbox = Mutex(Inbox())
    private let renderer: Mutex<Renderer>
    private let queue: Owned<MTL4CommandQueue>
    private let attachedLayers = Mutex<[ObjectIdentifier: Int]>([:])
    private let changed = Mutex<ChangeHandler?>(nil)
    private let lost = Mutex<(@Sendable () -> Void)?>(nil)
    private let probe = Mutex<PatternProbe?>(nil)
    private let flushedUnseen = Mutex(false)

    private static let stagingChunk = 8 << 20
    private static let stagingFlushThreshold = 64 << 20

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw Failure.setup("This device doesn't support Metal 4.")
        }
        self.device = device
        let made = try Renderer(device: device)
        queue = Owned(made.queue)
        renderer = Mutex(made)
    }

    deinit {
        let last = Owned(renderer.withLock { $0 })
        guard !last.value.waitUntilIdle() else { return }
        let retirement = Thread {
            while !last.value.waitUntilIdle() {}
        }
        retirement.name = "Roost renderer retirement"
        retirement.qualityOfService = .utility
        retirement.start()
    }

    public func onChange(owner: AnyObject, _ handler: @escaping @Sendable () -> Void) {
        let box = ChangeHandler(owner: owner, call: handler)
        changed.withLock { $0 = box }
    }

    public func removeOnChange(owner: AnyObject) {
        changed.withLock { if $0?.isOwned(by: owner) == true { $0 = nil } }
    }

    public func attachProbe(_ probe: PatternProbe?) {
        self.probe.withLock { $0 = probe }
    }

    public func onLostUpdates(_ handler: (@Sendable () -> Void)?) {
        lost.withLock { $0 = handler }
    }

    public func attach(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        let id = ObjectIdentifier(layer)
        attachedLayers.withLock { counts in
            counts[id, default: 0] += 1
            if counts[id] == 1 { queue.value.addResidencySet(layer.residencySet) }
        }
    }

    public func detach(_ layer: CAMetalLayer) {
        let idle = renderer.withLock { $0.waitUntilIdle() }
        let id = ObjectIdentifier(layer)
        attachedLayers.withLock { counts in
            guard let count = counts[id] else { return }
            if count > 1 {
                counts[id] = count - 1
                return
            }
            counts[id] = nil
            if idle { queue.value.removeResidencySet(layer.residencySet) }
        }
    }

    public func suspend() {
        inbox.withLock { $0.suspended = true }
    }

    @discardableResult
    public func resume() -> Bool {
        let lost = inbox.withLock { inbox -> Bool in
            let lost = inbox.lostUpdates
            inbox.suspended = false
            inbox.lostUpdates = false
            return lost
        }
        notify()
        return lost
    }

    public var sharpensUpscaling: Bool {
        get { renderer.withLock { $0.sharpensUpscaling } }
        set {
            renderer.withLock { $0.sharpensUpscaling = newValue }
            notify()
        }
    }

    public var isSharpening: Bool { renderer.withLock { $0.isSharpening } }

    public func onGPUTime(_ handler: (@Sendable (Double) -> Void)?) {
        renderer.withLock { $0.onGPUTime = handler }
    }

    public var hasScreen: Bool { inbox.withLock { $0.hasContent } }

    public func apply(_ update: FrameUpdate) {
        let signpost = roostSignposter.beginInterval("Upload rects")
        defer { roostSignposter.endInterval("Upload rects", signpost) }
        let probe = probe.withLock { $0 }
        let overflow = inbox.withLock { inbox -> Bool in
            defer { probe?.observe(update) }
            resize(&inbox, width: update.width, height: update.height)
            guard inbox.canvas.width > 0 else { return false }
            for rect in update.rects where rect.width > 0 && rect.height > 0 {
                let length = rect.width * rect.height * 4
                guard let (buffer, offset) = stage(&inbox, length) else { continue }
                rect.pixels.span.bytes.withUnsafeBytes { bytes in
                    (buffer.value.contents() + offset).copyMemory(
                        from: bytes.baseAddress!, byteCount: min(length, bytes.count))
                }
                inbox.uploads.append(
                    Upload(buffer: buffer, offset: offset, x: rect.x, y: rect.y, width: rect.width, height: rect.height)
                )
            }
            inbox.hasContent = true
            return inbox.stagedBytes >= Self.stagingFlushThreshold
        }
        if overflow { flush() }
        notify()
    }

    public func drawTiles(_ tiles: [Tile], canvasWidth: Int, canvasHeight: Int) {
        guard !tiles.isEmpty else { return }
        let probe = probe.withLock { $0 }
        inbox.withLock { inbox in
            defer { probe?.observe(tiles: tiles, canvasWidth: canvasWidth, canvasHeight: canvasHeight) }
            resize(&inbox, width: canvasWidth, height: canvasHeight)
            guard inbox.canvas.width > 0 else { return }
            for tile in tiles where tile.row < canvasHeight { inbox.tiles[tile.row] = tile.pixelBuffer }
            inbox.hasContent = true
        }
        notify()
    }

    public func setCursor(_ cursor: RemoteCursor?) {
        inbox.withLock { $0.cursor = .some(cursor) }
        notify()
    }

    private func notify() {
        changed.withLock { $0 }?.call()
    }

    private func resize(_ inbox: inout Inbox, width: Int, height: Int) {
        guard inbox.canvas != (width, height) else { return }
        inbox.dropQueued()
        inbox.canvas = (width, height)
    }

    private func stage(_ inbox: inout Inbox, _ length: Int) -> (Owned<MTLBuffer>, Int)? {
        let aligned = (length + 255) & ~255
        if let current = inbox.staging.last, inbox.stagingCursor + aligned <= current.value.length {
            let offset = inbox.stagingCursor
            inbox.stagingCursor += aligned
            inbox.stagedBytes += aligned
            return (current, offset)
        }
        let size = max(aligned, Self.stagingChunk)
        let buffer: Owned<MTLBuffer>
        if let index = inbox.freeStaging.firstIndex(where: { $0.value.length >= size }) {
            buffer = inbox.freeStaging.remove(at: index)
        } else if let made = device.makeBuffer(length: size, options: [.storageModeShared, .cpuCacheModeWriteCombined])
        {
            buffer = Owned(made)
        } else {
            return nil
        }
        inbox.staging.append(buffer)
        inbox.stagingCursor = aligned
        inbox.stagedBytes += aligned
        return (buffer, 0)
    }

    private func takeBatch(probe: PatternProbe? = nil) -> Batch? {
        inbox.withLock { inbox in
            guard !inbox.suspended else { return nil }
            let batch = Batch(
                canvas: inbox.canvas,
                tiles: inbox.tiles.sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                uploads: inbox.uploads,
                staging: inbox.staging,
                cursor: inbox.cursor,
                probeMark: probe?.watermark ?? 0
            )
            inbox.tiles.removeAll(keepingCapacity: true)
            inbox.uploads.removeAll(keepingCapacity: true)
            inbox.staging.removeAll()
            inbox.stagingCursor = 0
            inbox.stagedBytes = 0
            inbox.cursor = nil
            return batch
        }
    }

    private func settle(_ result: Renderer.Result) {
        guard result.dropped || !result.freed.isEmpty else { return }
        let report = inbox.withLock { inbox -> Bool in
            inbox.recycle(result.freed)
            guard result.dropped else { return false }
            guard !inbox.suspended else {
                inbox.lostUpdates = true
                return false
            }
            inbox.lostUpdates = false
            return true
        }
        if report { lost.withLock { $0 }?() }
    }

    public func draw(
        to drawable: CAMetalDrawable, scale: CGFloat, target: CFTimeInterval = 0, placement: (CGSize) -> Placement
    ) {
        let started = CACurrentMediaTime()
        let signpost = roostSignposter.beginInterval("Draw")
        defer { roostSignposter.endInterval("Draw", signpost) }
        let drawable = Owned(drawable)
        let probe = probe.withLock { $0 }
        let again = renderer.withLock { renderer in
            guard let batch = takeBatch(probe: probe) else { return false }
            let flushed = flushedUnseen.withLock { unseen in
                defer { unseen = false }
                return unseen
            }
            if let probe, !batch.isEmpty || flushed {
                let mark = batch.probeMark
                drawable.value.addPresentedHandler { presented in
                    probe.presented(upTo: mark, at: presented.presentedTime)
                    probe.noteStages(started: started, target: target, presented: presented.presentedTime)
                }
            }
            let canvas = CGSize(width: batch.canvas.width, height: batch.canvas.height)
            let result = renderer.present(batch, into: drawable.value, scale: scale, placement: placement(canvas))
            if flushed, result.dropped { flushedUnseen.withLock { $0 = true } }
            settle(result)
            return result.wantsAnotherFrame
        }
        if again { notify() }
    }

    public func flush() {
        let parked = inbox.withLock { inbox -> Bool in
            guard inbox.suspended else { return false }
            if !inbox.uploads.isEmpty { inbox.lostUpdates = true }
            inbox.dropUploads()
            return true
        }
        guard !parked else { return }
        renderer.withLock { renderer in
            guard let batch = takeBatch(), !batch.isEmpty else { return }
            flushedUnseen.withLock { $0 = true }
            settle(renderer.submit(batch, into: nil, scale: 1, placement: nil))
        }
    }

    public func render(into target: MTLTexture, scale: CGFloat, placement: Placement) {
        let target = Owned(target)
        renderer.withLock { renderer in
            guard let batch = takeBatch() else { return }
            settle(renderer.submit(batch, into: target.value, scale: scale, placement: placement))
            _ = renderer.waitUntilIdle()
        }
    }

    @discardableResult
    public func waitUntilIdle() -> Bool {
        renderer.withLock { $0.waitUntilIdle() }
    }
}

public final class ChangeHandler: Sendable {
    let owner: ObjectIdentifier
    public let call: @Sendable () -> Void

    public init(owner: AnyObject, call: @escaping @Sendable () -> Void) {
        self.owner = ObjectIdentifier(owner)
        self.call = call
    }

    public func isOwned(by object: AnyObject) -> Bool { owner == ObjectIdentifier(object) }
}

private struct Owned<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

private final class Renderer {
    struct Result {
        var freed: [Owned<MTLBuffer>]
        var dropped = false
        var wantsAnotherFrame = false
    }

    private struct Frame {
        let allocator: MTL4CommandAllocator
        let commandBuffer: MTL4CommandBuffer
        let residency: MTLResidencySet
        var uniforms: MTLBuffer
        var completion: UInt64 = 0
        var retained: [AnyObject] = []
        var staging: [Owned<MTLBuffer>] = []
        var hasTransients = false
    }

    private struct Upscaler {
        let size: UpscaleSize
        let scaler: MTL4FXSpatialScaler
        let output: MTLTexture
        var stale = true
    }

    private struct Uniforms {
        var rect: SIMD4<Float>
        var viewport: SIMD2<Float>
    }

    let device: MTLDevice
    let queue: MTL4CommandQueue
    private var frames: [Frame]
    private let screenTable: MTL4ArgumentTable
    private let cursorTable: MTL4ArgumentTable
    private let tileTable: MTL4ArgumentTable
    private let screenPipeline: MTLRenderPipelineState
    private let cursorPipeline: MTLRenderPipelineState
    private let tilePipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let residency: MTLResidencySet
    private let frameEvent: MTLSharedEvent
    private var submitted: UInt64 = 0

    private var residencyDirty = false
    private var screenTexture: MTLTexture?
    private var screenNeedsClear = false
    private var cursorTexture: MTLTexture?
    private var cursorNeedsOptimize = false
    private var retiring: [(texture: MTLTexture, after: UInt64)] = []
    private let compiler: MTL4Compiler
    private let fence: MTLFence
    private let canUpscale: Bool
    private var upscaler: Upscaler?
    private var lastWanted: UpscaleSize?
    var sharpensUpscaling = true
    private(set) var isSharpening = false
    var onGPUTime: (@Sendable (Double) -> Void)?

    private static let uniformStride = 256
    private static let ringSize = 3
    private static let frameWaitMS: UInt64 = 1000

    init(device: MTLDevice) throws {
        guard let queue = device.makeMTL4CommandQueue(), let frameEvent = device.makeSharedEvent(),
            let fence = device.makeFence()
        else {
            throw RemoteDisplay.Failure.setup("This device doesn't support Metal 4.")
        }
        self.device = device
        self.queue = queue
        self.frameEvent = frameEvent
        self.fence = fence
        canUpscale = MTLFXSpatialScalerDescriptor.supportsMetal4FX(device)
        let residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        var frames: [Frame] = []
        for _ in 0..<Self.ringSize {
            guard let allocator = device.makeCommandAllocator(),
                let commandBuffer = device.makeCommandBuffer(),
                let uniforms = device.makeBuffer(length: Self.uniformStride * 8, options: .storageModeShared)
            else {
                throw RemoteDisplay.Failure.setup("This device doesn't support Metal 4.")
            }
            let set = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
            residency.addAllocation(uniforms)
            frames.append(Frame(allocator: allocator, commandBuffer: commandBuffer, residency: set, uniforms: uniforms))
        }
        self.frames = frames
        residency.commit()
        queue.addResidencySet(residency)
        self.residency = residency

        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.maxBufferBindCount = 1
        tableDescriptor.maxTextureBindCount = 1
        screenTable = try device.makeArgumentTable(descriptor: tableDescriptor)
        cursorTable = try device.makeArgumentTable(descriptor: tableDescriptor)
        let tileTableDescriptor = MTL4ArgumentTableDescriptor()
        tileTableDescriptor.maxBufferBindCount = 1
        tileTableDescriptor.maxTextureBindCount = 2
        tileTable = try device.makeArgumentTable(descriptor: tileTableDescriptor)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw RemoteDisplay.Failure.setup("Couldn't create a video texture cache.")
        }
        textureCache = cache

        guard let library = try? device.makeDefaultLibrary(bundle: .module) else {
            throw RemoteDisplay.Failure.setup("Missing Metal library.")
        }
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
        self.compiler = compiler
        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let descriptor = MTL4LibraryFunctionDescriptor()
            descriptor.name = name
            descriptor.library = library
            return descriptor
        }
        func pipeline(_ fragment: String, blended: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.vertexFunctionDescriptor = function("quadVertex")
            descriptor.fragmentFunctionDescriptor = function(fragment)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            if blended {
                color.blendingState = .enabled
                color.sourceRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try compiler.makeRenderPipelineState(descriptor: descriptor)
        }
        screenPipeline = try pipeline("screenFragment")
        cursorPipeline = try pipeline("screenFragment", blended: true)
        tilePipeline = try pipeline("ycbcrFragment")
    }

    private func prepare(_ batch: RemoteDisplay.Batch) {
        let (width, height) = batch.canvas
        if screenTexture?.width != width || screenTexture?.height != height {
            if let old = screenTexture { retire(old) }
            screenTexture = nil
            dropUpscaler()
            if width > 0, height > 0 {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
                descriptor.usage = [.shaderRead, .renderTarget]
                descriptor.storageMode = .private
                if let texture = device.makeTexture(descriptor: descriptor) {
                    residency.addAllocation(texture)
                    residencyDirty = true
                    screenTexture = texture
                    screenNeedsClear = true
                }
            }
        }
        if let change = batch.cursor {
            if let old = cursorTexture { retire(old) }
            cursorTexture = nil
            if let cursor = change, cursor.width > 0, cursor.height > 0 {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: cursor.width, height: cursor.height, mipmapped: false)
                descriptor.usage = .shaderRead
                descriptor.storageMode = .shared
                if let texture = device.makeTexture(descriptor: descriptor) {
                    cursor.pixels.span.bytes.withUnsafeBytes { bytes in
                        texture.replace(
                            region: MTLRegionMake2D(0, 0, cursor.width, cursor.height), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: cursor.width * 4)
                    }
                    residency.addAllocation(texture)
                    residencyDirty = true
                    cursorTexture = texture
                }
            }
            cursorNeedsOptimize = cursorTexture != nil
        }
    }

    private func dropUpscaler() {
        if let old = upscaler { retire(old.output) }
        upscaler = nil
        lastWanted = nil
    }

    private func prepareUpscaler(for placement: RemoteDisplay.Placement?, scale: CGFloat, changed: Bool) -> Bool {
        isSharpening = false
        if changed { upscaler?.stale = true }
        guard let screen = screenTexture, let placement else { return false }
        guard sharpensUpscaling, canUpscale,
            let wanted = UpscaleSize(
                source: (screen.width, screen.height),
                target: CGSize(width: placement.screen.width * scale, height: placement.screen.height * scale))
        else {
            dropUpscaler()
            return false
        }
        defer { lastWanted = wanted }
        if upscaler?.size == wanted {
            isSharpening = true
            return false
        }
        guard lastWanted == wanted else { return true }
        dropUpscaler()
        upscaler = makeUpscaler(wanted, source: screen)
        isSharpening = upscaler != nil
        return false
    }

    private func makeUpscaler(_ size: UpscaleSize, source: MTLTexture) -> Upscaler? {
        let signpost = roostSignposter.beginInterval("Make upscaler", "\(size.width)x\(size.height)")
        defer { roostSignposter.endInterval("Make upscaler", signpost) }
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = source.width
        descriptor.inputHeight = source.height
        descriptor.outputWidth = size.width
        descriptor.outputHeight = size.height
        descriptor.colorTextureFormat = source.pixelFormat
        descriptor.outputTextureFormat = .bgra8Unorm
        descriptor.colorProcessingMode = .perceptual
        guard let scaler = descriptor.makeSpatialScaler(device: device, compiler: compiler),
            source.usage.isSuperset(of: scaler.colorTextureUsage)
        else { return nil }
        let texture = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: size.width, height: size.height, mipmapped: false)
        texture.usage = scaler.outputTextureUsage.union(.shaderRead)
        texture.storageMode = .private
        guard let output = device.makeTexture(descriptor: texture) else { return nil }
        residency.addAllocation(output)
        residencyDirty = true
        scaler.colorTexture = source
        scaler.outputTexture = output
        scaler.inputContentWidth = source.width
        scaler.inputContentHeight = source.height
        scaler.fence = fence
        return Upscaler(size: size, scaler: scaler, output: output)
    }

    private func retire(_ texture: MTLTexture) {
        retiring.append((texture, submitted))
    }

    private func planeTexture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> CVMetalTexture? {
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, buffer, nil, format,
            CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &texture
        )
        return status == kCVReturnSuccess ? texture : nil
    }

    private func beginFrame() -> (Int, [Owned<MTLBuffer>])? {
        let index = Int(submitted % UInt64(frames.count))
        guard waitForCompletion(of: frames[index].completion) else { return nil }
        let freed = frames[index].staging
        frames[index].staging.removeAll()
        frames[index].retained.removeAll()
        let finished = frameEvent.signaledValue
        let before = retiring.count
        retiring.removeAll { entry in
            guard entry.after <= finished else { return false }
            residency.removeAllocation(entry.texture)
            return true
        }
        if retiring.count != before { residencyDirty = true }
        if residencyDirty {
            residency.commit()
            residencyDirty = false
        }
        frames[index].allocator.reset()
        return (index, freed)
    }

    func present(
        _ batch: RemoteDisplay.Batch, into drawable: CAMetalDrawable, scale: CGFloat, placement: RemoteDisplay.Placement
    ) -> Result {
        prepare(batch)
        guard screenTexture != nil else { return Result(freed: batch.staging) }
        let unsettled = prepareUpscaler(
            for: placement, scale: scale, changed: !batch.tiles.isEmpty || !batch.uploads.isEmpty)
        guard let (index, freed) = beginFrame() else { return Result(freed: batch.staging, dropped: true) }
        encode(batch, frame: index, into: drawable.texture, scale: scale, placement: placement)
        queue.waitForDrawable(drawable)
        commit(frames[index].commandBuffer)
        finish(frame: index)
        queue.signalDrawable(drawable)
        drawable.present()
        return Result(freed: freed, wantsAnotherFrame: unsettled)
    }

    func submit(
        _ batch: RemoteDisplay.Batch, into target: MTLTexture?, scale: CGFloat, placement: RemoteDisplay.Placement?
    ) -> Result {
        prepare(batch)
        guard let screen = screenTexture else { return Result(freed: batch.staging) }
        _ = prepareUpscaler(for: placement, scale: scale, changed: !batch.tiles.isEmpty || !batch.uploads.isEmpty)
        guard let (index, freed) = beginFrame() else { return Result(freed: batch.staging, dropped: true) }
        encode(batch, frame: index, into: target ?? screen, scale: scale, placement: placement, extra: target)
        commit(frames[index].commandBuffer)
        finish(frame: index)
        return Result(freed: freed)
    }

    private func commit(_ commandBuffer: MTL4CommandBuffer) {
        guard let onGPUTime else {
            queue.commit([commandBuffer])
            return
        }
        let options = MTL4CommitOptions()
        options.addFeedbackHandler { onGPUTime($0.gpuEndTime - $0.gpuStartTime) }
        queue.commit([commandBuffer], options: options)
    }

    private func finish(frame index: Int) {
        submitted += 1
        frames[index].completion = submitted
        queue.signalEvent(frameEvent, value: submitted)
    }

    func waitUntilIdle() -> Bool {
        waitForCompletion(of: submitted)
    }

    private func waitForCompletion(of value: UInt64) -> Bool {
        guard value > 0 else { return true }
        if frameEvent.wait(untilSignaledValue: value, timeoutMS: Self.frameWaitMS) { return true }
        roostSignposter.emitEvent("GPU stalled", "gave up waiting for frame \(value)")
        return false
    }

    private func growUniforms(_ frame: inout Frame, slots: Int) {
        let needed = slots * Self.uniformStride
        guard frame.uniforms.length < needed,
            let bigger = device.makeBuffer(length: max(needed, frame.uniforms.length * 2), options: .storageModeShared)
        else { return }
        residency.removeAllocation(frame.uniforms)
        residency.addAllocation(bigger)
        residency.commit()
        frame.uniforms = bigger
    }

    private func setUniforms(_ buffer: MTLBuffer, slot: Int, rect: CGRect, scale: CGFloat, viewport: SIMD2<Float>)
        -> UInt64
    {
        let offset = slot * Self.uniformStride
        let uniforms = Uniforms(
            rect: SIMD4(
                Float(rect.minX * scale), Float(rect.minY * scale), Float(rect.width * scale),
                Float(rect.height * scale)),
            viewport: viewport
        )
        (buffer.contents() + offset).storeBytes(of: uniforms, as: Uniforms.self)
        return buffer.gpuAddress + UInt64(offset)
    }

    private func encode(
        _ batch: RemoteDisplay.Batch, frame index: Int, into target: MTLTexture, scale: CGFloat,
        placement: RemoteDisplay.Placement?, extra: MTLTexture? = nil
    ) {
        var frame = frames[index]
        var tiles: [(row: Int, luma: CVMetalTexture, chroma: CVMetalTexture, width: Int, height: Int)] = []
        for tile in batch.tiles {
            tile.buffer.withUnsafeBuffer { buffer in
                guard CVPixelBufferGetPlaneCount(buffer) == 2,
                    let luma = planeTexture(buffer, plane: 0, format: .r8Unorm),
                    let chroma = planeTexture(buffer, plane: 1, format: .rg8Unorm)
                else { return }
                tiles.append(
                    (
                        tile.row, luma, chroma, CVPixelBufferGetWidthOfPlane(buffer, 0),
                        CVPixelBufferGetHeightOfPlane(buffer, 0)
                    ))
            }
        }
        frame.staging = batch.staging
        growUniforms(&frame, slots: 2 + tiles.count)

        let transients = !tiles.isEmpty || !frame.staging.isEmpty || extra != nil
        if transients || frame.hasTransients {
            frame.residency.removeAllAllocations()
            for tile in tiles {
                if let luma = CVMetalTextureGetTexture(tile.luma) { frame.residency.addAllocation(luma) }
                if let chroma = CVMetalTextureGetTexture(tile.chroma) { frame.residency.addAllocation(chroma) }
            }
            for buffer in frame.staging { frame.residency.addAllocation(buffer.value) }
            if let extra { frame.residency.addAllocation(extra) }
            frame.residency.commit()
            frame.hasTransients = transients
        }
        frame.retained = tiles.flatMap { [$0.luma as AnyObject, $0.chroma as AnyObject] }

        let commandBuffer = frame.commandBuffer
        commandBuffer.beginCommandBuffer(allocator: frame.allocator)
        if frame.residency.allocationCount > 0 { commandBuffer.useResidencySet(frame.residency) }
        let after: MTLStages = [.fragment, .blit]
        let black = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        if let screen = screenTexture {
            if screenNeedsClear && (tiles.isEmpty || !batch.uploads.isEmpty) {
                let pass = MTL4RenderPassDescriptor()
                pass.colorAttachments[0].texture = screen
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = black
                pass.colorAttachments[0].storeAction = .store
                if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                    encoder.updateFence(fence, afterEncoderStages: .fragment)
                    encoder.endEncoding()
                }
                screenNeedsClear = false
            }
            if !batch.uploads.isEmpty, let encoder = commandBuffer.makeComputeCommandEncoder() {
                encoder.barrier(afterQueueStages: after, beforeStages: .blit, visibilityOptions: .device)
                for upload in batch.uploads {
                    encoder.copy(
                        sourceBuffer: upload.buffer.value, sourceOffset: upload.offset,
                        sourceBytesPerRow: upload.width * 4, sourceBytesPerImage: upload.width * upload.height * 4,
                        sourceSize: MTLSize(width: upload.width, height: upload.height, depth: 1),
                        destinationTexture: screen, destinationSlice: 0, destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: upload.x, y: upload.y, z: 0))
                }
                encoder.updateFence(fence, afterEncoderStages: .blit)
                encoder.endEncoding()
            }
            if !tiles.isEmpty {
                let signpost = roostSignposter.beginInterval("Convert tiles", "\(tiles.count)")
                defer { roostSignposter.endInterval("Convert tiles", signpost) }
                let pass = MTL4RenderPassDescriptor()
                pass.colorAttachments[0].texture = screen
                pass.colorAttachments[0].loadAction = screenNeedsClear ? .clear : .load
                pass.colorAttachments[0].clearColor = black
                pass.colorAttachments[0].storeAction = .store
                screenNeedsClear = false
                if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                    let viewport = SIMD2<Float>(Float(screen.width), Float(screen.height))
                    encoder.setRenderPipelineState(tilePipeline)
                    for (slot, tile) in tiles.enumerated() {
                        guard let luma = CVMetalTextureGetTexture(tile.luma),
                            let chroma = CVMetalTextureGetTexture(tile.chroma)
                        else { continue }
                        let visible = min(tile.height, screen.height - tile.row)
                        guard visible > 0 else { continue }
                        let address = setUniforms(
                            frame.uniforms, slot: 2 + slot,
                            rect: CGRect(x: 0, y: tile.row, width: tile.width, height: tile.height), scale: 1,
                            viewport: viewport)
                        encoder.setScissorRect(
                            MTLScissorRect(x: 0, y: tile.row, width: min(tile.width, screen.width), height: visible))
                        tileTable.setAddress(address, index: 0)
                        tileTable.setTexture(luma.gpuResourceID, index: 0)
                        tileTable.setTexture(chroma.gpuResourceID, index: 1)
                        encoder.setArgumentTable(tileTable, stages: [.vertex, .fragment])
                        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    }
                    encoder.updateFence(fence, afterEncoderStages: .fragment)
                    encoder.endEncoding()
                }
            }
        }

        if cursorNeedsOptimize, let cursor = cursorTexture, let encoder = commandBuffer.makeComputeCommandEncoder() {
            encoder.barrier(afterQueueStages: .fragment, beforeStages: .blit, visibilityOptions: .device)
            encoder.optimizeContents(forGPUAccess: cursor)
            encoder.endEncoding()
            cursorNeedsOptimize = false
        }

        let sharpened = isSharpening ? upscaler : nil
        if let sharpened, sharpened.stale {
            sharpened.scaler.encode(commandBuffer: commandBuffer)
            upscaler?.stale = false
        }

        if let placement {
            let pass = MTL4RenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = black
            pass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                encoder.waitForFence(fence, beforeEncoderStages: .fragment)
                let viewport = SIMD2<Float>(Float(target.width), Float(target.height))
                if let screen = screenTexture {
                    let address =
                        if let size = sharpened?.size {
                            setUniforms(
                                frame.uniforms, slot: 0,
                                rect: size.pixelRect(at: placement.screen.origin, scale: scale),
                                scale: 1, viewport: viewport)
                        } else {
                            setUniforms(
                                frame.uniforms, slot: 0, rect: placement.screen, scale: scale, viewport: viewport)
                        }
                    screenTable.setAddress(address, index: 0)
                    screenTable.setTexture((sharpened?.output ?? screen).gpuResourceID, index: 0)
                    encoder.setRenderPipelineState(screenPipeline)
                    encoder.setArgumentTable(screenTable, stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                if let cursor = cursorTexture, let rect = placement.cursor {
                    cursorTable.setAddress(
                        setUniforms(frame.uniforms, slot: 1, rect: rect, scale: scale, viewport: viewport), index: 0)
                    cursorTable.setTexture(cursor.gpuResourceID, index: 0)
                    encoder.setRenderPipelineState(cursorPipeline)
                    encoder.setArgumentTable(cursorTable, stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                encoder.updateFence(fence, afterEncoderStages: .fragment)
                encoder.endEncoding()
            }
        }
        commandBuffer.endCommandBuffer()
        frames[index] = frame
    }
}
