import CoreImage
import Foundation
import RoostKit
import os

nonisolated struct BenchMode: Sendable {
    let path: String
    let host: String?
    let clicks: Int
    let idleSeconds: Double

    static let current: BenchMode? = {
        let defaults = UserDefaults.standard
        guard let path = defaults.string(forKey: "RoostBench"), path == "hp" || path == "vnc" else { return nil }
        let clicks = defaults.integer(forKey: "RoostBenchClicks")
        let idle = defaults.double(forKey: "RoostBenchIdle")
        return BenchMode(
            path: path, host: defaults.string(forKey: "RoostBenchHost"), clicks: clicks > 0 ? clicks : 40,
            idleSeconds: idle > 0 ? idle : 10)
    }()

    static let logger = Logger(subsystem: "com.maderastudios.roost", category: "bench")

    static func trace(_ line: String) {
        logger.notice("\(line, privacy: .public)")
        let folder = URL.documentsDirectory.appending(path: "bench")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "trace.log")
        let entry = Data("\(Date.now.formatted(.iso8601)) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: entry)
        } else {
            try? entry.write(to: file)
        }
    }

    private static let imageContext = CIContext()

    static func dump(_ tiles: [RemoteDisplay.Tile], label: String) {
        let folder = URL.documentsDirectory.appending(path: "bench/tiles")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = label.split(separator: " ").prefix(2).joined(separator: "-")
        for tile in tiles {
            tile.pixelBuffer.withUnsafeBuffer { buffer in
                let image = CIImage(cvPixelBuffer: buffer)
                let file = folder.appending(path: "\(stamp)-row\(tile.row).png")
                try? imageContext.writePNGRepresentation(
                    of: image, to: file, format: .RGBA8,
                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            }
        }
    }

    static func save(_ report: BenchReport) {
        let folder = URL.documentsDirectory.appending(path: "bench")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacing(":", with: "")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report) else { return }
        try? data.write(to: folder.appending(path: "\(report.path)-\(stamp).json"))
    }
}
