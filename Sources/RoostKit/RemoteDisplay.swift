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

    public let device: MTLDevice
    private let queue: MTL4CommandQueue
    private let allocator: MTL4CommandAllocator
    private let commandBuffer: MTL4CommandBuffer
    private let screenTable: MTL4ArgumentTable
    private let cursorTable: MTL4ArgumentTable
    private let tileTable: MTL4ArgumentTable
    private let tilePipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let opaquePipeline: MTLRenderPipelineState
    private let blendedPipeline: MTLRenderPipelineState
    private let uniforms: MTLBuffer
    private let residency: MTLResidencySet
    private let frameEvent: MTLSharedEvent
    private var submitted: UInt64 = 0

    private var screenTexture: MTLTexture?
    private var cursorTexture: MTLTexture?

    private static let uniformStride = 256

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeMTL4CommandQueue(),
              let allocator = device.makeCommandAllocator(),
              let commandBuffer = device.makeCommandBuffer(),
              let uniforms = device.makeBuffer(length: Self.uniformStride * 3, options: .storageModeShared),
              let frameEvent = device.makeSharedEvent() else {
            throw Failure.setup("This device doesn't support Metal 4.")
        }
        self.device = device
        self.queue = queue
        self.allocator = allocator
        self.commandBuffer = commandBuffer
        self.uniforms = uniforms
        self.frameEvent = frameEvent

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
        residency.addAllocation(uniforms)
        residency.commit()
        queue.addResidencySet(residency)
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

    public func apply(_ update: FrameUpdate) {
        let signpost = roostSignposter.beginInterval("Upload rects")
        defer { roostSignposter.endInterval("Upload rects", signpost) }
        waitForGPU()
        if screenTexture?.width != update.width || screenTexture?.height != update.height {
            screenTexture = makeTexture(width: update.width, height: update.height, replacing: screenTexture)
        }
        guard let texture = screenTexture else { return }
        for rect in update.rects {
            rect.pixels.withUnsafeBytes { bytes in
                texture.replace(
                    region: MTLRegionMake2D(rect.x, rect.y, rect.width, rect.height),
                    mipmapLevel: 0,
                    withBytes: bytes.baseAddress!,
                    bytesPerRow: rect.width * 4
                )
            }
        }
    }

    /// Converts one decoded 4:4:4 tile ('444f', BT.709 full range) into the screen texture with its top edge at `row`.
    /// Rows past `canvasHeight` are padding and are not drawn.
    public func drawTile(_ pixelBuffer: CVPixelBuffer, row: Int, canvasWidth: Int, canvasHeight: Int) {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) == 2 else { return }
        let signpost = roostSignposter.beginInterval("Convert tile", "row \(row)")
        defer { roostSignposter.endInterval("Convert tile", signpost) }
        waitForGPU()
        if screenTexture?.width != canvasWidth || screenTexture?.height != canvasHeight {
            screenTexture = makeTexture(width: canvasWidth, height: canvasHeight, replacing: screenTexture)
        }
        guard let screen = screenTexture,
              let lumaRef = planeTexture(pixelBuffer, plane: 0, format: .r8Unorm),
              let chromaRef = planeTexture(pixelBuffer, plane: 1, format: .rg8Unorm),
              let luma = CVMetalTextureGetTexture(lumaRef),
              let chroma = CVMetalTextureGetTexture(chromaRef) else { return }
        defer { withExtendedLifetime((lumaRef, chromaRef)) {} }
        let tileWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let tileHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let visible = min(tileHeight, canvasHeight - row)
        guard visible > 0 else { return }

        residency.addAllocation(luma)
        residency.addAllocation(chroma)
        residency.commit()
        allocator.reset()
        let viewport = SIMD2<Float>(Float(screen.width), Float(screen.height))
        writeUniforms(slot: 2, rect: CGRect(x: 0, y: row, width: tileWidth, height: tileHeight), scale: 1, viewport: viewport, nearest: true)

        commandBuffer.beginCommandBuffer(allocator: allocator)
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = screen
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.setScissorRect(MTLScissorRect(x: 0, y: row, width: min(tileWidth, screen.width), height: visible))
            tileTable.setAddress(uniforms.gpuAddress + UInt64(2 * Self.uniformStride), index: 0)
            tileTable.setTexture(luma.gpuResourceID, index: 0)
            tileTable.setTexture(chroma.gpuResourceID, index: 1)
            encoder.setRenderPipelineState(tilePipeline)
            encoder.setArgumentTable(tileTable, stages: [.vertex, .fragment])
            encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }
        commandBuffer.endCommandBuffer()
        queue.commit([commandBuffer])
        submitted += 1
        queue.signalEvent(frameEvent, value: submitted)
        waitForGPU()
        residency.removeAllocation(luma)
        residency.removeAllocation(chroma)
        residency.commit()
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

    public func setCursor(_ cursor: RemoteCursor?) {
        waitForGPU()
        guard let cursor else {
            cursorTexture = makeTexture(width: 0, height: 0, replacing: cursorTexture)
            return
        }
        cursorTexture = makeTexture(width: cursor.width, height: cursor.height, replacing: cursorTexture)
        cursor.pixels.withUnsafeBytes { bytes in
            cursorTexture?.replace(
                region: MTLRegionMake2D(0, 0, cursor.width, cursor.height),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: cursor.width * 4
            )
        }
    }

    private func makeTexture(width: Int, height: Int, replacing old: MTLTexture?) -> MTLTexture? {
        if let old { residency.removeAllocation(old) }
        guard width > 0, height > 0 else {
            residency.commit()
            return nil
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)
        if let texture { residency.addAllocation(texture) }
        residency.commit()
        return texture
    }

    private func waitForGPU() {
        _ = frameEvent.wait(untilSignaledValue: submitted, timeoutMS: 1000)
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
        encodeFrame(into: drawable.texture, scale: scale, placement: placement)
        queue.waitForDrawable(drawable)
        queue.commit([commandBuffer])
        submitted += 1
        queue.signalEvent(frameEvent, value: submitted)
        queue.signalDrawable(drawable)
        drawable.present()
    }

    /// Renders one frame into `target` and waits for the GPU. Used to verify drawing without a display.
    public func render(into target: MTLTexture, scale: CGFloat, placement: Placement) {
        residency.addAllocation(target)
        residency.commit()
        encodeFrame(into: target, scale: scale, placement: placement)
        queue.commit([commandBuffer])
        submitted += 1
        queue.signalEvent(frameEvent, value: submitted)
        waitForGPU()
        residency.removeAllocation(target)
        residency.commit()
    }

    private func encodeFrame(into target: MTLTexture, scale: CGFloat, placement: Placement) {
        waitForGPU()
        allocator.reset()
        let viewport = SIMD2<Float>(Float(target.width), Float(target.height))
        writeUniforms(slot: 0, rect: placement.screen, scale: scale, viewport: viewport, nearest: placement.nearest)

        commandBuffer.beginCommandBuffer(allocator: allocator)
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store

        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            if let screen = screenTexture {
                screenTable.setAddress(uniforms.gpuAddress, index: 0)
                screenTable.setTexture(screen.gpuResourceID, index: 0)
                encoder.setRenderPipelineState(opaquePipeline)
                encoder.setArgumentTable(screenTable, stages: [.vertex, .fragment])
                encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if let cursor = cursorTexture, let rect = placement.cursor {
                writeUniforms(slot: 1, rect: rect, scale: scale, viewport: viewport, nearest: true)
                cursorTable.setAddress(uniforms.gpuAddress + UInt64(Self.uniformStride), index: 0)
                cursorTable.setTexture(cursor.gpuResourceID, index: 0)
                encoder.setRenderPipelineState(blendedPipeline)
                encoder.setArgumentTable(cursorTable, stages: [.vertex, .fragment])
                encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            encoder.endEncoding()
        }
        commandBuffer.endCommandBuffer()
    }

    private func writeUniforms(slot: Int, rect: CGRect, scale: CGFloat, viewport: SIMD2<Float>, nearest: Bool) {
        let pointer = (uniforms.contents() + slot * Self.uniformStride).bindMemory(to: Float.self, capacity: 8)
        pointer[0] = Float(rect.minX * scale)
        pointer[1] = Float(rect.minY * scale)
        pointer[2] = Float(rect.width * scale)
        pointer[3] = Float(rect.height * scale)
        pointer[4] = viewport.x
        pointer[5] = viewport.y
        (uniforms.contents() + slot * Self.uniformStride + 24).storeBytes(of: UInt32(nearest ? 1 : 0), as: UInt32.self)
    }
}
