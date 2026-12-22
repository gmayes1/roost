import ActivityKit
import Foundation
import StateReporting
import os

@ReportableMetadata
nonisolated struct StreamMetadata: Sendable {
    let scale: Double
}

@MainActor
final class SessionPresence {
    private static let logger = Logger(subsystem: "com.maderastudios.roost", category: "presence")
    private static let reporter = StateReporter<Never, StreamMetadata>.reporter(
        for: FieldReports.sessionDomain, volatileMetadata: StreamMetadata.self)

    private var activity: String?
    private var since: Date?
    private var shown: SessionAttributes.ContentState?
    private var pending: Task<Void, Never>?

    static func endOrphans() {
        let orphans = Activity<SessionAttributes>.activities.map(\.id)
        Task { for id in orphans { await end(id) } }
    }

    @concurrent
    private nonisolated static func update(_ id: String, to state: SessionAttributes.ContentState) async {
        let activity = Activity<SessionAttributes>.activities.first { $0.id == id }
        await activity?.update(ActivityContent(state: state, staleDate: nil))
    }

    @concurrent
    private nonisolated static func end(_ id: String) async {
        let activity = Activity<SessionAttributes>.activities.first { $0.id == id }
        await activity?.end(nil, dismissalPolicy: .immediate)
    }

    func show(_ status: SessionAttributes.Status, macName: String, highPerformance: Bool, scale: Double) {
        let label =
            switch status {
            case .connected: highPerformance ? "highPerformance" : "standard"
            case .reconnecting: "reconnecting"
            case .paused: "paused"
            }
        Self.reporter.reportTransition(
            to: label, volatileMetadata: highPerformance ? StreamMetadata(scale: scale) : nil)
        guard status == .connected || activity != nil else { return }
        let start = since ?? .now
        since = start
        let state = SessionAttributes.ContentState(status: status, highPerformance: highPerformance, since: start)
        guard state != shown else { return }
        if let activity {
            shown = state
            enqueue { await Self.update(activity, to: state) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(
                attributes: SessionAttributes(macName: macName), content: ActivityContent(state: state, staleDate: nil)
            ).id
            shown = state
        } catch {
            Self.logger.error("Live Activity didn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    func end() {
        Self.reporter.reportTransition(to: nil)
        since = nil
        shown = nil
        guard let activity else { return }
        self.activity = nil
        enqueue { await Self.end(activity) }
    }

    func settle() async {
        await pending?.value
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            await work()
        }
    }
}
