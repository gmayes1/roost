import AVFoundation
import Testing

@testable import RoostKit

@Suite struct HPAudioTests {
    @Test func `Silent access unit decodes to 480 stereo zeros`() throws {
        let decoder = try HPAudioDecoder()
        var frames = 0
        var peak: Float = 0
        for _ in 0..<4 {
            guard let buffer = decoder.decode([0, 0, 0, 0]) else { continue }
            #expect(buffer.format.channelCount == 2)
            frames += Int(buffer.frameLength)
            for channel in 0..<2 {
                let samples = UnsafeBufferPointer(
                    start: buffer.floatChannelData![channel], count: Int(buffer.frameLength))
                peak = max(peak, samples.map(abs).max() ?? 0)
            }
        }
        #expect(frames > 0 && frames <= 4 * 480, "\(frames)")
        #expect(peak == 0)
    }

    @MainActor
    @Test func `Player starts after priming and stops`() throws {
        let player = try HPAudioPlayer()
        for _ in 0..<3 { player.enqueue([0, 0, 0, 0]) }
        #expect(!player.isPlaying)
        for _ in 0..<5 { player.enqueue([0, 0, 0, 0]) }
        #expect(player.isPlaying)
        player.stop()
        #expect(!player.isPlaying)
    }
}
