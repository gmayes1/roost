import CoreGraphics
import Observation
import RoostKit
import SwiftUI
import UIKit

struct SessionError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

@Observable
final class SessionModel: Identifiable {
    enum Phase: Equatable {
        case connecting
        case connected
        case reconnecting
        case disconnected
    }

    let id = UUID()
    let title: String
    private(set) var phase: Phase = .connecting
    private(set) var hasFrame = false
    private(set) var cursor: RemoteCursor?
    private(set) var revision = 0
    @ObservationIgnored let display: RemoteDisplay?
    private(set) var remoteSize = CGSize(width: 1, height: 1)
    private(set) var remoteName = ""
    private(set) var remoteClipboard: String?
    private(set) var canResize = false
    @ObservationIgnored private var originalSize: CGSize?
    var pointer = CGPoint.zero
    var error: SessionError?

    @ObservationIgnored private let address: String
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private let username: String
    @ObservationIgnored private let password: String
    @ObservationIgnored private var session: RFBSession?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var inputQueue: [@Sendable (RFBSession) async -> Void] = []
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var everConnected = false
    @ObservationIgnored private var userClosed = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(title: String, address: String, port: UInt16, username: String, password: String) {
        self.title = title
        self.address = address
        self.port = port
        self.username = username
        self.password = password
        display = try? RemoteDisplay()
    }

    func connect() {
        phase = .connecting
        guard display != nil else {
            fail("This iPhone doesn't support Metal 4, which Roost uses to draw the Mac's screen.")
            return
        }
        open()
    }

    private func open() {
        canResize = false
        let restore = originalSize.map { (width: Int($0.width), height: Int($0.height)) }
        let session = RFBSession(
            host: address, port: port,
            credentials: RFBCredentials(username: username, password: password),
            originalSize: restore
        )
        self.session = session
        listener?.cancel()
        listener = Task { [weak self] in
            do {
                try await session.start()
            } catch {
                self?.connectionLost(error.localizedDescription)
                return
            }
            for await event in session.events {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    func disconnect() {
        userClosed = true
        listener?.cancel()
        let session = session
        self.session = nil
        phase = .disconnected
        Task { await session?.stop() }
        endBackgroundTask()
    }

    // MARK: Staying signed in

    /// The first connection failing is reported; later drops retry quietly, and wait for the app to be active.
    private func connectionLost(_ reason: String) {
        session = nil
        guard !userClosed else { return }
        guard everConnected else {
            fail(reason)
            return
        }
        phase = .reconnecting
        guard isActive else { return }
        guard attempts < 3 else {
            fail(reason)
            return
        }
        attempts += 1
        let delay = Double(attempts)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.isActive, !self.userClosed, self.session == nil else { return }
            self.open()
        }
    }

    func sceneChanged(_ scene: ScenePhase) {
        switch scene {
        case .background:
            isActive = false
            guard session != nil, backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Keep Mac session") { [weak self] in
                self?.suspend()
            }
        case .active:
            isActive = true
            endBackgroundTask()
            if session == nil, everConnected, !userClosed {
                attempts = 0
                phase = .reconnecting
                open()
            }
        default:
            break
        }
    }

    /// Background time is running out: close cleanly, restoring the Mac's resolution, and reconnect on return.
    private func suspend() {
        let session = session
        self.session = nil
        listener?.cancel()
        phase = .reconnecting
        Task { [weak self] in
            await session?.stop()
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func handle(_ event: RFBEvent) {
        switch event {
        case .resizeSupported:
            canResize = true
        case .resizeRefused:
            canResize = false
        case .connected(let name, let width, let height):
            if originalSize == nil { originalSize = CGSize(width: width, height: height) }
            remoteName = name
            remoteSize = CGSize(width: width, height: height)
            if !everConnected { pointer = CGPoint(x: width / 2, y: height / 2) }
            everConnected = true
            attempts = 0
            phase = .connected
        case .update(let update):
            display?.apply(update)
            remoteSize = CGSize(width: update.width, height: update.height)
            hasFrame = true
            revision += 1
        case .cursor(let cursor):
            display?.setCursor(cursor)
            self.cursor = cursor
            revision += 1
        case .clipboard(let text):
            remoteClipboard = text
        case .bell:
            break
        case .disconnected(let reason):
            if let reason { connectionLost(reason) }
        }
    }

    private func fail(_ message: String) {
        let title = phase == .connected ? "Disconnected" : "Can't Connect"
        phase = .disconnected
        error = SessionError(title: title, message: message)
    }

    // MARK: Input, delivered in order

    private func send(_ action: @escaping @Sendable (RFBSession) async -> Void) {
        inputQueue.append(action)
        guard !draining, let session else { return }
        draining = true
        Task {
            while !inputQueue.isEmpty {
                let next = inputQueue.removeFirst()
                await next(session)
            }
            draining = false
        }
    }

    func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, point.x), remoteSize.width - 1), y: min(max(0, point.y), remoteSize.height - 1))
    }

    func move(to point: CGPoint) {
        let p = clamp(point)
        pointer = p
        send { await $0.movePointer(to: p) }
    }

    func click(at point: CGPoint, button: RFBSession.MouseButton = .left, count: Int = 1) {
        let p = clamp(point)
        pointer = p
        send { await $0.click(button, at: p, count: count) }
    }

    func press(at point: CGPoint) {
        let p = clamp(point)
        pointer = p
        send { await $0.press(.left, at: p) }
    }

    func release(at point: CGPoint) {
        let p = clamp(point)
        pointer = p
        send { await $0.release(.left, at: p) }
    }

    func scroll(dx: Int, dy: Int) {
        let p = pointer
        send { await $0.scroll(dx: dx, dy: dy, at: p) }
    }

    func type(_ text: String, modifiers: [UInt32] = []) {
        send { await $0.type(text, modifiers: modifiers) }
    }

    func tap(_ keysym: UInt32, modifiers: [UInt32] = []) {
        send { await $0.tap(keysym, modifiers: modifiers) }
    }

    /// Asks the Mac to reshape its screen to `aspect` (width / height), keeping its original height.
    func matchDesktop(aspect: CGFloat) {
        guard canResize, let original = originalSize, aspect > 0 else { return }
        let height = Int(original.height)
        var width = Int((CGFloat(height) * aspect).rounded())
        width -= width % 2
        let requested = width
        send { await $0.requestDesktopSize(width: requested, height: height) }
    }

    func restoreDesktop() {
        send { await $0.restoreDesktopSize() }
    }

    func refresh() {
        send { await $0.refresh() }
    }

    func sendClipboard(_ text: String) {
        send { await $0.sendClipboard(text) }
    }
}
