import CoreGraphics
import Foundation

/// A remote cursor shape sent with the Cursor pseudo-encoding: premultiplied BGRA rows.
public struct RemoteCursor: Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]
    public var hotspot: CGPoint

    public init(width: Int, height: Int, pixels: [UInt8], hotspot: CGPoint) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.hotspot = hotspot
    }
}

/// A changed region of the remote screen: BGRX rows of `width * 4` bytes.
public struct DirtyRect: Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]
}

/// The screen size after a framebuffer update and the regions it changed.
public struct FrameUpdate: Sendable {
    public var width: Int
    public var height: Int
    public var rects: [DirtyRect]
}

public enum RFBEvent: Sendable {
    case connected(name: String, width: Int, height: Int)
    /// The server accepts client resize requests (`requestDesktopSize`).
    case resizeSupported
    /// The server refused a resize request; the status follows the ExtendedDesktopSize spec.
    case resizeRefused(status: Int)
    case update(FrameUpdate)
    case cursor(RemoteCursor?)
    case clipboard(String)
    case bell
    case disconnected(String?)
}

public enum RFBError: Error, LocalizedError, Sendable {
    case unsupportedVersion(String)
    case noSupportedSecurity([UInt8])
    case serverRefused(String)
    case authenticationFailed(String)
    case unsupportedEncoding(Int32)
    case protocolViolation(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let v): "The server speaks an unsupported protocol version (\(v))."
        case .noSupportedSecurity(let types): "The server offers no login method Roost supports (\(types))."
        case .serverRefused(let reason): "The server refused the connection: \(reason)"
        case .authenticationFailed(let reason): reason.isEmpty ? "The username or password is incorrect." : reason
        case .unsupportedEncoding(let e): "The server sent an unsupported encoding (\(e))."
        case .protocolViolation(let what): "Protocol error: \(what)"
        }
    }
}

public struct RFBCredentials: Sendable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// An RFB 3.8 client session speaking Apple Remote Desktop authentication.
public actor RFBSession {
    enum Encoding: Int32 {
        case raw = 0
        case copyRect = 1
        case zrle = 16
        case cursor = -239
        case desktopSize = -223
        case extendedDesktopSize = -308
    }

    private struct Screen {
        var id: UInt32
        var flags: UInt32
    }

    private var resizableScreen: Screen?
    private var originalSize: (Int, Int)?
    private var requestedSize: (Int, Int)?

    public nonisolated let events: AsyncStream<RFBEvent>
    private let continuation: AsyncStream<RFBEvent>.Continuation
    private let transport: Transport
    private let credentials: RFBCredentials
    private var framebuffer = Framebuffer(width: 0, height: 0)
    private let inflater = Inflater()
    private var buttons: UInt8 = 0
    private var needsFullUpload = true
    private var loop: Task<Void, Never>?
    private let display: RemoteDisplay?

    /// - Parameters:
    ///   - originalSize: the screen size to restore on `stop()`, when an earlier session already resized it.
    ///   - display: receives each update here, off the main actor, before the `.update` event is sent.
    public init(host: String, port: UInt16, credentials: RFBCredentials, originalSize: (width: Int, height: Int)? = nil, display: RemoteDisplay? = nil) {
        self.display = display
        transport = Transport(host: host, port: port)
        self.credentials = credentials
        self.originalSize = originalSize.map { ($0.width, $0.height) }
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    public func start() async throws {
        try await transport.open()
        do {
            try await handshake()
        } catch {
            await transport.close()
            throw error
        }
        loop = Task { await self.run() }
    }

    public func stop() async {
        if let original = originalSize, resizableScreen != nil,
           framebuffer.width != original.0 || framebuffer.height != original.1 {
            await sendDesktopSize(width: original.0, height: original.1)
        }
        loop?.cancel()
        await transport.close()
        continuation.yield(.disconnected(nil))
        continuation.finish()
    }

    // MARK: Handshake

    private func handshake() async throws {
        let version = String(decoding: try await transport.read(12), as: UTF8.self)
        guard version.hasPrefix("RFB 003.") else { throw RFBError.unsupportedVersion(version) }
        let minor = Int(version.dropFirst(8).prefix(3)) ?? 0
        guard minor >= 7 else { throw RFBError.unsupportedVersion(version) }
        try await transport.write(Array((minor >= 889 ? "RFB 003.889\n" : "RFB 003.008\n").utf8))

        let count = Int(try await transport.readUInt8())
        if count == 0 {
            throw RFBError.serverRefused(try await readReason())
        }
        let types = try await transport.read(count)
        guard types.contains(30) else { throw RFBError.noSupportedSecurity(types) }
        try await transport.write([30])
        try await authenticateARD()

        let result = try await transport.readUInt32()
        if result != 0 {
            throw RFBError.authenticationFailed((try? await readReason()) ?? "")
        }

        try await transport.write([1])
        let width = Int(try await transport.readUInt16())
        let height = Int(try await transport.readUInt16())
        _ = try await transport.read(16)
        let nameLength = Int(try await transport.readUInt32())
        let name = String(decoding: try await transport.read(nameLength), as: UTF8.self)
        framebuffer.resize(width: width, height: height)

        try await sendPixelFormat()
        try await sendEncodings([.zrle, .copyRect, .raw, .cursor, .desktopSize, .extendedDesktopSize])
        try await requestUpdate(incremental: false)
        continuation.yield(.connected(name: name, width: width, height: height))
    }

    private func authenticateARD() async throws {
        let generator = try await transport.readUInt16()
        let keyLength = Int(try await transport.readUInt16())
        let prime = try await transport.read(keyLength)
        let serverKey = try await transport.read(keyLength)
        let parameters = ARDAuth.Parameters(generator: generator, prime: prime, serverPublicKey: serverKey)
        let username = credentials.username, password = credentials.password
        let response = try await Task.detached(priority: .userInitiated) {
            try ARDAuth.respond(to: parameters, username: username, password: password)
        }.value
        try await transport.write(response.ciphertext + response.clientPublicKey)
    }

    private func readReason() async throws -> String {
        let length = Int(try await transport.readUInt32())
        return String(decoding: try await transport.read(length), as: UTF8.self)
    }

    private func sendPixelFormat() async throws {
        var message: [UInt8] = [0, 0, 0, 0]
        message += [32, 24, 0, 1]
        message += [0, 255, 0, 255, 0, 255]
        message += [16, 8, 0]
        message += [0, 0, 0]
        try await transport.write(message)
    }

    private func sendEncodings(_ encodings: [Encoding]) async throws {
        var message: [UInt8] = [2, 0]
        message += be16(UInt16(encodings.count))
        for encoding in encodings { message += be32(UInt32(bitPattern: encoding.rawValue)) }
        try await transport.write(message)
    }

    private func requestUpdate(incremental: Bool) async throws {
        var message: [UInt8] = [3, incremental ? 1 : 0]
        message += be16(0) + be16(0)
        message += be16(UInt16(framebuffer.width)) + be16(UInt16(framebuffer.height))
        try await transport.write(message)
    }

    // MARK: Message loop

    private func run() async {
        do {
            while !Task.isCancelled {
                switch try await transport.readUInt8() {
                case 0:
                    let resized = try await readFramebufferUpdate()
                    try await requestUpdate(incremental: !resized)
                case 1:
                    _ = try await transport.read(3)
                    let colors = Int(try await transport.readUInt16())
                    _ = try await transport.read(colors * 6)
                case 2:
                    continuation.yield(.bell)
                case 3:
                    _ = try await transport.read(3)
                    let length = Int(try await transport.readUInt32())
                    let text = try await transport.read(length)
                    continuation.yield(.clipboard(String(decoding: text, as: UTF8.self)))
                case let type:
                    throw RFBError.protocolViolation("unknown server message \(type)")
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            continuation.yield(.disconnected(error.localizedDescription))
            continuation.finish()
            await transport.close()
        }
    }

    /// Returns true when the update resized the screen, so the caller can ask for the whole new screen.
    private func readFramebufferUpdate() async throws -> Bool {
        _ = try await transport.readUInt8()
        let count = Int(try await transport.readUInt16())
        let signpost = roostSignposter.beginInterval("VNC update", "\(count) rects")
        defer { roostSignposter.endInterval("VNC update", signpost) }
        var changed: [(Int, Int, Int, Int)] = []
        var resized = false
        for _ in 0..<count {
            let x = Int(try await transport.readUInt16())
            let y = Int(try await transport.readUInt16())
            let w = Int(try await transport.readUInt16())
            let h = Int(try await transport.readUInt16())
            let raw = try await transport.readInt32()
            guard let encoding = Encoding(rawValue: raw) else { throw RFBError.unsupportedEncoding(raw) }
            switch encoding {
            case .raw:
                framebuffer.blit(try await transport.read(w * h * 4), x: x, y: y, w: w, h: h)
                changed.append((x, y, w, h))
            case .copyRect:
                let fromX = Int(try await transport.readUInt16())
                let fromY = Int(try await transport.readUInt16())
                framebuffer.copyRect(fromX: fromX, fromY: fromY, x: x, y: y, w: w, h: h)
                changed.append((x, y, w, h))
            case .zrle:
                let length = Int(try await transport.readUInt32())
                let compressed = try await transport.read(length)
                try ZRLE.decode(try inflater.inflate(compressed), into: framebuffer, x: x, y: y, w: w, h: h)
                changed.append((x, y, w, h))
            case .cursor:
                let pixels = try await transport.read(w * h * 4)
                let mask = try await transport.read(((w + 7) / 8) * h)
                continuation.yield(.cursor(Self.cursor(pixels: pixels, mask: mask, w: w, h: h, hotspot: CGPoint(x: x, y: y))))
            case .desktopSize:
                framebuffer.resize(width: w, height: h)
                needsFullUpload = true
                resized = true
            case .extendedDesktopSize:
                let count = Int(try await transport.readUInt8())
                _ = try await transport.read(3)
                var screens: [Screen] = []
                for _ in 0..<count {
                    let id = try await transport.readUInt32()
                    _ = try await transport.read(8)
                    let flags = try await transport.readUInt32()
                    screens.append(Screen(id: id, flags: flags))
                }
                let reason = x, status = y
                if reason == 1, status != 0 {
                    continuation.yield(.resizeRefused(status: status))
                }
                if resizableScreen == nil, let first = screens.first {
                    resizableScreen = first
                    if originalSize == nil { originalSize = (w, h) }
                    continuation.yield(.resizeSupported)
                }
                if w != framebuffer.width || h != framebuffer.height {
                    framebuffer.resize(width: w, height: h)
                    needsFullUpload = true
                    resized = true
                }
            }
        }
        let width = framebuffer.width, height = framebuffer.height
        if needsFullUpload, resized || !changed.isEmpty {
            needsFullUpload = false
            let all = DirtyRect(x: 0, y: 0, width: width, height: height, pixels: framebuffer.pixels)
            send(FrameUpdate(width: width, height: height, rects: [all]))
        } else if !changed.isEmpty {
            let rects = changed.compactMap { rect -> DirtyRect? in
                guard let (x, y, w, h) = framebuffer.clamp(x: rect.0, y: rect.1, w: rect.2, h: rect.3) else { return nil }
                return DirtyRect(x: x, y: y, width: w, height: h, pixels: framebuffer.region(x: x, y: y, w: w, h: h))
            }
            send(FrameUpdate(width: width, height: height, rects: rects))
        }
        return resized
    }

    private func send(_ update: FrameUpdate) {
        display?.apply(update)
        continuation.yield(.update(update))
    }

    static func cursor(pixels: [UInt8], mask: [UInt8], w: Int, h: Int, hotspot: CGPoint) -> RemoteCursor? {
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let maskStride = (w + 7) / 8
        for row in 0..<h {
            for col in 0..<w {
                let visible = mask[row * maskStride + col / 8] & (0x80 >> UInt8(col % 8)) != 0
                let i = (row * w + col) * 4
                guard visible else { continue }
                rgba[i] = pixels[i]
                rgba[i + 1] = pixels[i + 1]
                rgba[i + 2] = pixels[i + 2]
                rgba[i + 3] = 255
            }
        }
        return RemoteCursor(width: w, height: h, pixels: rgba, hotspot: hotspot)
    }

    // MARK: Input

    public enum MouseButton: UInt8, Sendable {
        case left = 1, middle = 2, right = 4
    }

    public func movePointer(to point: CGPoint) async {
        await sendPointer(point)
    }

    public func press(_ button: MouseButton, at point: CGPoint) async {
        buttons |= button.rawValue
        await sendPointer(point)
    }

    public func release(_ button: MouseButton, at point: CGPoint) async {
        buttons &= ~button.rawValue
        await sendPointer(point)
    }

    public func click(_ button: MouseButton, at point: CGPoint, count: Int = 1) async {
        await sendPointer(point)
        for _ in 0..<count {
            await press(button, at: point)
            await release(button, at: point)
        }
    }

    /// Positive `dy` scrolls content down (wheel toward the user), positive `dx` scrolls right.
    public func scroll(dx: Int, dy: Int, at point: CGPoint) async {
        let vertical: UInt8 = dy > 0 ? 16 : 8
        let horizontal: UInt8 = dx > 0 ? 64 : 32
        for _ in 0..<abs(dy) { await pulse(vertical, at: point) }
        for _ in 0..<abs(dx) { await pulse(horizontal, at: point) }
    }

    private func pulse(_ mask: UInt8, at point: CGPoint) async {
        let saved = buttons
        buttons |= mask
        await sendPointer(point)
        buttons = saved
        await sendPointer(point)
    }

    private func sendPointer(_ point: CGPoint) async {
        let x = UInt16(clamping: Int(point.x.rounded()))
        let y = UInt16(clamping: Int(point.y.rounded()))
        try? await transport.write([5, buttons] + be16(x) + be16(y))
    }

    public func key(_ keysym: UInt32, down: Bool) async {
        try? await transport.write([4, down ? 1 : 0, 0, 0] + be32(keysym))
    }

    public func tap(_ keysym: UInt32, modifiers: [UInt32] = []) async {
        for m in modifiers { await key(m, down: true) }
        await key(keysym, down: true)
        await key(keysym, down: false)
        for m in modifiers.reversed() { await key(m, down: false) }
    }

    public func type(_ text: String, modifiers: [UInt32] = []) async {
        for scalar in text.unicodeScalars {
            let shift = Keysym.needsShift(scalar) && !modifiers.contains(Keysym.shift)
            await tap(Keysym.character(scalar), modifiers: modifiers + (shift ? [Keysym.shift] : []))
        }
    }

    /// Asks the server to change the remote screen size. Only sent after the server announced support.
    public func requestDesktopSize(width: Int, height: Int) async {
        guard resizableScreen != nil else { return }
        if let requested = requestedSize, requested == (width, height) { return }
        if framebuffer.width == width, framebuffer.height == height { return }
        requestedSize = (width, height)
        await sendDesktopSize(width: width, height: height)
    }

    /// Restores the size the server had when the session started.
    public func restoreDesktopSize() async {
        guard let original = originalSize, resizableScreen != nil,
              framebuffer.width != original.0 || framebuffer.height != original.1 else { return }
        requestedSize = original
        await sendDesktopSize(width: original.0, height: original.1)
    }

    private func sendDesktopSize(width: Int, height: Int) async {
        guard let screen = resizableScreen else { return }
        var message: [UInt8] = [251, 0]
        message += be16(UInt16(clamping: width)) + be16(UInt16(clamping: height))
        message += [1, 0]
        message += be32(screen.id) + be16(0) + be16(0)
        message += be16(UInt16(clamping: width)) + be16(UInt16(clamping: height)) + be32(screen.flags)
        try? await transport.write(message)
    }

    /// Asks the server to resend the whole screen.
    public func refresh() async {
        try? await requestUpdate(incremental: false)
    }

    public func sendClipboard(_ text: String) async {
        let bytes = Array(text.utf8)
        try? await transport.write([6, 0, 0, 0] + be32(UInt32(bytes.count)) + bytes)
    }
}

private func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
