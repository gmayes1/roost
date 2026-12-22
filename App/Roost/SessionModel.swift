import AVFoundation
import CoreGraphics
import Network
import Observation
import RoostKit
import SwiftUI
import UIKit

enum Backend: Sendable {
    case vnc(RFBSession)
    case hp(HPSession)

    func move(_ p: CGPoint) async {
        switch self {
        case .vnc(let s): await s.movePointer(to: p)
        case .hp(let s): await s.movePointer(to: p)
        }
    }

    func click(_ button: RFBSession.MouseButton, at p: CGPoint, count: Int) async {
        switch self {
        case .vnc(let s): await s.click(button, at: p, count: count)
        case .hp(let s):
            let hpButton: HPPointerButtons = button == .right ? .right : button == .middle ? .middle : .left
            for _ in 0..<count { await s.click(hpButton, at: p) }
        }
    }

    func press(_ p: CGPoint) async {
        switch self {
        case .vnc(let s): await s.press(.left, at: p)
        case .hp(let s): await s.press(.left, at: p)
        }
    }

    func release(_ p: CGPoint) async {
        switch self {
        case .vnc(let s): await s.release(.left, at: p)
        case .hp(let s): await s.release(.left, at: p)
        }
    }

    func scroll(dx: Int, dy: Int, at p: CGPoint) async {
        switch self {
        case .vnc(let s): await s.scroll(dx: dx, dy: dy, at: p)
        case .hp(let s): if dy != 0 { await s.scroll(dy: dy) }
        }
    }

    func type(_ text: String, modifiers: [UInt32]) async {
        switch self {
        case .vnc(let s): await s.type(text, modifiers: modifiers)
        case .hp(let s): await s.type(text, modifiers: modifiers)
        }
    }

    func key(_ keysym: UInt32, down: Bool) async {
        switch self {
        case .vnc(let s): await s.key(keysym, down: down)
        case .hp(let s): await s.key(keysym, down: down)
        }
    }

    func tap(_ keysym: UInt32, modifiers: [UInt32]) async {
        switch self {
        case .vnc(let s): await s.tap(keysym, modifiers: modifiers)
        case .hp(let s): await s.tap(keysym, modifiers: modifiers)
        }
    }

    func sendClipboard(_ text: String) async {
        switch self {
        case .vnc(let s): await s.sendClipboard(text)
        case .hp(let s): await s.sendClipboard(text)
        }
    }

    func stop() async {
        switch self {
        case .vnc(let s): await s.stop()
        case .hp(let s): await s.stop()
        }
    }
}

struct SessionError: Identifiable, Equatable {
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
    private(set) var phase: Phase = .connecting {
        didSet { if phase != oldValue { publishPresence() } }
    }
    private(set) var hasFrame = false
    @ObservationIgnored private(set) var cursor: RemoteCursor?
    @ObservationIgnored let display: RemoteDisplay?
    @ObservationIgnored let framing = Viewport()
    private(set) var remoteSize = CGSize(width: 1, height: 1) {
        didSet { framing.setRemote(remoteSize) }
    }
    private(set) var remoteName = ""
    private(set) var remoteClipboard: String?
    private(set) var canResize = false
    @ObservationIgnored private var originalSize: CGSize?
    @ObservationIgnored var pointer = CGPoint.zero {
        didSet { framing.setPointer(pointer) }
    }
    var error: SessionError?

    @ObservationIgnored private let address: String
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private let username: String
    @ObservationIgnored private let password: String
    @ObservationIgnored private var session: Backend?
    private(set) var wantsHighPerformance: Bool
    @ObservationIgnored var onHighPerformanceChange: ((Bool) -> Void)?
    @ObservationIgnored private var useHighPerformance: Bool
    @ObservationIgnored private var audio: HPAudioPlayer?
    @ObservationIgnored private var viewport = CGSize(width: 951, height: 669)
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    private(set) var isHighPerformance = false {
        didSet { if isHighPerformance != oldValue { publishPresence() } }
    }
    private(set) var fallbackReason: String?
    private(set) var framesPerSecond = 0
    private(set) var linkStats: HPLinkStats?
    @ObservationIgnored private var governor = HPQualityGovernor()
    private(set) var streamScale = 2.0 {
        didSet { if streamScale != oldValue { publishPresence() } }
    }
    @ObservationIgnored private let presence = SessionPresence()
    @ObservationIgnored private var isSuspended = false
    private(set) var stage = ""
    var stickyModifiers: [UInt32] = []
    private(set) var clickCount = 0
    private(set) var pressCount = 0
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored let pictureInPicture = PictureInPicture()
    @ObservationIgnored private var pathWatcher: Task<Void, Never>?
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private var meter: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var inputQueue: [@Sendable (Backend) async -> Void] = []
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var everConnected = false
    @ObservationIgnored private var userClosed = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var dialAddress: String
    @ObservationIgnored private var resolving: Task<Void, Never>?
    @ObservationIgnored private var networkDeadline: Date?
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    @ObservationIgnored private let bench: BenchMode?
    @ObservationIgnored private let probe: PatternProbe?
    @ObservationIgnored private var benchTask: Task<Void, Never>?

    init(
        title: String, address: String, port: UInt16, username: String, password: String, highPerformance: Bool,
        bench: BenchMode? = nil
    ) {
        self.bench = bench
        probe = bench.map { _ in PatternProbe() }
        self.title = title
        wantsHighPerformance = highPerformance
        useHighPerformance = highPerformance
        self.address = address
        dialAddress = address
        self.port = port
        self.username = username
        self.password = password
        display = try? RemoteDisplay()
        display?.setCursor(.dot)
        display?.sharpensUpscaling = Preferences.bool(Preferences.sharpenPicture)
        display?.attachProbe(probe)
        pictureInPicture.onStart = { [weak self] in self?.refresh() }
        display?.onLostUpdates { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    func connect() {
        phase = .connecting
        guard display != nil else {
            fail("This iPhone doesn't support Metal 4, which Roost uses to draw the Mac's screen.")
            return
        }
        networkDeadline = nil
        open()
        startMeter()
        watchNetwork()
    }

    private func watchNetwork() {
        pathWatcher?.cancel()
        pathWatcher = Task { [weak self] in
            var wasSatisfied = true
            for await path in NWPathMonitor() {
                guard let self, !Task.isCancelled else { return }
                let satisfied = path.status == .satisfied
                defer { wasSatisfied = satisfied }
                guard satisfied != wasSatisfied, self.everConnected, !self.userClosed else { continue }
                if !satisfied {
                    self.listener?.cancel()
                    let old = self.session
                    self.session = nil
                    self.phase = .reconnecting
                    Task { await old?.stop() }
                } else if self.session == nil, self.isActive {
                    self.attempts = 0
                    self.open()
                }
            }
        }
    }

    private func publishPresence() {
        let status: SessionAttributes.Status
        switch phase {
        case .connected: status = .connected
        case .reconnecting: status = isSuspended ? .paused : .reconnecting
        case .connecting: return
        case .disconnected:
            presence.end()
            return
        }
        presence.show(status, macName: title, highPerformance: isHighPerformance, scale: streamScale)
    }

    func takeStickyModifiers() -> [UInt32] {
        let held = stickyModifiers
        if !held.isEmpty { stickyModifiers = [] }
        return held
    }

    subscript(sticky keysym: UInt32) -> Bool {
        get { stickyModifiers.contains(keysym) }
        set { if newValue != stickyModifiers.contains(keysym) { toggleSticky(keysym) } }
    }

    func toggleSticky(_ keysym: UInt32) {
        if stickyModifiers.contains(keysym) {
            stickyModifiers.removeAll { $0 == keysym }
        } else {
            stickyModifiers.append(keysym)
        }
    }

    func close() {
        benchTask?.cancel()
        disconnect()
        onClose?()
    }

    private func startMeter() {
        meter?.cancel()
        meter = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.framesPerSecond = self.frameCount
                self.frameCount = 0
            }
        }
    }

    private func open() {
        canResize = false
        listener?.cancel()
        resolving?.cancel()
        resolving = Task { [weak self] in
            guard let self else { return }
            let host = await HostResolver.address(for: self.address, named: self.title)
            guard !Task.isCancelled, !self.userClosed else { return }
            self.dialAddress = host
            if self.useHighPerformance {
                self.openHighPerformance()
            } else {
                self.openVNC()
            }
        }
    }

    private func openVNC() {
        isHighPerformance = false
        stage = fallbackReason == nil ? "Connecting to \(title)…" : "Using standard Screen Sharing…"
        let restore = originalSize.map { (width: Int($0.width), height: Int($0.height)) }
        let session = RFBSession(
            host: dialAddress, port: port,
            credentials: RFBCredentials(username: username, password: password),
            originalSize: restore,
            display: display
        )
        self.session = .vnc(session)
        listener = Task { [weak self] in
            do {
                try await session.start()
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, !self.userClosed else { return }
                if isNetworkUnavailable(error) {
                    self.waitForNetwork(error.localizedDescription)
                } else {
                    self.connectionLost(error.localizedDescription)
                }
                return
            }
            for await event in session.events {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    private func openHighPerformance() {
        isHighPerformance = true
        linkStats = nil
        stage = "Starting High Performance…"
        let logical = Self.logicalSize(for: viewport)
        let session: HPSession
        do {
            session = try HPSession(
                host: dialAddress, port: port,
                credentials: RFBCredentials(username: username, password: password),
                logicalWidth: logical.width, logicalHeight: logical.height, scale: streamScale,
                display: display
            )
        } catch {
            fallBackToVNC(error.localizedDescription)
            return
        }
        self.session = .hp(session)
        if audio == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
            audio = try? HPAudioPlayer()
        }
        listener = Task { [weak self] in
            do {
                try await session.start()
            } catch is CancellationError {
                return
            } catch HPSessionError.loginFailed {
                guard !Task.isCancelled else { return }
                self?.connectionLost(HPSessionError.loginFailed.localizedDescription)
                return
            } catch {
                guard let self, !Task.isCancelled, !self.userClosed else { return }
                if isNetworkUnavailable(error) {
                    self.waitForNetwork(error.localizedDescription)
                } else if self.everConnected {
                    self.connectionLost(error.localizedDescription)
                } else {
                    self.fallBackToVNC(error.localizedDescription)
                }
                return
            }
            await self?.listen(to: session)
        }
    }

    private func isCurrent(_ session: HPSession) -> Bool {
        guard case .hp(let current) = self.session else { return false }
        return current === session
    }

    private func listen(to session: HPSession) async {
        await withDiscardingTaskGroup { group in
            group.addTask { [weak self] in
                for await batch in session.pictures { await self?.show(batch, from: session) }
            }
            for await event in session.events where isCurrent(session) { handle(event) }
            group.cancelAll()
        }
    }

    func setHighPerformance(_ on: Bool) {
        wantsHighPerformance = on
        onHighPerformanceChange?(on)
        useHighPerformance = on
        fallbackReason = nil
        listener?.cancel()
        let old = session
        session = nil
        hasFrame = false
        phase = everConnected ? .reconnecting : .connecting
        Task {
            await old?.stop()
            self.open()
        }
    }

    private func fallBackToVNC(_ reason: String) {
        guard !userClosed else { return }
        fallbackReason = reason
        useHighPerformance = false
        session = nil
        openVNC()
    }

    static func logicalSize(for points: CGSize) -> (width: Int, height: Int) {
        var w = max(points.width, 640)
        var h = max(points.height, 360)
        let fit = min(1920 / w, 1080 / h, 1)
        w *= fit
        h *= fit
        return (Int(w) & ~1, Int(h) & ~1)
    }

    func viewportChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != viewport else { return }
        viewport = size
        guard case .hp(let session) = session, phase == .connected else { return }
        resizeTask?.cancel()
        let logical = Self.logicalSize(for: size)
        resizeTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await session.resize(logicalWidth: logical.width, logicalHeight: logical.height, scale: self.streamScale)
        }
    }

    func disconnect() {
        userClosed = true
        resolving?.cancel()
        meter?.cancel()
        pathWatcher?.cancel()
        pictureInPicture.stop()
        listener?.cancel()
        let session = session
        self.session = nil
        phase = .disconnected
        Task { await session?.stop() }
        endBackgroundTask()
    }

    private func waitForNetwork(_ reason: String) {
        session = nil
        guard !userClosed else { return }
        let deadline = networkDeadline ?? .now + 45
        networkDeadline = deadline
        guard Date.now < deadline else {
            networkDeadline = nil
            fail(reason)
            return
        }
        phase = everConnected ? .reconnecting : .connecting
        stage = "Waiting for the network…"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !self.userClosed, self.session == nil, self.phase != .disconnected else { return }
            self.open()
        }
    }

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
        if scene == .background {
            display?.suspend()
        } else if display?.resume() == true {
            refresh()
        }
        switch scene {
        case .background:
            guard !pictureInPicture.isActive else { return }
            isActive = false
            guard session != nil, backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Keep Mac session") { [weak self] in
                self?.suspend()
            }
        case .active:
            isActive = true
            isSuspended = false
            endBackgroundTask()
            if session == nil, everConnected, !userClosed {
                attempts = 0
                phase = .reconnecting
                publishPresence()
                open()
            }
        default:
            break
        }
    }

    private func suspend() {
        let session = session
        self.session = nil
        listener?.cancel()
        isSuspended = true
        phase = .reconnecting
        publishPresence()
        Task { [weak self] in
            await self?.presence.settle()
            await session?.stop()
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func startBenchIfNeeded() {
        guard let bench, let probe, benchTask == nil else { return }
        let path = isHighPerformance ? "hp" : "vnc"
        let note = path == bench.path ? "duo" : "duo, fell back from \(bench.path)"
        BenchMode.trace("connected path=\(path) requested=\(bench.path) size=\(remoteSize)")
        benchTask = Task { [weak self] in
            let input = BenchInput(
                press: { point in await MainActor.run { self?.send { await $0.press(point) } } },
                release: { point in await MainActor.run { self?.send { await $0.release(point) } } })
            let report = await BenchRunner.run(
                probe: probe, path: path, note: note, clicks: bench.clicks, idleSeconds: bench.idleSeconds,
                input: input,
                log: { line in
                    BenchMode.trace(line)
                    if line.contains("miss cells") { BenchMode.dump(probe.latestTiles, label: line) }
                })
            guard let self else { return }
            if let report {
                BenchMode.save(report)
                BenchMode.logger.notice("\(report.summary, privacy: .public)")
                self.error = SessionError(title: "Bench finished", message: report.summary)
            } else {
                BenchMode.trace("bench failed \(probe.diagnostics) frames=\(self.frameCount)")
                self.error = SessionError(title: "Bench failed", message: "The frame counter wasn't found on the Mac.")
            }
        }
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
            networkDeadline = nil
            attempts = 0
            phase = .connected
            startBenchIfNeeded()
        case .update(let update):
            frameCount += 1
            pictureInPicture.apply(update)
            let size = CGSize(width: update.width, height: update.height)
            if remoteSize != size { remoteSize = size }
            if !hasFrame { hasFrame = true }
        case .cursor(let cursor):
            showCursor(cursor)
        case .clipboard(let text):
            remoteClipboard = text
            if Preferences.bool(Preferences.syncClipboard) { UIPasteboard.general.string = text }
        case .bell:
            break
        case .disconnected(let reason):
            if let reason { connectionLost(reason) }
        }
    }

    private func handle(_ event: HPEvent) {
        switch event {
        case .connected(let name, let width, let height):
            remoteName = name
            if width > 0 { remoteSize = CGSize(width: width, height: height) }
            everConnected = true
            networkDeadline = nil
            attempts = 0
            phase = .connected
            startBenchIfNeeded()
        case .canvas(let width, let height):
            let size = CGSize(width: width, height: height)
            if bench != nil { BenchMode.trace("hp canvas \(width)x\(height)") }
            let old = remoteSize
            remoteSize = size
            if !everConnected || pointer == .zero {
                pointer = CGPoint(x: width / 2, y: height / 2)
            } else if old.width > 1, old.height > 1, old != size {
                pointer = clamp(CGPoint(x: pointer.x * size.width / old.width, y: pointer.y * size.height / old.height))
            }
        case .cursor(let image):
            showCursor(
                RemoteCursor(
                    width: image.width, height: image.height, pixels: image.bgra,
                    hotspot: CGPoint(x: image.hotspotX, y: image.hotspotY)))
        case .clipboard(let text):
            remoteClipboard = text
            if Preferences.bool(Preferences.syncClipboard) { UIPasteboard.general.string = text }
        case .stats(let stats):
            linkStats = stats
            if let scale = governor.observe(stats) { adapt(to: scale) }
        case .recovered(let recovery):
            Task { await FieldReports.shared.note(recovery) }
        case .audio(let packet):
            if Preferences.bool(Preferences.playAudio) { audio?.enqueue(packet) }
        case .disconnected(let reason):
            if let reason, !reason.isEmpty { connectionLost(reason) }
        }
    }

    private func fail(_ message: String) {
        let title = phase == .connected ? "Disconnected" : "Can't Connect"
        if bench != nil { BenchMode.trace("\(title): \(message)") }
        phase = .disconnected
        error = SessionError(title: title, message: message)
    }

    private func send(_ action: @escaping @Sendable (Backend) async -> Void) {
        let queued = roostSignposter.beginInterval(
            "Input", id: roostSignposter.makeSignpostID(), "depth \(self.inputQueue.count)")
        inputQueue.append { backend in
            await action(backend)
            roostSignposter.endInterval("Input", queued)
        }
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

    private func adapt(to scale: Double) {
        guard case .hp(let session) = session, phase == .connected else { return }
        streamScale = scale
        let logical = Self.logicalSize(for: viewport)
        Task { await session.resize(logicalWidth: logical.width, logicalHeight: logical.height, scale: scale) }
    }

    private func show(_ batch: HPPictureBatch, from session: HPSession) {
        guard isCurrent(session) else { return }
        for frame in batch.frames {
            if frame.tile == 0 { frameCount += 1 }
            frame.pixelBuffer.withUnsafeBuffer { pixelBuffer in
                pictureInPicture.tile(
                    pixelBuffer, row: frame.tile * frame.height, canvasWidth: batch.canvasWidth,
                    canvasHeight: batch.canvasHeight)
            }
        }
        if !hasFrame { hasFrame = true }
    }

    private func showCursor(_ shape: RemoteCursor?) {
        display?.setCursor(shape ?? .dot)
        cursor = shape
        framing.setCursor(
            shape.map { Viewport.CursorShape(size: CGSize(width: $0.width, height: $0.height), hotspot: $0.hotspot) })
    }

    func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, point.x), remoteSize.width - 1), y: min(max(0, point.y), remoteSize.height - 1))
    }

    func move(to point: CGPoint) {
        let p = clamp(point)
        pointer = p
        send { await $0.move(p) }
    }

    func click(at point: CGPoint, button: RFBSession.MouseButton = .left, count: Int = 1) {
        let p = clamp(point)
        pointer = p
        clickCount += 1
        send { await $0.click(button, at: p, count: count) }
    }

    func press(at point: CGPoint) {
        let p = clamp(point)
        pointer = p
        pressCount += 1
        send { await $0.press(p) }
    }

    func release(at point: CGPoint) {
        let p = clamp(point)
        pointer = p
        send { await $0.release(p) }
    }

    func scroll(dx: Int, dy: Int) {
        let speed = max(1, Preferences.int(Preferences.scrollSpeed))
        let sign = Preferences.bool(Preferences.naturalScrolling) ? 1 : -1
        let dx = dx * speed * sign
        let dy = dy * speed * sign
        let p = pointer
        send { await $0.scroll(dx: dx, dy: dy, at: p) }
    }

    func type(_ text: String, modifiers: [UInt32] = []) {
        send { await $0.type(text, modifiers: modifiers) }
    }

    func key(_ keysym: UInt32, down: Bool) {
        send { await $0.key(keysym, down: down) }
    }

    func tap(_ keysym: UInt32, modifiers: [UInt32] = []) {
        send { await $0.tap(keysym, modifiers: modifiers) }
    }

    func matchDesktop(aspect: CGFloat) {
        guard Preferences.bool(Preferences.matchMacShape), canResize, let original = originalSize, aspect > 0 else {
            return
        }
        let height = Int(original.height)
        var width = Int((CGFloat(height) * aspect).rounded())
        width -= width % 2
        let requested = width
        send { if case .vnc(let s) = $0 { await s.requestDesktopSize(width: requested, height: height) } }
    }

    func restoreDesktop() {
        send { if case .vnc(let s) = $0 { await s.restoreDesktopSize() } }
    }

    func refresh() {
        send { if case .vnc(let s) = $0 { await s.refresh() } }
    }

    func sendClipboard(_ text: String) {
        send { await $0.sendClipboard(text) }
    }
}

extension RemoteCursor {
    static let dot: RemoteCursor = {
        let size = 36
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let centre = Double(size) / 2
        let outer = centre - 0.5
        let edge = 4.5
        for y in 0..<size {
            for x in 0..<size {
                let d =
                    ((Double(x) + 0.5 - centre) * (Double(x) + 0.5 - centre) + (Double(y) + 0.5 - centre)
                        * (Double(y) + 0.5 - centre))
                    .squareRoot()
                let coverage = min(max(outer - d + 0.5, 0), 1)
                guard coverage > 0 else { continue }
                let ring = min(max(d - (outer - edge) + 0.5, 0), 1)
                let alpha = coverage * (0.4 + 0.6 * ring)
                let white = ring * coverage
                let i = (y * size + x) * 4
                let value = UInt8((white * 255).rounded())
                pixels[i] = value
                pixels[i + 1] = value
                pixels[i + 2] = value
                pixels[i + 3] = UInt8((alpha * 255).rounded())
            }
        }
        return RemoteCursor(width: size, height: size, pixels: pixels, hotspot: CGPoint(x: centre, y: centre))
    }()
}
