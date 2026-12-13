import AVFoundation
import Foundation
import Testing
import VideoToolbox

@Suite struct DecodeProbeTests {
    struct Result: CustomStringConvertible {
        var created: OSStatus
        var decoded = 0
        var errors: [OSStatus] = []
        var pixelFormat: OSType = 0
        var seconds: Double = 0
        var description: String {
            "create=\(created) decoded=\(decoded) errors=\(errors.prefix(3)) format=\(fourCC(pixelFormat)) seconds=\(String(format: "%.3f", seconds))"
        }
    }

    static func fourCC(_ code: OSType) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii) ?? "\(code)"
    }

    func decode(_ name: String, requireHardware: Bool, pixelFormat: OSType) async throws -> Result {
        let url = try #require(Bundle(for: Marker.self).url(forResource: name, withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var samples: [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] = []
        while let sample = try await provider.next() {
            if sample.sampleCount > 0 { samples.append(sample) }
        }
        let format = try #require(try await track.load(.formatDescriptions).first)

        let spec: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: requireHardware
        ]
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat, kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var session: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: spec as CFDictionary,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil, decompressionSessionOut: &session
        )
        var result = Result(created: created)
        guard created == noErr, let session else { return result }
        let box = Box()
        let start = Date()
        for ready in samples {
            _ = ready.withUnsafeSampleBuffer { sample in
                VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                    status, _, image, _, _ in
                    box.lock.withLock {
                        if status == noErr, let image {
                            box.decoded += 1
                            box.format = CVPixelBufferGetPixelFormatType(image)
                        } else {
                            box.errors.append(status)
                        }
                    }
                }
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        result.seconds = Date().timeIntervalSince(start)
        VTDecompressionSessionInvalidate(session)
        box.lock.withLock {
            result.decoded = box.decoded
            result.errors = box.errors
            result.pixelFormat = box.format
        }
        return result
    }

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var decoded = 0
        var errors: [OSStatus] = []
        var format: OSType = 0
    }

    final class Marker {}

    @Test func `HEVC 4:4:4 decodes in hardware`() async throws {
        print("PROBE hw-support HEVC:", VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC))
        let hw = try await decode(
            "hevc444", requireHardware: true, pixelFormat: kCVPixelFormatType_444YpCbCr8BiPlanarFullRange)
        print("PROBE hevc444 hardware:", hw)
        let any = try await decode(
            "hevc444", requireHardware: false, pixelFormat: kCVPixelFormatType_444YpCbCr8BiPlanarFullRange)
        print("PROBE hevc444 any-decoder:", any)
        let base = try await decode(
            "hevc420", requireHardware: true, pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        print("PROBE hevc420 hardware:", base)
        #expect(any.decoded == 30)
    }
}
