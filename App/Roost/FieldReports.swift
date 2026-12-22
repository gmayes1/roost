import Foundation
import MetricKit
import RoostKit
import os

actor FieldReports {
    static let shared = FieldReports()
    static let sessionDomain = "com.maderastudios.roost.session"

    private static let keptFiles = 30
    private static let recoveryLogLimit: UInt64 = 1 << 20
    private static let logger = Logger(subsystem: "com.maderastudios.roost", category: "field")

    private struct RecoveryLine: Encodable {
        let time: Date
        let milliseconds: Int
        let requests: Int
        let reason: String
        let restartedDecoder: Bool
    }

    private let manager = MetricManager(enabledStateReportingDomains: [StateReportingDomain(rawValue: sessionDomain)])
    private let folder = URL.applicationSupportDirectory.appending(path: "FieldReports")
    private var started = false

    func collect() async {
        guard !started else { return }
        started = true
        let manager = manager
        await withDiscardingTaskGroup { group in
            group.addTask { for await report in manager.metricReports { await self.save(report, kind: "metrics") } }
            group.addTask {
                for await report in manager.diagnosticReports { await self.save(report, kind: "diagnostic") }
            }
        }
    }

    func note(_ recovery: HPKeyframeRecovery) {
        let milliseconds = Int((recovery.duration * 1000).rounded())
        Self.logger.notice(
            "keyframe after \(milliseconds) ms, \(recovery.requests) requests, reason \(recovery.reason.rawValue, privacy: .public)"
        )
        let line = RecoveryLine(
            time: .now, milliseconds: milliseconds, requests: recovery.requests, reason: recovery.reason.rawValue,
            restartedDecoder: recovery.restartedDecoder)
        do {
            var data = try encoder(pretty: false).encode(line)
            data.append(0x0A)
            try prepareFolder()
            try append(data, to: folder.appending(path: "keyframes.jsonl"))
        } catch {
            Self.logger.error("keyframe log failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func files() -> [URL] {
        let found = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return (found ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func save(_ report: some Encodable, kind: String) {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
            .replacing(":", with: "")
        do {
            let encoder = encoder(pretty: true)
            encoder.userInfo[MetricReport.encodingFormatKey] = MetricReport.EncodingFormat.byStateReportingDomain
            try prepareFolder()
            try encoder.encode(report).write(to: folder.appending(path: "\(kind)-\(stamp).json"), options: .atomic)
            Self.logger.notice("saved a \(kind, privacy: .public) report")
            prune(kind)
        } catch {
            Self.logger.error("report failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func prune(_ kind: String) {
        for file in files().filter({ $0.lastPathComponent.hasPrefix(kind) }).dropFirst(Self.keptFiles) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func append(_ data: Data, to file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else {
            try data.write(to: file)
            return
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        if try handle.seekToEnd() > Self.recoveryLogLimit { try handle.truncate(atOffset: 0) }
        try handle.write(contentsOf: data)
    }

    private func encoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
