import CoreVideo
import Metal
import QuartzCore

/// Keeps the remote screen in a GPU texture, uploads only changed regions, and draws it with Metal 4.
@MainActor
public final class RemoteDisplay {
    public struct Placement: Equatable {
        public var screen: CGRect
        public var cursor: CGRect?
        public var nearest: Bool

        public init(screen: CGRect, cursor: CGRect?, nearest: Bool) {
            self.screen = screen
            self.cursor = cursor
            self.nearest = nearest
        }
    }

    public enum Failure: Error { case setup(String) }

    /// One slot of the in-flight ring: its own allocator, command buffer, uniforms and residency for the
    /// transient resources it reads, plus everything that must outlive its GPU work.
    private struct Frame {
        let allocator: MTL4CommandAllocator
        let commandBuffer: MTL4CommandBuffer
        let residency: MTLResidencySet
        var uniforms: MTLBuffer
        var completion: UInt64 = 0
        var retained: [AnyObject] = []
        var staging: [MTLBuffer] = []
        var hasTransients = false
    }

    private struct PendingTile {
        let luma: CVMetalTexture
        let chroma: CVMetalTexture
        let width: Int
        let height: Int
        let visible: Int
    }

    private struct PendingUpload {
        let buffer: MTLBuffer
        let offset: Int
        let x: Int, y: Int, width: Int, height: Int
    }

    public let device: MTLDevice
    private let queue: MTL4CommandQueue
    private var frames: [Frame]
    private let screenTable: MTL4ArgumentTable
    private let cursorTable: MTL4ArgumentTable
    private let tileTable: MTL4ArgumentTable
    private let tilePipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let opaquePipeline: MTLRenderPipelineState
    private let blendedPipeline: MTLRenderPipelineState
    private let residency: MTLResidencySet
    private let frameEvent: MTLSharedEvent
    private var submitted: UInt64 = 0

    private var screenTexture: MTLTexture?
    private var screenNeedsClear = false
    private var cursorTexture: MTLTexture?
    private var retiring: [(texture: MTLTexture, after: UInt64)] = []

    private var pendingTiles: [Int: PendingTile] = [:]
    private var pendingUploads: [PendingUpload] = []
    private var pendingStaging: [MTLBuffer] = []
    private var stagingCursor = 0
    private var stagedBytes = 0
    private var freeStaging: [MTLBuffer] = []

    private static let uniformStride = 256
    private static let ringSize = 3
    private static let stagingChunk = 8 << 20
    private static let stagingFlushThreshold = 64 << 20

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeMTL4CommandQueue(),
              let frameEvent = device.makeSharedEvent() else {
            throw Failure.setup("This device doesn't support Metal 4.")
        }
        self.device = device
        self.queue = queue
        self.frameEvent = frameEvent
        var frames: [Frame] = []
        for _ in 0 ..< Self.ringSize {
            guard let allocator = device.makeCommandAllocator(),
                  let commandBuffer = device.makeCommandBuffer(),
                  let uniforms = device.makeBuffer(length: Self.uniformStride * 8, options: .storageModeShared) else {
                throw Failure.setup("This device doesn't support Metal 4.")
            }
            let set = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
            set.addAllocation(uniforms)
            set.commit()
            frames.append(Frame(allocator: allocator, commandBuffer: commandBuffer, residency: set, uniforms: uniforms))
        }
        self.frames = frames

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
            throw Failure.setup("Couldn't create a video texture cache.")
        }
        textureCache = cache

        guard let library = try? device.makeDefaultLibrary(bundle: .module) else { throw Failure.setup("Missing Metal library.") }
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
        let vertex = MTL4LibraryFunctionDescriptor()
        vertex.name = "quadVertex"
        vertex.library = library
        let fragment = MTL4LibraryFunctionDescriptor()
        fragment.name = "quadFragment"
        fragment.library = library

        func pipeline(blended: Bool) throws -> MTLRenderPipelineState {
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.vertexFunctionDescriptor = vertex
            descriptor.fragmentFunctionDescriptor = fragment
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
        opaquePipeline = try pipeline(blended: false)
        blendedPipeline = try pipeline(blended: true)
        let tileFragment = MTL4LibraryFunctionDescriptor()
        tileFragment.name = "ycbcrFragment"
        tileFragment.library = library
        let tileDescriptor = MTL4RenderPipelineDescriptor()
        tileDescriptor.vertexFunctionDescriptor = vertex
        tileDescriptor.fragmentFunctionDescriptor = tileFragment
        tileDescriptor.colorAttachments[0]!.pixelFormat = .bgra8Unorm
        tilePipeline = try compiler.makeRenderPipelineState(descriptor: tileDescriptor)

        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        queue.addResidencySet(residency)
    }

    isolated deinit {
        waitUntilIdle()
    }

    public func attach(_ layer: CAMetalLayer) {
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        queue.addResidencySet(layer.residencySet)
    }

    public var hasScreen: Bool { screenTexture != nil }

    // MARK: Uploads

    /// Stages changed rectangles; they are copied into the screen texture by the next frame's command buffer.
    public func apply(_ update: FrameUpdate) {
        let signpost = roostSignposter.beginInterval("Upload rects")
        defer { roostSignposter.endInterval("Upload rects", signpost) }
        ensureScreen(width: update.width, height: update.height)
        guard screenTexture != nil else { return }
        for rect in update.rects where rect.width > 0 && rect.height > 0 {
            let length = rect.width * rect.height * 4
            guard let (buffer, offset) = stage(length) else { continue }
            rect.pixels.withUnsafeBytes { bytes in
                (buffer.contents() + offset).copyMemory(from: bytes.baseAddress!, byteCount: min(length, bytes.count))
            }
            pendingUploads.append(PendingUpload(buffer: buffer, offset: offset, x: rect.x, y: rect.y, width: rect.width, height: rect.height))
        }
        if stagedBytes >= Self.stagingFlushThreshold { flush() }
    }

    /// Queues one decoded 4:4:4 tile ('444f', BT.709 full range) for conversion into the screen texture with its top
    /// edge at `row`. A newer tile for the same row replaces one that hasn't reached the GPU yet. Rows past
    /// `canvasHeight` are padding and are not drawn.
    public func drawTile(_ pixelBuffer: CVPixelBuffer, row: Int, canvasWidth: Int, canvasHeight: Int) {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) == 2 else { return }
        ensureScreen(width: canvasWidth, height: canvasHeight)
        let tileWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let tileHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let visible = min(tileHeight, canvasHeight - row)
        guard screenTexture != nil, visible > 0,
              let luma = planeTexture(pixelBuffer, plane: 0, format: .r8Unorm),
              let chroma = planeTexture(pixelBuffer, plane: 1, format: .rg8Unorm) else { return }
        pendingTiles[row] = PendingTile(luma: luma, chroma: chroma, width: tileWidth, height: tileHeight, visible: visible)
    }

    private func planeTexture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> CVMetalTexture? {
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, buffer, nil, format,
            CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &texture
        )
        guard status == kCVReturnSuccess else { return nil }
        return texture
    }

    /// Replaces the cursor image. The new texture is filled before any frame reads it; the old one is retired once
    /// the frames that may read it have finished.
    public func setCursor(_ cursor: RemoteCursor?) {
        if let old = cursorTexture { retire(old) }
        cursorTexture = nil
        guard let cursor, cursor.width > 0, cursor.height > 0 else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: cursor.width, height: cursor.height, mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return }
        cursor.pixels.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, cursor.width, cursor.height),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: cursor.width * 4
            )
        }
        residency.addAllocation(texture)
        residency.commit()
        cursorTexture = texture
    }

    /// Makes the GPU-only screen texture match the canvas. A new size drops work queued for the old one, and the
    /// new texture is cleared by the first frame that writes it.
    private func ensureScreen(width: Int, height: Int) {
        if screenTexture?.width == width && screenTexture?.height == height { return }
        if let old = screenTexture { retire(old) }
        screenTexture = nil
        pendingTiles.removeAll()
        pendingUploads.removeAll()
        recycleStaging(pendingStaging)
        pendingStaging.removeAll()
        stagingCursor = 0
        stagedBytes = 0
        guard width > 0, height > 0 else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return }
        residency.addAllocation(texture)
        residency.commit()
        screenTexture = texture
        screenNeedsClear = true
    }

    /// Returns space for `length` bytes in a staging buffer that no in-flight frame uses.
    private func stage(_ length: Int) -> (MTLBuffer, Int)? {
        let aligned = (length + 255) & ~255
        if let current = pendingStaging.last, stagingCursor + aligned <= current.length {
            let offset = stagingCursor
            stagingCursor += aligned
            stagedBytes += aligned
            return (current, offset)
        }
        let size = max(aligned, Self.stagingChunk)
        let buffer: MTLBuffer
        if let index = freeStaging.firstIndex(where: { $0.length >= size }) {
            buffer = freeStaging.remove(at: index)
        } else if let made = device.makeBuffer(length: size, options: [.storageModeShared, .cpuCacheModeWriteCombined]) {
            buffer = made
        } else {
            return nil
        }
        pendingStaging.append(buffer)
        stagingCursor = aligned
        stagedBytes += aligned
        return (buffer, 0)
    }

    private func recycleStaging(_ buffers: [MTLBuffer]) {
        freeStaging.append(contentsOf: buffers)
        if freeStaging.count > 4 { freeStaging.removeFirst(freeStaging.count - 4) }
    }

    private func retire(_ texture: MTLTexture) {
        retiring.append((texture, submitted))
    }

    // MARK: Frames

    /// Takes the next ring slot, waiting only if the GPU still holds it, and releases what it kept alive.
    private func beginFrame() -> Int {
        let index = Int(submitted % UInt64(frames.count))
        waitForCompletion(of: frames[index].completion)
        recycleStaging(frames[index].staging)
        frames[index].staging.removeAll()
        frames[index].retained.removeAll()
        let finished = frameEvent.signaledValue
        let before = retiring.count
        retiring.removeAll { entry in
            guard entry.after <= finished else { return false }
            residency.removeAllocation(entry.texture)
            return true
        }
        if retiring.count != before { residency.commit() }
        frames[index].allocator.reset()
        return index
    }

    private func uniformSlot(_ frame: inout Frame, _ slot: Int) {
        let needed = (slot + 1) * Self.uniformStride
        guard frame.uniforms.length < needed else { return }
        guard let bigger = device.makeBuffer(length: max(needed, frame.uniforms.length * 2), options: .storageModeShared) else { return }
        frame.residency.removeAllocation(frame.uniforms)
        frame.residency.addAllocation(bigger)
        frame.uniforms = bigger
        frame.hasTransients = true
    }

    /// Encodes the queued uploads and tile conversions into the screen texture, then the frame into `target`.
    private func encode(frame index: Int, into target: MTLTexture, scale: CGFloat, placement: Placement?, extra: MTLTexture? = nil) {
        var frame = frames[index]
        let tiles = pendingTiles.sorted { $0.key < $1.key }
        let uploads = pendingUploads
        pendingTiles.removeAll(keepingCapacity: true)
        pendingUploads.removeAll(keepingCapacity: true)
        frame.staging = pendingStaging
        pendingStaging.removeAll()
        stagingCursor = 0
        stagedBytes = 0

        uniformSlot(&frame, 2 + tiles.count)
        let transients = !tiles.isEmpty || !frame.staging.isEmpty || extra != nil
        if transients || frame.hasTransients {
            frame.residency.removeAllAllocations()
            frame.residency.addAllocation(frame.uniforms)
            for (_, tile) in tiles {
                if let luma = CVMetalTextureGetTexture(tile.luma) { frame.residency.addAllocation(luma) }
                if let chroma = CVMetalTextureGetTexture(tile.chroma) { frame.residency.addAllocation(chroma) }
            }
            for buffer in frame.staging { frame.residency.addAllocation(buffer) }
            if let extra { frame.residency.addAllocation(extra) }
            frame.residency.commit()
            frame.hasTransients = transients
        }
        frame.retained = tiles.flatMap { [$0.value.luma as AnyObject, $0.value.chroma as AnyObject] }

        let commandBuffer = frame.commandBuffer
        commandBuffer.beginCommandBuffer(allocator: frame.allocator)
        commandBuffer.useResidencySet(frame.residency)
        let after: MTLStages = [.fragment, .blit]

        if let screen = screenTexture {
            if screenNeedsClear && (tiles.isEmpty || !uploads.isEmpty) {
                let pass = MTL4RenderPassDescriptor()
                pass.colorAttachments[0].texture = screen
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                pass.colorAttachments[0].storeAction = .store
                if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                    encoder.endEncoding()
                }
                screenNeedsClear = false
            }
            if !uploads.isEmpty, let encoder = commandBuffer.makeComputeCommandEncoder() {
                encoder.barrier(afterQueueStages: after, beforeStages: .blit, visibilityOptions: .device)
                for upload in uploads {
                    encoder.copy(
                        sourceBuffer: upload.buffer, sourceOffset: upload.offset,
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
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                pass.colorAttachments[0].storeAction = .store
                screenNeedsClear = false
                if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                    encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                    let viewport = SIMD2<Float>(Float(screen.width), Float(screen.height))
                    encoder.setRenderPipelineState(tilePipeline)
                    for (slot, (row, tile)) in tiles.enumerated() {
                        guard let luma = CVMetalTextureGetTexture(tile.luma),
                              let chroma = CVMetalTextureGetTexture(tile.chroma) else { continue }
                        let uniform = 2 + slot
                        writeUniforms(frame.uniforms, slot: uniform, rect: CGRect(x: 0, y: row, width: tile.width, height: tile.height), scale: 1, viewport: viewport, nearest: true)
                        encoder.setScissorRect(MTLScissorRect(x: 0, y: row, width: min(tile.width, screen.width), height: tile.visible))
                        tileTable.setAddress(frame.uniforms.gpuAddress + UInt64(uniform * Self.uniformStride), index: 0)
                        tileTable.setTexture(luma.gpuResourceID, index: 0)
                        tileTable.setTexture(chroma.gpuResourceID, index: 1)
                        encoder.setArgumentTable(tileTable, stages: [.vertex, .fragment])
                        encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    }
                    encoder.endEncoding()
                }
            }
        }

        if let placement {
            let pass = MTL4RenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            pass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                encoder.barrier(afterQueueStages: after, beforeStages: .fragment, visibilityOptions: .device)
                let viewport = SIMD2<Float>(Float(target.width), Float(target.height))
                if let screen = screenTexture {
                    writeUniforms(frame.uniforms, slot: 0, rect: placement.screen, scale: scale, viewport: viewport, nearest: placement.nearest)
                    screenTable.setAddress(frame.uniforms.gpuAddress, index: 0)
                    screenTable.setTexture(screen.gpuResourceID, index: 0)
                    encoder.setRenderPipelineState(opaquePipeline)
                    encoder.setArgumentTable(screenTable, stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                if let cursor = cursorTexture, let rect = placement.cursor {
                    writeUniforms(frame.uniforms, slot: 1, rect: rect, scale: scale, viewport: viewport, nearest: true)
                    cursorTable.setAddress(frame.uniforms.gpuAddress + UInt64(Self.uniformStride), index: 0)
                    cursorTable.setTexture(cursor.gpuResourceID, index: 0)
                    encoder.setRenderPipelineState(blendedPipeline)
                    encoder.setArgumentTable(cursorTable, stages: [.vertex, .fragment])
                    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                encoder.endEncoding()
            }
        }
        commandBuffer.endCommandBuffer()
        frames[index] = frame
    }

    private func finish(frame index: Int) {
        submitted += 1
        frames[index].completion = submitted
        queue.signalEvent(frameEvent, value: submitted)
    }

    /// Sends queued uploads and tiles to the GPU without drawing, so staging memory stays bounded while nothing
    /// is on screen.
    public func flush() {
        guard let screen = screenTexture, !pendingTiles.isEmpty || !pendingUploads.isEmpty else { return }
        let index = beginFrame()
        encode(frame: index, into: screen, scale: 1, placement: nil)
        queue.commit([frames[index].commandBuffer])
        finish(frame: index)
    }

    /// Waits until the GPU has finished everything submitted so far.
    public func waitUntilIdle() {
        waitForCompletion(of: submitted)
    }

    /// Blocks until `value` is signaled. A slot's resources are reused right after, so this never gives up early;
    /// it only logs when the GPU is unusually slow.
    private func waitForCompletion(of value: UInt64) {
        guard value > 0 else { return }
        while !frameEvent.wait(untilSignaledValue: value, timeoutMS: 1000) {
            roostSignposter.emitEvent("GPU slow", "waiting for frame \(value)")
        }
    }

    // MARK: Drawing

    public func draw(in layer: CAMetalLayer, placement: Placement) {
        guard screenTexture != nil, layer.drawableSize.width > 0, layer.drawableSize.height > 0,
              let drawable = layer.nextDrawable() else { return }
        draw(to: drawable, scale: layer.contentsScale, placement: placement)
    }

    /// Encodes and presents one frame into a drawable handed out by a `CAMetalDisplayLink`.
    public func draw(to drawable: CAMetalDrawable, scale: CGFloat, placement: Placement) {
        guard screenTexture != nil else { return }
        let signpost = roostSignposter.beginInterval("Draw")
        defer { roostSignposter.endInterval("Draw", signpost) }
        let index = beginFrame()
        encode(frame: index, into: drawable.texture, scale: scale, placement: placement)
        queue.waitForDrawable(drawable)
        queue.commit([frames[index].commandBuffer])
        finish(frame: index)
        queue.signalDrawable(drawable)
        drawable.present()
    }

    /// Renders one frame into `target` and waits for the GPU. Used to verify drawing without a display.
    public func render(into target: MTLTexture, scale: CGFloat, placement: Placement) {
        let index = beginFrame()
        encode(frame: index, into: target, scale: scale, placement: placement, extra: target)
        queue.commit([frames[index].commandBuffer])
        finish(frame: index)
        waitUntilIdle()
    }

    private func writeUniforms(_ buffer: MTLBuffer, slot: Int, rect: CGRect, scale: CGFloat, viewport: SIMD2<Float>, nearest: Bool) {
        let pointer = (buffer.contents() + slot * Self.uniformStride).bindMemory(to: Float.self, capacity: 8)
        pointer[0] = Float(rect.minX * scale)
        pointer[1] = Float(rect.minY * scale)
        pointer[2] = Float(rect.width * scale)
        pointer[3] = Float(rect.height * scale)
        pointer[4] = viewport.x
        pointer[5] = viewport.y
        (buffer.contents() + slot * Self.uniformStride + 24).storeBytes(of: UInt32(nearest ? 1 : 0), as: UInt32.self)
    }
}
