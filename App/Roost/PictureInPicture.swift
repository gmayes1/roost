import Accelerate
import AVFoundation
import AVKit
import CoreMedia
import RoostKit
import UIKit
import VideoToolbox

/// Keeps the Mac's screen in a system Picture in Picture window when Roost leaves the foreground.
/// Frames are composed on the CPU and with VideoToolbox, so they keep flowing in the background where
/// Metal work isn't allowed: VNC rectangles are scaled with vImage, High Performance tiles are converted
/// and scaled with a `VTPixelTransferSession`.
@MainActor
final class PictureInPicture: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    let layer: AVSampleBufferDisplayLayer
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let receiver: AVSampleBufferVideoRenderer.Receiver
    private(set) var isActive = false
    private var controller: AVPictureInPictureController?
    private var canvas: CVPixelBuffer?
    private var pool: CVMutablePixelBuffer.Pool?
    private var transfer: VTPixelTransferSession?
    private var scale: CGFloat = 1
    private var sourceSize = CGSize.zero
    private var dirty = false
    private var pump: Task<Void, Never>?
    private var lastComposed = ContinuousClock.now
    private var composingFrame = false
    /// Asks the session for a whole fresh screen when PiP starts.
    var onStart: (() -> Void)?

    /// Composing costs a scale or a VideoToolbox transfer per update, so it runs fully only while PiP shows,
    /// and once a second otherwise to keep a recent frame ready for an automatic start.
    private var shouldCompose: Bool {
        isActive || ContinuousClock.now - lastComposed > .seconds(1)
    }
    private static let maxWidth: CGFloat = 1280

    override init() {
        let layer = AVSampleBufferDisplayLayer()
        self.layer = layer
        receiver = synchronizer.sampleBufferReceiver(adding: layer.sampleBufferRenderer)
        super.init()
        synchronizer.setRate(1, time: .zero)
        layer.videoGravity = .resizeAspect
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
    }

    /// Call once the layer is in a window. Lets PiP start on its own when the app goes to the background.
    func prepare() {
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let controller = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        controller.canStartPictureInPictureAutomaticallyFromInline = Preferences.bool(Preferences.pipAutomatically)
        controller.requiresLinearPlayback = true
        controller.delegate = self
        self.controller = controller
        startPump()
    }

    func start() { controller?.startPictureInPicture() }

    func stop() {
        controller?.stopPictureInPicture()
        pump?.cancel()
        pump = nil
    }

    // MARK: Frames

    private func ensureCanvas(width: Int, height: Int) -> CVPixelBuffer? {
        let size = CGSize(width: width, height: height)
        if size == sourceSize, let canvas { return canvas }
        sourceSize = size
        scale = min(1, Self.maxWidth / CGFloat(width))
        let w = Int(CGFloat(width) * scale) & ~1, h = Int(CGFloat(height) * scale) & ~1
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        canvas = buffer
        pool = try? CVMutablePixelBuffer.Pool(pixelBufferAttributes: CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: w, height: h),
            compatibility: [.ioSurfaceCoreAnimation]
        ))
        return buffer
    }

    /// Standard Screen Sharing rectangles, scaled into the canvas.
    func apply(_ update: FrameUpdate) {
        guard controller != nil, shouldCompose, let canvas = ensureCanvas(width: update.width, height: update.height) else { return }
        lastComposed = .now
        CVPixelBufferLockBaseAddress(canvas, [])
        defer { CVPixelBufferUnlockBaseAddress(canvas, []) }
        let base = CVPixelBufferGetBaseAddress(canvas)!
        let rowBytes = CVPixelBufferGetBytesPerRow(canvas)
        let cw = CVPixelBufferGetWidth(canvas), ch = CVPixelBufferGetHeight(canvas)
        for rect in update.rects {
            let x0 = Int(CGFloat(rect.x) * scale), y0 = Int(CGFloat(rect.y) * scale)
            let x1 = min(cw, Int(ceil(CGFloat(rect.x + rect.width) * scale)))
            let y1 = min(ch, Int(ceil(CGFloat(rect.y + rect.height) * scale)))
            guard x1 > x0, y1 > y0 else { continue }
            rect.pixels.withUnsafeBytes { bytes in
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: bytes.baseAddress!),
                    height: vImagePixelCount(rect.height), width: vImagePixelCount(rect.width), rowBytes: rect.width * 4
                )
                var dest = vImage_Buffer(
                    data: base + y0 * rowBytes + x0 * 4,
                    height: vImagePixelCount(y1 - y0), width: vImagePixelCount(x1 - x0), rowBytes: rowBytes
                )
                _ = vImageScale_ARGB8888(&source, &dest, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        dirty = true
    }

    /// One High Performance tile, converted from 4:4:4 YCbCr and scaled into its strip of the canvas.
    func tile(_ pixelBuffer: CVPixelBuffer, row: Int, canvasWidth: Int, canvasHeight: Int) {
        if row == 0 {
            composingFrame = controller != nil && shouldCompose
            if composingFrame { lastComposed = .now }
        }
        guard composingFrame, let transfer, let canvas = ensureCanvas(width: canvasWidth, height: canvasHeight) else { return }
        let tileHeight = CVPixelBufferGetHeight(pixelBuffer)
        let cw = CVPixelBufferGetWidth(canvas), ch = CVPixelBufferGetHeight(canvas)
        let y0 = Int(CGFloat(row) * scale)
        let stripHeight = min(ch - y0, Int(ceil(CGFloat(tileHeight) * scale)))
        guard stripHeight > 0 else { return }
        var strip: CVPixelBuffer?
        CVPixelBufferCreate(nil, cw, stripHeight, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &strip)
        guard let strip, VTPixelTransferSessionTransferImage(transfer, from: pixelBuffer, to: strip) == noErr else { return }
        CVPixelBufferLockBaseAddress(strip, .readOnly)
        CVPixelBufferLockBaseAddress(canvas, [])
        defer {
            CVPixelBufferUnlockBaseAddress(canvas, [])
            CVPixelBufferUnlockBaseAddress(strip, .readOnly)
        }
        var source = vImage_Buffer(
            data: CVPixelBufferGetBaseAddress(strip), height: vImagePixelCount(stripHeight),
            width: vImagePixelCount(cw), rowBytes: CVPixelBufferGetBytesPerRow(strip)
        )
        let rowBytes = CVPixelBufferGetBytesPerRow(canvas)
        var dest = vImage_Buffer(
            data: CVPixelBufferGetBaseAddress(canvas)! + y0 * rowBytes, height: vImagePixelCount(stripHeight),
            width: vImagePixelCount(cw), rowBytes: rowBytes
        )
        _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
        dirty = true
    }

    /// Sends the canvas to the PiP layer: often while PiP is showing, a trickle otherwise so it can start instantly.
    private func startPump() {
        pump?.cancel()
        pump = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(for: self.isActive ? .milliseconds(33) : .milliseconds(500))
                self.enqueueIfNeeded()
            }
        }
    }

    private func enqueueIfNeeded() {
        guard dirty, let canvas, let pool else { return }
        dirty = false
        guard var frame = try? pool.makeMutablePixelBuffer() else { return }
        CVPixelBufferLockBaseAddress(canvas, .readOnly)
        frame.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first else { return }
            var source = vImage_Buffer(
                data: CVPixelBufferGetBaseAddress(canvas), height: vImagePixelCount(CVPixelBufferGetHeight(canvas)),
                width: vImagePixelCount(CVPixelBufferGetWidth(canvas)), rowBytes: CVPixelBufferGetBytesPerRow(canvas)
            )
            var dest = vImage_Buffer(
                data: plane.bytes.baseAddress, height: source.height, width: source.width, rowBytes: plane.properties.bytesPerRow
            )
            _ = vImageCopyBuffer(&source, &dest, 4, vImage_Flags(kvImageNoFlags))
        }
        CVPixelBufferUnlockBaseAddress(canvas, .readOnly)
        var sample = CMReadySampleBuffer(
            pixelBuffer: CVReadOnlyPixelBuffer(frame), presentationTimeStamp: synchronizer.currentTime()
        )
        sample.sampleAttachments.displayImmediately = true
        switch receiver.enqueueImmediately(CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(sample)) {
        case .cancelledDueToFlushRequiredToResume, .cancelledDueToError:
            receiver.flush()
            dirty = true
        case .enqueued, .enqueuedWithDecodeFailures, .cancelledDueToFlush:
            break
        @unknown default:
            break
        }
    }

    // MARK: AVPictureInPictureSampleBufferPlaybackDelegate

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {}

    // MARK: AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = true
            dirty = true
            onStart?()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { isActive = false }
    }
}
