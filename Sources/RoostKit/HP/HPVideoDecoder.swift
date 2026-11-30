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

/// One VideoToolbox session shared by all tiles, fed length-prefixed VCL NAL units. Frames decode asynchronously
/// in real-time mode; each `submit` waits once for everything it queued, so it still returns the pictures and
/// problems it produced, in order, on the caller's isolation.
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

    private struct Pending {
        let tile: Int
        let restarts: Bool
        let submitStatus: OSStatus
        let result: Result
    }

    private var pending: [Pending] = []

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
        submit([unit])
    }

    /// Decodes several access units, letting the hardware work on all of them before waiting once.
    @discardableResult
    public func submit(_ units: [HPAccessUnit]) -> [HPDecoderOutput] {
        outputs.removeAll(keepingCapacity: true)
        for unit in units { enqueue(nals: unit.nals, tile: unit.tile) }
        finishPending()
        return outputs
    }

    /// Decodes NAL units for a tile: parameter sets update the cache, each VCL NAL is its own sample.
    @discardableResult
    public func submit(nals: [HPNALUnit], tile: Int) -> [HPDecoderOutput] {
        outputs.removeAll(keepingCapacity: true)
        enqueue(nals: nals, tile: tile)
        finishPending()
        return outputs
    }

    private func enqueue(nals: [HPNALUnit], tile: Int) {
        for nal in nals {
            switch nal.type {
            case 32 ... 34:
                finishPending()
                let update = parameterSets.ingest(nal.bytes)
                if update.spsChanged { invalidateSession() }
                if update.changed { formatStale = true }
            case 0 ... 31:
                decodeVCL(nal, tile: tile)
            default:
                break
            }
        }
    }

    /// Waits for every queued frame and turns the results into outputs in submission order. After a failure the
    /// frames queued behind it are dropped until one that restarts decoding (an IRAP on tile 0), matching what a
    /// synchronous decoder would have accepted.
    private func finishPending() {
        guard !pending.isEmpty else { return }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        var failed = false
        for item in pending {
            if failed {
                guard item.restarts else { continue }
                failed = false
                isWaitingForIRAP = false
            }
            let status = item.submitStatus != noErr ? item.submitStatus : item.result.status
            if status != noErr {
                failed = true
                isWaitingForIRAP = true
                outputs.append(.problem(.decodeFailed(tile: item.tile, status: status)))
                continue
            }
            guard let image = item.result.image, !item.result.flags.contains(.frameDropped) else {
                outputs.append(.problem(.missingReferences(tile: item.tile)))
                continue
            }
            let height = CVPixelBufferGetHeight(image)
            outputs.append(.frame(HPDecodedFrame(tile: item.tile, pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: image), height: height)))
        }
        pending.removeAll(keepingCapacity: true)
    }

    /// Reports a problem found before decoding, after the results of everything queued ahead of it.
    private func report(_ problem: HPDecoderProblem) {
        finishPending()
        outputs.append(.problem(problem))
    }

    private func invalidateSession() {
        finishPending()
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
            report(.missingParameterSets(tile: tile))
            return
        }
        guard prepareSession() else { return }
        if isWaitingForIRAP { isWaitingForIRAP = false }
        guard let session, let format else { return }

        let restarts = tile == 0 && nal.isIRAP
        let length = 4 + nal.bytes.count
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else {
            report(.decodeFailed(tile: tile, status: status))
            return
        }
        var prefix = UInt32(nal.bytes.count).bigEndian
        status = CMBlockBufferReplaceDataBytes(with: &prefix, blockBuffer: block, offsetIntoDestination: 0, dataLength: 4)
        if status == noErr {
            status = nal.bytes.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 4, dataLength: $0.count)
            }
        }
        guard status == noErr else {
            report(.decodeFailed(tile: tile, status: status))
            return
        }
        counter += 1
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMTime(value: counter, timescale: 90000), decodeTimeStamp: .invalid)
        var size = length
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else {
            report(.decodeFailed(tile: tile, status: status))
            return
        }

        let result = Result()
        var infoFlags: VTDecodeInfoFlags = []
        roostSignposter.emitEvent("Submit HEVC", "tile \(tile)")
        status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback],
            infoFlagsOut: &infoFlags
        ) { s, f, image, _, _ in
            result.status = s
            result.flags = f
            result.image = image
        }
        pending.append(Pending(tile: tile, restarts: restarts, submitStatus: status, result: result))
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
                report(.sessionCreationFailed(status: status))
                return false
            }
            VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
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
            report(.formatDescriptionFailed(status: status))
            return nil
        }
        return description
    }
}
