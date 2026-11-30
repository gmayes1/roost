import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// A decoded tile picture and its decoded height, which is the tile slot height.
public struct HPDecodedFrame: Sendable {
    public let tile: Int
    public let pixelBuffer: CVReadOnlyPixelBuffer
    public let height: Int
}

/// What one submission produced, in decode order.
public enum HPDecoderOutput {
    case frame(HPDecodedFrame)
    case problem(HPDecoderProblem)
}

/// A decode-side problem the caller should answer with a keyframe request.
public enum HPDecoderProblem: Sendable, Equatable {
    case missingParameterSets(tile: Int)
    case decodeFailed(tile: Int, status: OSStatus)
    case missingReferences(tile: Int)
    case formatDescriptionFailed(status: OSStatus)
    case sessionCreationFailed(status: OSStatus)
}

/// One position in the stacked canvas: tile `index` covers `height` visible rows from `originY`.
public struct HPTileSlot: Sendable, Equatable {
    public var index: Int
    public var originY: Int
    public var height: Int
}

/// The tile stacking rule: tile i starts at row i × slotHeight and the last tile is clipped to the canvas.
public enum HPTileStacking {
    /// Placement of every tile for a decoded slot height and canvas height.
    public static func slots(tileCount: Int, slotHeight: Int, canvasHeight: Int) -> [HPTileSlot] {
        (0 ..< max(tileCount, 0)).map { i in
            let origin = i * slotHeight
            return HPTileSlot(index: i, originY: origin, height: max(0, min(slotHeight, canvasHeight - origin)))
        }
    }

    /// Inferred slot height roundUp16(ceil(canvasHeight / tileCount)); prefer the real decoded height.
    public static func inferredSlotHeight(canvasHeight: Int, tileCount: Int) -> Int {
        guard tileCount > 0 else { return 0 }
        let tile = (canvasHeight + tileCount - 1) / tileCount
        return (tile + 15) / 16 * 16
    }
}

/// One VideoToolbox session shared by all tiles, fed length-prefixed VCL NAL units. Decoding is synchronous,
/// so each `submit` returns the pictures and problems it produced, in order, on the caller's isolation.
public final class HPVideoDecoder {
    /// Pixel format requested from VideoToolbox: 4:4:4 bi-planar full range ('444f').
    public static let pixelFormat = kCVPixelFormatType_444YpCbCr8BiPlanarFullRange

    public private(set) var parameterSets = HPParameterSets()
    public private(set) var isWaitingForIRAP = true

    private var outputs: [HPDecoderOutput] = []
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var formatStale = true
    private var counter: Int64 = 0

    private final class Result: @unchecked Sendable {
        var status: OSStatus = noErr
        var flags: VTDecodeInfoFlags = []
        var image: CVImageBuffer?
    }

    public init() {}

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// Marks a gap: nothing is decoded until the next IRAP on tile 0.
    public func noteGap() {
        isWaitingForIRAP = true
    }

    /// Drops the session and parameter sets and waits for a fresh IRAP.
    public func reset() {
        invalidateSession()
        parameterSets = HPParameterSets()
        formatStale = true
        isWaitingForIRAP = true
    }

    /// Decodes the NAL units of one access unit in order.
    @discardableResult
    public func submit(_ unit: HPAccessUnit) -> [HPDecoderOutput] {
        submit(nals: unit.nals, tile: unit.tile)
    }

    /// Decodes NAL units for a tile: parameter sets update the cache, each VCL NAL is its own sample.
    @discardableResult
    public func submit(nals: [HPNALUnit], tile: Int) -> [HPDecoderOutput] {
        outputs.removeAll(keepingCapacity: true)
        for nal in nals {
            switch nal.type {
            case 32 ... 34:
                let update = parameterSets.ingest(nal.bytes)
                if update.spsChanged { invalidateSession() }
                if update.changed { formatStale = true }
            case 0 ... 31:
                decodeVCL(nal, tile: tile)
            default:
                break
            }
        }
        return outputs
    }

    private func invalidateSession() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        formatStale = true
    }

    private func decodeVCL(_ nal: HPNALUnit, tile: Int) {
        if isWaitingForIRAP {
            guard tile == 0, nal.isIRAP else { return }
        }
        guard parameterSets.isComplete else {
            outputs.append(.problem(.missingParameterSets(tile: tile)))
            return
        }
        guard prepareSession() else { return }
        if isWaitingForIRAP { isWaitingForIRAP = false }
        guard let session, let format else { return }

        var data = [UInt8](repeating: 0, count: 4)
        let n = UInt32(nal.bytes.count)
        data[0] = UInt8(truncatingIfNeeded: n >> 24)
        data[1] = UInt8(truncatingIfNeeded: n >> 16)
        data[2] = UInt8(truncatingIfNeeded: n >> 8)
        data[3] = UInt8(truncatingIfNeeded: n)
        data.append(contentsOf: nal.bytes)

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else {
            outputs.append(.problem(.decodeFailed(tile: tile, status: status)))
            return
        }
        status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard status == noErr else {
            outputs.append(.problem(.decodeFailed(tile: tile, status: status)))
            return
        }
        counter += 1
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMTime(value: counter, timescale: 90000), decodeTimeStamp: .invalid)
        var size = data.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else {
            outputs.append(.problem(.decodeFailed(tile: tile, status: status)))
            return
        }

        let result = Result()
        var infoFlags: VTDecodeInfoFlags = []
        roostSignposter.emitEvent("Submit HEVC", "tile \(tile)")
        status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [], infoFlagsOut: &infoFlags
        ) { s, f, image, _, _ in
            result.status = s
            result.flags = f
            result.image = image
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if status != noErr || result.status != noErr {
            isWaitingForIRAP = true
            outputs.append(.problem(.decodeFailed(tile: tile, status: status != noErr ? status : result.status)))
            return
        }
        guard let image = result.image, !result.flags.contains(.frameDropped) else {
            outputs.append(.problem(.missingReferences(tile: tile)))
            return
        }
        let height = CVPixelBufferGetHeight(image)
        outputs.append(.frame(HPDecodedFrame(tile: tile, pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: image), height: height)))
    }

    private func prepareSession() -> Bool {
        if formatStale || format == nil {
            guard let description = makeFormat() else { return false }
            if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: description) {
                format = description
            } else {
                invalidateSession()
                format = description
            }
            formatStale = false
        }
        if session == nil {
            guard let format else { return false }
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: Self.pixelFormat,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: nil, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                decompressionSessionOut: &created)
            guard status == noErr, let created else {
                outputs.append(.problem(.sessionCreationFailed(status: status)))
                return false
            }
            session = created
        }
        return true
    }

    private func makeFormat() -> CMVideoFormatDescription? {
        let sets = parameterSets.orderedSets
        guard !sets.isEmpty else { return nil }
        let flat = sets.flatMap { $0 }
        var offsets: [Int] = []
        var sizes: [Int] = []
        var running = 0
        for s in sets {
            offsets.append(running)
            sizes.append(s.count)
            running += s.count
        }
        var description: CMVideoFormatDescription?
        let status = flat.withUnsafeBufferPointer { buffer -> OSStatus in
            let base = buffer.baseAddress!
            let pointers = offsets.map { base + $0 }
            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil,
                formatDescriptionOut: &description)
        }
        guard status == noErr, let description else {
            outputs.append(.problem(.formatDescriptionFailed(status: status)))
            return nil
        }
        return description
    }
}
