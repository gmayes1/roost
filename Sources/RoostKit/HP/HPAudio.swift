import AVFoundation

/// Decodes the host's AAC-ELD+SBR packets (48 kHz stereo, 480-sample frames, spec §6) to float PCM.
public final class HPAudioDecoder {
    public enum Failure: Error { case format, converter }

    /// MPEG-4 ES descriptor carrying the AudioSpecificConfig `f8 e6 51 32 e0 00` (spec §6).
    static let magicCookie: [UInt8] = [
        0x03, 0x80, 0x80, 0x80, 0x26, 0x00, 0x00, 0x00, 0x04, 0x80, 0x80, 0x80, 0x18, 0x40, 0x14, 0x00,
        0x18, 0x00, 0x00, 0x01, 0x38, 0x80, 0x00, 0x00, 0x00, 0x05, 0x80, 0x80, 0x80, 0x06, 0xf8, 0xe6,
        0x51, 0x32, 0xe0, 0x00, 0x06, 0x80, 0x80, 0x80, 0x01, 0x02,
    ]

    public let outputFormat: AVAudioFormat
    private let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    public init() throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatMPEG4AAC_ELD_SBR, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 480, mBytesPerFrame: 0,
            mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0
        )
        guard let input = AVAudioFormat(streamDescription: &description),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false) else {
            throw Failure.format
        }
        input.magicCookie = Data(Self.magicCookie)
        guard let converter = AVAudioConverter(from: input, to: output) else { throw Failure.converter }
        converter.magicCookie = Data(Self.magicCookie)
        inputFormat = input
        outputFormat = output
        self.converter = converter
    }

    /// Decodes one RTP payload (one raw access unit). Returns nil if the packet doesn't decode.
    public func decode(_ packet: [UInt8]) -> AVAudioPCMBuffer? {
        guard !packet.isEmpty,
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 480) else { return nil }
        let compressed = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: 1, maximumPacketSize: max(packet.count, 1))
        packet.withUnsafeBytes { compressed.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return compressed
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }
}

/// Plays decoded host audio with a short jitter buffer.
@MainActor
public final class HPAudioPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let decoder: HPAudioDecoder
    private var queued = 0
    public private(set) var isPlaying = false
    private let primeBuffers = 4
    private let maxQueued = 10

    public init() throws {
        decoder = try HPAudioDecoder()
        engine.attach(node)
        try engine.connectNode(node, to: engine.mainMixerNode, format: decoder.outputFormat)
    }

    /// Queues one RTP payload; drops it when the queue is already full to keep latency bounded.
    public func enqueue(_ packet: [UInt8]) {
        guard queued < maxQueued, let buffer = decoder.decode(packet) else { return }
        queued += 1
        node.scheduleBuffer(buffer) { [weak self] in
            Task { @MainActor in self?.queued -= 1 }
        }
        if !isPlaying, queued >= primeBuffers {
            do {
                try engine.start()
                try node.playAudio()
                isPlaying = true
            } catch {
                isPlaying = false
            }
        }
    }

    public func stop() {
        node.stop()
        engine.stop()
        isPlaying = false
        queued = 0
    }
}
