import CoreVideo
import Metal
import QuartzCore
import Synchronization

/// Keeps the remote screen in a GPU texture and draws it with Metal 4.
///
/// Any thread may queue work: `apply`, `drawTiles` and `setCursor` take a short lock and return, and each call lands
/// on the GPU whole in one frame. Drawing runs wherever the caller's display link runs, normally a dedicated render
/// thread. Every Metal object, residency change and texture lives on the drawing side, behind its own lock.
public final class RemoteDisplay: Sendable {
    public struct Placement: Equatable, Sendable {
        public var screen: CGRect
        public var cursor: CGRect?

        public init(screen: CGRect, cursor: CGRect?) {
            self.screen = screen
            self.cursor = cursor
        }
    }

    /// One decoded 4:4:4 tile ('444f', BT.709 full range) with its top edge at `row` of the canvas.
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

    /// What producers have queued since the last frame took it.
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

        mutating func dropQueued() {
            tiles.removeAll()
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
        var isEmpty: Bool { tiles.isEmpty && uploads.isEmpty && cursor == nil }
    }

    public let device: MTLDevice
    private let inbox = Mutex(Inbox())
    private let renderer: Mutex<Renderer>
    private let changed = Mutex<ChangeHandler?>(nil)

    private static let stagingChunk = 8 << 20
    private static let stagingFlushThreshold = 64 << 20

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.setup("This device doesn't support Metal 4.") }
        self.device = device
        renderer = Mutex(try Renderer(device: device))
    }

    deinit {
        renderer.withLock { $0.waitUntilIdle() }
    }

    /// Calls `handler` after every queued change, from the thread that queued it; a display link sets it to wake.
    /// There is one handler: a new owner replaces the last one.
    public func onChange(owner: AnyObject, _ handler: @escaping @Sendable () -> Void) {
        let box = ChangeHandler(owner: owner, call: handler)
        changed.withLock { $0 = box }
    }

    /// Removes the handler, but only if `owner` still holds it, so a view going away can't silence the one replacing it.
    public func removeOnChange(owner: AnyObject) {
        changed.withLock { if $0?.isOwned(by: owner) == true { $0 = nil } }
    }

    public func attach(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        renderer.withLock { $0.queue.addResidencySet(layer.residencySet) }
    }

    /// Stops keeping the layer's drawables resident, once the GPU has finished with them.
    public func detach(_ layer: CAMetalLayer) {
        renderer.withLock { renderer in
            renderer.waitUntilIdle()
            renderer.queue.removeResidencySet(layer.residencySet)
        }
    }

    public var hasScreen: Bool { inbox.withLock { $0.hasContent } }

    // MARK: Queueing

    /// Stages a VNC update's changed rectangles; the next frame copies them into the screen texture.
    public func apply(_ update: FrameUpdate) {
        let signpost = roostSignposter.beginInterval("Upload rects")
        defer { roostSignposter.endInterval("Upload rects", signpost) }
        let overflow = inbox.withLock { inbox -> Bool in
            resize(&inbox, width: update.width, height: update.height)
            guard inbox.canvas.width > 0 else { return false }
            for rect in update.rects where rect.width > 0 && rect.height > 0 {
                let length = rect.width * rect.height * 4
                guard let (buffer, offset) = stage(&inbox, length) else { continue }
                rect.pixels.span.bytes.withUnsafeBytes { bytes in
                    (buffer.value.contents() + offset).copyMemory(from: bytes.baseAddress!, byteCount: min(length, bytes.count))
                }
                inbox.uploads.append(Upload(buffer: buffer, offset: offset, x: rect.x, y: rect.y, width: rect.width, height: rect.height))
            }
            inbox.hasContent = true
            return inbox.stagedBytes >= Self.stagingFlushThreshold
        }
        if overflow { flush() }
        notify()
    }

    /// Queues one decoder batch of tiles. The whole batch reaches the screen in the same frame, so a frame never
    /// shows half of one picture and half of the next. A newer tile for a row replaces one not yet drawn.
    public func drawTiles(_ tiles: [Tile], canvasWidth: Int, canvasHeight: Int) {
        guard !tiles.isEmpty else { return }
        inbox.withLock { inbox in
            resize(&inbox, width: canvasWidth, height: canvasHeight)
            guard inbox.canvas.width > 0 else { return }
            for tile in tiles where tile.row < canvasHeight { inbox.tiles[tile.row] = tile.pixelBuffer }
            inbox.hasContent = true
        }
        notify()
    }

    /// Replaces the cursor image, or removes it with `nil`.
    public func setCursor(_ cursor: RemoteCursor?) {
        inbox.withLock { $0.cursor = .some(cursor) }
        notify()
    }

    private func notify() {
        changed.withLock { $0 }?.call()
    }

    /// A new canvas size drops work queued for the old one; the drawing side makes the new texture.
    private func resize(_ inbox: inout Inbox, width: Int, height: Int) {
        guard inbox.canvas != (width, height) else { return }
        inbox.dropQueued()
        inbox.canvas = (width, height)
    }

    /// Returns space for `length` bytes in a staging buffer no frame in flight is reading.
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
        } else if let made = device.makeBuffer(length: size, options: [.storageModeShared, .cpuCacheModeWriteCombined]) {
            buffer = Owned(made)
        } else {
            return nil
        }
        inbox.staging.append(buffer)
        inbox.stagingCursor = aligned
        inbox.stagedBytes += aligned
        return (buffer, 0)
    }

    private func takeBatch() -> Batch {
        inbox.withLock { inbox in
            let batch = Batch(
                canvas: inbox.canvas,
                tiles: inbox.tiles.sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
                uploads: inbox.uploads,
                staging: inbox.staging,
                cursor: inbox.cursor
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

    private func recycle(_ buffers: [Owned<MTLBuffer>]) {
        guard !buffers.isEmpty else { return }
        inbox.withLock { $0.recycle(buffers) }
    }

    // MARK: Drawing
    //
    // Each frame takes the queued batch while holding the renderer's lock, so batches reach the GPU in the order they
    // were queued even when the render thread and a producer's flush race. Lock order is renderer, then inbox;
    // producers never call into the renderer while holding the inbox.

    /// Encodes and presents one frame into a drawable handed out by a `CAMetalDisplayLink`. `placement` gets the size
    /// of the canvas this frame draws, so the screen's rectangle always matches the picture in it, even mid-resize.
    public func draw(to drawable: CAMetalDrawable, scale: CGFloat, placement: (CGSize) -> Placement) {
        let signpost = roostSignposter.beginInterval("Draw")
        defer { roostSignposter.endInterval("Draw", signpost) }
        let drawable = Owned(drawable)
        renderer.withLock { renderer in
            let batch = takeBatch()
            let canvas = CGSize(width: batch.canvas.width, height: batch.canvas.height)
            recycle(renderer.present(batch, into: drawable.value, scale: scale, placement: placement(canvas)))
        }
    }

    /// Sends queued work to the GPU without drawing, so staging memory stays bounded while nothing is on screen.
    public func flush() {
        renderer.withLock { renderer in
            let batch = takeBatch()
            guard !batch.isEmpty else { return }
            recycle(renderer.submit(batch, into: nil, scale: 1, placement: nil))
        }
    }

    /// Renders one frame into `target` and waits for the GPU. Used to verify drawing without a display.
    public func render(into target: MTLTexture, scale: CGFloat, placement: Placement) {
        let target = Owned(target)
        renderer.withLock { renderer in
            recycle(renderer.submit(takeBatch(), into: target.value, scale: scale, placement: placement))
            renderer.waitUntilIdle()
        }
    }

    /// Waits until the GPU has finished everything submitted so far.
    public func waitUntilIdle() {
        renderer.withLock { $0.waitUntilIdle() }
    }
}

/// A wake handler and the object that installed it.
///
/// It is a class so a lock holds a plain reference. A closure stored directly in a `Mutex` value is reabstracted
/// every time the lock's `inout` access reads it and writes it back, so each read wraps it in one more thunk: after a
/// session's worth of frames, calling it walked tens of thousands of nested thunks and overflowed the stack.
public final class ChangeHandler: Sendable {
    let owner: ObjectIdentifier
    public let call: @Sendable () -> Void

    public init(owner: AnyObject, call: @escaping @Sendable () -> Void) {
        self.owner = ObjectIdentifier(owner)
        self.call = call
    }

    public func isOwned(by object: AnyObject) -> Bool { owner == ObjectIdentifier(object) }
}

/// A Metal object that crosses between the producers' lock and the renderer's lock. Each has one owner at a time:
/// a staging buffer belongs to the inbox while it fills, then to one in-flight frame, then to the free list; a drawable
/// or render target is used only inside the renderer's lock for the length of one call.
private struct Owned<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The drawing side. Only ever touched under `RemoteDisplay.renderer`'s lock.
private final class Renderer {
    /// One slot of the in-flight ring: its own allocator, command buffer, uniforms and residency for the transient
    /// resources it reads, plus everything that must outlive its GPU work.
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

    private static let uniformStride = 256
    private static let ringSize = 3

    init(device: MTLDevice) throws {
        guard let queue = device.makeMTL4CommandQueue(), let frameEvent = device.makeSharedEvent() else {
            throw RemoteDisplay.Failure.setup("This device doesn't support Metal 4.")
        }
        self.device = device
        self.queue = queue
        self.frameEvent = frameEvent
        let residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        var frames: [Frame] = []
        for _ in 0 ..< Self.ringSize {
            guard let allocator = device.makeCommandAllocator(),
                  let commandBuffer = device.makeCommandBuffer(),
                  let uniforms = device.makeBuffer(length: Self.uniformStride * 8, options: .storageModeShared) else {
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

    // MARK: State changes

    private func prepare(_ batch: RemoteDisplay.Batch) {
        let (width, height) = batch.canvas
        if screenTexture?.width != width || screenTexture?.height != height {
            if let old = screenTexture { retire(old) }
            screenTexture = nil
            if width > 0, height > 0 {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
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
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: cursor.width, height: cursor.height, mipmapped: false)
                descriptor.usage = .shaderRead
                descriptor.storageMode = .shared
                if let texture = device.makeTexture(descriptor: descriptor) {
                    cursor.pixels.span.bytes.withUnsafeBytes { bytes in
                        texture.replace(region: MTLRegionMake2D(0, 0, cursor.width, cursor.height), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: cursor.width * 4)
                    }
                    residency.addAllocation(texture)
                    residencyDirty = true
                    cursorTexture = texture
                }
            }
            cursorNeedsOptimize = cursorTexture != nil
        }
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

    // MARK: Frames

    /// Takes the next ring slot, waiting only if the GPU still holds it, and returns the staging it freed.
    private func beginFrame() -> (Int, [Owned<MTLBuffer>]) {
        let index = Int(submitted % UInt64(frames.count))
        waitForCompletion(of: frames[index].completion)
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

    func present(_ batch: RemoteDisplay.Batch, into drawable: CAMetalDrawable, scale: CGFloat, placement: RemoteDisplay.Placement) -> [Owned<MTLBuffer>] {
        prepare(batch)
        guard screenTexture != nil else { return batch.staging }
        let (index, freed) = beginFrame()
        encode(batch, frame: index, into: drawable.texture, scale: scale, placement: placement)
        queue.waitForDrawable(drawable)
        queue.commit([frames[index].commandBuffer])
        finish(frame: index)
        queue.signalDrawable(drawable)
        drawable.present()
        return freed
    }

    func submit(_ batch: RemoteDisplay.Batch, into target: MTLTexture?, scale: CGFloat, placement: RemoteDisplay.Placement?) -> [Owned<MTLBuffer>] {
        prepare(batch)
        guard let screen = screenTexture else { return batch.staging }
        let (index, freed) = beginFrame()
        encode(batch, frame: index, into: target ?? screen, scale: scale, placement: placement, extra: target)
        queue.commit([frames[index].commandBuffer])
        finish(frame: index)
        return freed
    }

    private func finish(frame index: Int) {
        submitted += 1
        frames[index].completion = submitted
        queue.signalEvent(frameEvent, value: submitted)
    }

    func waitUntilIdle() {
        waitForCompletion(of: submitted)
    }

    /// Blocks until `value` is signaled. A slot's resources are reused right after, so this never gives up early; it
    /// only logs when the GPU is unusually slow.
    private func waitForCompletion(of value: UInt64) {
        guard value > 0 else { return }
        while !frameEvent.wait(untilSignaledValue: value, timeoutMS: 1000) {
            roostSignposter.emitEvent("GPU slow", "waiting for frame \(value)")
        }
    }

    private func growUniforms(_ frame: inout Frame, slots: Int) {
        let needed = slots * Self.uniformStride
        guard frame.uniforms.length < needed,
              let bigger = device.makeBuffer(length: max(needed, frame.uniforms.length * 2), options: .storageModeShared) else { return }
        residency.removeAllocation(frame.uniforms)
        residency.addAllocation(bigger)
        residency.commit()
        frame.uniforms = bigger
    }

    private func setUniforms(_ buffer: MTLBuffer, slot: Int, rect: CGRect, scale: CGFloat, viewport: SIMD2<Float>) -> UInt64 {
        let offset = slot * Self.uniformStride
        let uniforms = Uniforms(
            rect: SIMD4(Float(rect.minX * scale), Float(rect.minY * scale), Float(rect.width * scale), Float(rect.height * scale)),
            viewport: viewport
        )
        (buffer.contents() + offset).storeBytes(of: uniforms, as: Uniforms.self)
        return buffer.gpuAddress + UInt64(offset)
    }

    /// Encodes the batch's uploads and tile conversions into the screen texture, then the frame into `target`.
    private func encode(_ batch: RemoteDisplay.Batch, frame index: Int, into target: MTLTexture, scale: CGFloat, placement: RemoteDisplay.Placement?, extra: MTLTexture? = nil) {
        var frame = frames[index]
        var tiles: [(row: Int, luma: CVMetalTexture, chroma: CVMetalTexture, width: Int, height: Int)] = []
        for tile in batch.tiles {
            tile.buffer.withUnsafeBuffer { buffer in
                guard CVPixelBufferGetPlaneCount(buffer) == 2,
                      let luma = planeTexture(buffer, plane: 0, format: .r8Unorm),
                      let chroma = planeTexture(buffer, plane: 1, format: .rg8Unorm) else { return }
                tiles.append((tile.row, luma, chroma, CVPixelBufferGetWidthOfPlane(buffer, 0), CVPixelBufferGetHeightOfPlane(buffer, 0)))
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
                              let chroma = CVMetalTextureGetTexture(tile.chroma) else { continue }
                        let visible = min(tile.height, screen.height - tile.row)
                        guard visible > 0 else { continue }
                        let address = setUniforms(frame.uniforms, slot: 2 + slot, rect: CGRect(x: 0, y: tile.row, width: tile.width, height: tile.height), scale: 1, viewport: viewport)
                        encoder.setScissorRect(MTLScissorRect(x: 0, y: tile.row, width: min(tile.width, screen.width), height: visible))
                        tileTable.setAddress(address, index: 0)
                        tileTable.setTexture(luma.gpuResourceID, index: 0)
                        tileTable.setTexture(chroma.gpuResourceID, index: 1)
                        encoder.setArgumentTable(tileTable, stages: [.vertex, .fragment])
                        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    }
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

        if let placement {
            let pass = MTL4RenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = black
            pass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                let viewport = SIMD2<Float>(Float(target.width), Float(target.height))
                if let screen = screenTexture {
                    screenTable.setAddress(setUniforms(frame.uniforms, slot: 0, rect: placement.screen, scale: scale, viewport: viewport), index: 0)
                    screenTable.setTexture(screen.gpuResourceID, index: 0)
                    encoder.setRenderPipelineState(screenPipeline)
                    encoder.setArgumentTable(screenTable, stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                if let cursor = cursorTexture, let rect = placement.cursor {
                    cursorTable.setAddress(setUniforms(frame.uniforms, slot: 1, rect: rect, scale: scale, viewport: viewport), index: 0)
                    cursorTable.setTexture(cursor.gpuResourceID, index: 0)
                    encoder.setRenderPipelineState(cursorPipeline)
                    encoder.setArgumentTable(cursorTable, stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                encoder.endEncoding()
            }
        }
        commandBuffer.endCommandBuffer()
        frames[index] = frame
    }
}
