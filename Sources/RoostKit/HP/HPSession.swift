import CoreGraphics
import CoreVideo
import Foundation
import os

/// One decoder batch. Each tile's top edge is at `tile * height` on the canvas. When the session was given a display,
/// the batch has already been queued on it.
public struct HPPictureBatch: Sendable {
    public let frames: [HPDecodedFrame]
    public let canvasWidth: Int
    public let canvasHeight: Int
}

/// How the link to the Mac is doing over the last second.
public struct HPLinkStats: Sendable, Equatable {
    /// Network round trip from RTCP (now − LSR − DLSR), smoothed; nil until the Mac has echoed a sender report.
    public var roundTrip: Duration?
    /// Share of access units lost in the last second, 0 to 1.
    public var loss: Double
    /// Whole pictures (tile 0) decoded in the last second.
    public var picturesPerSecond: Int

    public init(roundTrip: Duration?, loss: Double, picturesPerSecond: Int) {
        self.roundTrip = roundTrip
        self.loss = loss
        self.picturesPerSecond = picturesPerSecond
    }
}

/// Something the High Performance session reports to its owner.
public enum HPEvent: Sendable {
    case connected(name: String, canvasWidth: Int, canvasHeight: Int)
    case canvas(width: Int, height: Int)
    case cursor(HPCursorImage)
    case clipboard(String)
    case audio([UInt8])
    /// Once a second while connected.
    case stats(HPLinkStats)
    case disconnected(String?)
}

public enum HPSessionError: Error, LocalizedError, Sendable {
    case notHighPerformance
    case loginFailed
    case sessionSelectUnsupported
    case rateLimited
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .notHighPerformance: "This Mac doesn't offer High Performance screen sharing."
        case .loginFailed: "The username or password is incorrect."
        case .sessionSelectUnsupported: "Sign in with the user who is logged in on the Mac."
        case .rateLimited: "The Mac is busy setting up the last session. Try again in a few seconds."
        case .protocolError(let what): "High Performance error: \(what)"
        }
    }
}

/// Apple High Performance Screen Sharing client session (clean-room spec, Appendix B).
public actor HPSession {
    /// Connection, canvas, cursor, clipboard and audio events. None may be dropped, so the stream never discards.
    public nonisolated let events: AsyncStream<HPEvent>
    private let continuation: AsyncStream<HPEvent>.Continuation
    /// Decoded pictures for the owner's own use (Picture in Picture, the frame counter). Only the newest two wait, so
    /// a stalled reader never holds decoder buffers or delays the events above.
    public nonisolated let pictures: AsyncStream<HPPictureBatch>
    private let pictureSink: AsyncStream<HPPictureBatch>.Continuation

    private let host: String
    private let port: UInt16
    private let credentials: RFBCredentials
    private var transport: Transport
    private let audioSocket: HPMediaSocket
    private let videoSocket: HPMediaSocket

    private let videoSSRC = UInt32.random(in: 1 ... .max)
    private let audioSSRC = UInt32.random(in: 1 ... .max)
    private let audioViewerKey = HPSession.randomBytes(46)
    private let audioHostKey = HPSession.randomBytes(46)
    private let videoViewerKey = HPSession.randomBytes(46)
    private let videoHostKey = HPSession.randomBytes(46)

    private var sealer: HPRecordSealer?
    private var opener: HPRecordOpener?
    private var contentKey: [UInt8] = []
    private var hostStream = HPHostStream()
    private var offerBytes: [UInt8] = []

    private var videoReceiver: HPSRTPReceiver
    private var audioReceiver: HPSRTPReceiver
    private var audioKeepalive: HPSRTPSender
    private var rtcpSender: HPSRTCPSender
    private var tracker = HPTileGroupTracker(tileCount: 4)
    private var assembler = HPAccessUnitAssembler(hold: HPSession.lossHold)
    /// How long an incomplete unit waits before it counts as lost and a keyframe is requested. The spec's longer
    /// hold exists to wait for NACK repairs (§5.4); Roost sends no NACKs, so a long hold would only freeze the tile
    /// longer before recovery starts. 15 ms still covers Wi-Fi reordering.
    static let lossHold = 0.015
    private var depacketizer = HPHEVCDepacketizer()
    private var policy = HPKeyframePolicy()
    private var decoder: HPVideoDecoder!
    private var firSequence: UInt8 = 0
    private var ticks = 0
    private let hostReports: [HPSRTCPReceiver]
    private var roundTrip: Double?
    private var windowUnits = 0
    private var windowLosses = 0
    private var windowPictures = 0
    private var lastPicture: Double = 0
    private var currentGroup: HPTileGroup?

    private var canvas = (width: 0, height: 0)
    private var backing: (width: Int, height: Int)?
    private var tileCount = 4
    private var answered = false
    private var degenerateRetries = 0
    private var cursorCache = HPCursorCache()
    private var buttons = HPPointerButtons()
    private var pointer = CGPoint.zero
    private var tasks: [Task<Void, Never>] = []
    private var stopped = false
    private var requestedDisplay: (width: Int, height: Int, scale: Double)

    private let display: RemoteDisplay?

    /// With a `display`, decoded tiles go to it straight from the decoder, without waiting on the main actor.
    public init(host: String, port: UInt16 = 5900, credentials: RFBCredentials, logicalWidth: Int, logicalHeight: Int, scale: Double, display: RemoteDisplay? = nil) throws {
        self.display = display
        self.host = host
        self.port = port
        self.credentials = credentials
        transport = Transport(host: host, port: port)
        audioSocket = HPMediaSocket(host: host, port: port, serviceClass: .interactiveVoice)
        videoSocket = HPMediaSocket(host: host, port: port + 1, serviceClass: .interactiveVideo)
        videoReceiver = try HPSRTPReceiver(masterBlob: videoHostKey)
        audioReceiver = try HPSRTPReceiver(masterBlob: audioHostKey)
        hostReports = [try HPSRTCPReceiver(masterBlob: videoHostKey), try HPSRTCPReceiver(masterBlob: audioHostKey)]
        audioKeepalive = try HPSRTPSender(masterBlob: audioViewerKey, ssrc: audioSSRC, payloadType: 101, timestampIncrement: 480)
        rtcpSender = try HPSRTCPSender(masterBlob: videoViewerKey)
        requestedDisplay = (logicalWidth, logicalHeight, scale)
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        (pictures, pictureSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(2))
    }

    private static let logger = Logger(subsystem: "com.maderastudios.roost", category: "hp")
    private var loggedFirstPacket = false
    private var loggedFirstFrame = false

    /// Stage markers for diagnosing a session; printed in debug builds, logged always.
    private func trace(_ message: String) {
        Self.logger.notice("\(message, privacy: .public)")
        #if DEBUG
        print("ROOST-HP", message)
        #endif
    }

    /// The readable computer name at the end of the ServerInit name field. High Performance hosts put binary
    /// bytes ahead of it, so keep only the trailing run of printable text.
    static func displayName(_ bytes: [UInt8]) -> String {
        let text = String(decoding: bytes, as: UTF8.self)
        var name = ""
        for character in text.reversed() {
            let printable = character.unicodeScalars.allSatisfy { scalar in
                scalar != "\u{FFFD}" && !scalar.properties.generalCategory.isControlOrFormat && scalar != "/"
            }
            guard printable else { break }
            name.insert(character, at: name.startIndex)
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    static func randomBytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in .random(in: .min ... .max) } }
    static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    // MARK: Lifecycle

    public func start() async throws {
        decoder = HPVideoDecoder()
        try await audioSocket.start()
        try await videoSocket.start()
        let punch = Task { [audioSocket, videoSocket] in
            while !Task.isCancelled {
                audioSocket.send([0])
                videoSocket.send([0])
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { punch.cancel() }
        do {
            try await warmUp()
            try await handshake()
        } catch {
            trace("handshake failed: \(error)")
            await shutdown()
            throw error
        }
        tasks.append(Task { await self.controlLoop() })
        tasks.append(Task { await self.videoLoop() })
        tasks.append(Task { await self.audioLoop() })
        tasks.append(Task { await self.tickLoop() })
    }

    public func stop() async {
        await shutdown()
        continuation.yield(.disconnected(nil))
        continuation.finish()
        pictureSink.finish()
    }

    private func shutdown() async {
        guard !stopped else { return }
        stopped = true
        tasks.forEach { $0.cancel() }
        await transport.abort()
        audioSocket.close()
        videoSocket.close()
    }

    private func fail(_ reason: String) async {
        guard !stopped else { return }
        trace("failed: \(reason)")
        await shutdown()
        continuation.yield(.disconnected(reason))
        continuation.finish()
        pictureSink.finish()
    }

    // MARK: Handshake

    private func warmUp() async throws {
        let probe = Transport(host: host, port: port)
        try await probe.open()
        _ = try await probe.read(12)
        try await probe.write(Array("RFB 003.889\n".utf8))
        let count = Int(try await probe.readUInt8())
        _ = try await probe.read(count)
        await probe.close()
        try await Task.sleep(for: .milliseconds(1400))
    }

    private func handshake() async throws {
        try await transport.open()
        let banner = String(decoding: try await transport.read(12), as: UTF8.self)
        guard banner.hasPrefix("RFB ") else { throw HPSessionError.protocolError("unexpected banner") }
        try await transport.write(Array("RFB 003.889\n".utf8))
        let count = Int(try await transport.readUInt8())
        guard count > 0 else { throw HPSessionError.protocolError("server refused the connection") }
        let types = try await transport.read(count)
        trace("security types \(types)")
        guard types.contains(33) else { throw HPSessionError.notHighPerformance }

        try await transport.write([0x21, 0, 0, 0, 0x0a, 0x01, 0x00] + Array("RSA1".utf8) + [0, 0, 0, 0])
        let keyBody = try await transport.read(Int(try await transport.readUInt32()))
        var keyReader = HPByteReader(keyBody)
        _ = try keyReader.bytes(2)
        let serverKey = try keyReader.bytes(Int(try keyReader.u32()))
        trace("host key \(serverKey.count) bytes")

        try await transport.write(try HPSRPClient.identityMessage(username: credentials.username, serverKeyDER: serverKey))
        let challengeBody = try await transport.read(Int(try await transport.readUInt32()))
        let challenge: HPSRPClient.Challenge
        do {
            challenge = try HPSRPClient.parseChallenge(challengeBody)
        } catch HPSRPClient.Failure.challengeTooShort {
            throw HPSessionError.protocolError("this Mac declined the SRP login")
        }
        trace("SRP challenge, \(challenge.iterations) iterations")
        let password = credentials.password
        let proof = try await Task.detached(priority: .userInitiated) {
            try HPSRPClient.prove(challenge, password: password)
        }.value
        try await transport.write(HPSRPClient.proofMessage(proof, options: challenge.options))
        _ = try await transport.read(Int(try await transport.readUInt32()))
        let result = try await transport.readUInt32()
        trace("login result \(result)")
        guard result == 0 else { throw HPSessionError.loginFailed }

        try await transport.write([0xC1])
        let head = try await transport.read(24)
        let nameLength = Int(UInt32(head[20]) << 24 | UInt32(head[21]) << 16 | UInt32(head[22]) << 8 | UInt32(head[23]))
        let name = Self.displayName(try await transport.read(nameLength))
        trace("server init \(name)")

        try await transport.write(HPMessages.viewerInfoWithFollowUp())
        try await Task.sleep(for: .milliseconds(100))
        try await transport.write(displayConfiguration())
        try await transport.write(HPMessages.setEncodings())

        var pending: [UInt8] = []
        var rekey: HPRekeyRectangle?
        let deadline = Self.now() + 10
        while rekey == nil {
            guard Self.now() < deadline else { throw HPSessionError.rateLimited }
            pending += try await transport.readSome()
            while let first = pending.first {
                if Array(pending.prefix(4)) == [0x00, 0x4a, 0x00, 0x01] { throw HPSessionError.sessionSelectUnsupported }
                if first == 0x14 {
                    guard pending.count >= 8 else { break }
                    pending.removeFirst(8)
                } else if first == 0x00 {
                    guard let parsed = try HPFramebufferUpdate.parse(pending) else { break }
                    pending.removeFirst(parsed.consumed)
                    for case .rekey(let rect) in parsed.update.rectangles { rekey = rect }
                    if rekey != nil { break }
                } else {
                    throw HPSessionError.rateLimited
                }
            }
        }
        guard let rekey else { throw HPSessionError.rateLimited }
        let (key, iv) = try HPRekey.unwrap(payload36: rekeyPayload(rekey), wrapKey: proof.wrapKey)
        contentKey = key
        trace("re-key ok, \(pending.count) bytes pending")
        try await transport.write(HPMessages.setEncryptionToggle)
        try await Task.sleep(for: .milliseconds(200))
        sealer = try HPRecordSealer(contentKey: key, contentIV: iv)
        opener = try HPRecordOpener(contentKey: key, contentIV: iv)
        if !pending.isEmpty { try absorb(pending) }

        try await send(HPMessages.setEncodings())
        offerBytes = try HPOffer.build(HPOfferConfiguration(
            videoSSRC: videoSSRC, audioSSRC: audioSSRC,
            audioViewerKey: audioViewerKey, audioHostKey: audioHostKey,
            videoViewerKey: videoViewerKey, videoHostKey: videoHostKey,
            longTermReference: false
        ))
        try await send(offerBytes)
        try await send(HPMessages.fullFramebufferUpdateRequest())
        try await send(HPMessages.autoPasteboard())
        try await send(HPMessages.clipboardRequest())
        continuation.yield(.connected(name: name, canvasWidth: canvas.width, canvasHeight: canvas.height))
    }

    private func rekeyPayload(_ rect: HPRekeyRectangle) -> [UInt8] {
        let g = rect.generation
        return [UInt8(g >> 24), UInt8(g >> 16 & 0xff), UInt8(g >> 8 & 0xff), UInt8(g & 0xff)] + rect.wrappedKey + rect.wrappedIV
    }

    private func displayConfiguration() -> [UInt8] {
        HPMessages.setDisplayConfiguration(
            logicalWidth: requestedDisplay.width, logicalHeight: requestedDisplay.height,
            scale: requestedDisplay.scale, name: "Roost"
        )
    }

    private func send(_ message: [UInt8]) async throws {
        let signpost = roostSignposter.beginInterval("Control write")
        defer { roostSignposter.endInterval("Control write", signpost) }
        guard var sealer else { throw HPSessionError.protocolError("record layer not ready") }
        let record = try sealer.seal(message)
        self.sealer = sealer
        try await transport.write(record)
    }

    /// Seals several messages in order and writes them as one send, so a burst costs one network write.
    private func sendBatch(_ messages: [[UInt8]]) async throws {
        guard !messages.isEmpty else { return }
        let signpost = roostSignposter.beginInterval("Control write", "\(messages.count) records")
        defer { roostSignposter.endInterval("Control write", signpost) }
        guard var sealer else { throw HPSessionError.protocolError("record layer not ready") }
        var bytes: [UInt8] = []
        for message in messages { bytes += try sealer.seal(message) }
        self.sealer = sealer
        try await transport.write(bytes)
    }

    private func sendQuietly(_ message: [UInt8]) async {
        do { try await send(message) } catch { await fail(error.localizedDescription) }
    }

    // MARK: Control channel

    private func absorb(_ bytes: [UInt8]) throws {
        guard var opener else { return }
        let bodies = try opener.feed(bytes)
        self.opener = opener
        for body in bodies { hostStream.appendRecord(body) }
    }

    private func controlLoop() async {
        do {
            while !Task.isCancelled {
                try absorb(try await transport.readSome())
                while let message = try hostStream.next() {
                    try await handle(message)
                }
            }
        } catch {
            await fail(stopped ? "" : error.localizedDescription)
        }
    }

    private func handle(_ message: HPHostMessage) async throws {
        switch message {
        case .framebufferUpdate(let update):
            var sawCursor = false
            for rectangle in update.rectangles {
                switch rectangle {
                case .answer(let payload):
                    handleAnswer(payload)
                case .layout(let layout):
                    try await handleLayout(layout)
                case .cursor(let rect):
                    sawCursor = true
                    if case .shape(let image) = (try? cursorCache.apply(rect)) ?? .miss(cacheId: rect.cacheId) {
                        continuation.yield(.cursor(image))
                    }
                case .rekey, .skipped:
                    break
                }
            }
            if sawCursor { try await send(HPMessages.cursorPollRequest()) }
        case .miscStatus(let status):
            if status.isClipboardChanged { try await send(HPMessages.clipboardRequest()) }
        case .clipboard(let message):
            if case .text(let text) = HPClipboard.choose(from: message.items) {
                continuation.yield(.clipboard(text))
            }
        case .bell:
            break
        }
    }

    private func handleAnswer(_ payload: [UInt8]) {
        guard let answer = HPOffer.parseAnswer(payload) else { return }
        if answer.isDegenerate {
            guard degenerateRetries < 16 else { return }
            degenerateRetries += 1
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                await self.sendQuietly(self.offerBytes)
            }
            return
        }
        answered = true
        trace("answer \(answer.width)x\(answer.height), \(answer.tiles) tiles")
        tileCount = max(answer.tiles, 1)
        tracker.tileCount = tileCount
        updateCanvas(width: answer.width, height: answer.height)
    }

    private func handleLayout(_ layout: HPDisplayLayout) async throws {
        let size = (layout.backingWidth, layout.backingHeight)
        trace("layout scaled \(layout.scaledWidth)x\(layout.scaledHeight) backing \(size.0)x\(size.1)")
        if let previous = backing, previous != size {
            tracker.noteReoffer(at: Self.now())
            try await send(try reoffer())
        }
        backing = size
        updateCanvas(width: size.0, height: size.1)
        try await send(HPMessages.fullFramebufferUpdateRequest())
    }

    private func reoffer() throws -> [UInt8] {
        offerBytes = try HPOffer.build(HPOfferConfiguration(
            videoSSRC: videoSSRC, audioSSRC: audioSSRC,
            audioViewerKey: audioViewerKey, audioHostKey: audioHostKey,
            videoViewerKey: videoViewerKey, videoHostKey: videoHostKey,
            longTermReference: false
        ))
        degenerateRetries = 0
        return offerBytes
    }

    private func updateCanvas(width: Int, height: Int) {
        guard width > 0, height > 0, (width, height) != canvas else { return }
        canvas = (width, height)
        continuation.yield(.canvas(width: width, height: height))
    }

    // MARK: Media

    private func videoLoop() async {
        for await datagram in videoSocket.datagrams {
            guard !Task.isCancelled else { return }
            receiveVideo(datagram)
        }
        if let failure = videoSocket.failure { await fail("video stream stopped: \(failure)") }
    }

    private func audioLoop() async {
        for await datagram in audioSocket.datagrams {
            guard !Task.isCancelled else { return }
            if HPRTCP.classify(datagram) == .rtcp {
                receiveReport(datagram)
                continue
            }
            guard HPRTCP.classify(datagram) == .rtp, let packet = audioReceiver.unprotect(datagram), packet.payloadType == 101 else { continue }
            continuation.yield(.audio(packet.payload))
        }
    }

    /// Reads the Mac's RTCP reports for the round trip to it. The Mac answers our sender reports with report blocks
    /// carrying LSR and DLSR (spec §5.1).
    private func receiveReport(_ datagram: [UInt8]) {
        let now = HPRTCP.ntpMiddle(Date())
        for receiver in hostReports {
            guard let plain = receiver.unprotect(datagram) else { continue }
            if let sample = HPRTCP.roundTrip(in: plain, about: videoSSRC, receivedAt: now) {
                roundTrip = roundTrip.map { $0 * 0.75 + sample * 0.25 } ?? sample
            }
            return
        }
    }

    private func receiveVideo(_ datagram: [UInt8]) {
        if HPRTCP.classify(datagram) == .rtcp {
            receiveReport(datagram)
            return
        }
        guard HPRTCP.classify(datagram) == .rtp, let packet = videoReceiver.unprotect(datagram) else {
            if !loggedFirstPacket { trace("video datagram \(datagram.count) bytes did not authenticate") }
            return
        }
        if !loggedFirstPacket {
            loggedFirstPacket = true
            trace("first video packet ssrc \(packet.ssrc) pt \(packet.payloadType)")
        }
        let now = Self.now()
        policy.noteVideoPacket(at: now)
        tracker.observe(ssrc: packet.ssrc, at: now)
        adoptGroupIfNeeded(now: now)
        guard currentGroup?.tileIndex(for: packet.ssrc) != nil else { return }
        assembler.ingest(HPVideoPacket(packet, arrival: now))
        drainAssembler(now: now)
    }

    private func adoptGroupIfNeeded(now: Double) {
        guard let group = tracker.evaluate(now: now) else { return }
        currentGroup = group
        trace("adopted tile group base \(group.base) count \(group.count)")
        var indexes: [UInt32: Int] = [:]
        for (index, ssrc) in group.ssrcs.enumerated() { indexes[ssrc] = index }
        assembler = HPAccessUnitAssembler(tileIndexes: indexes, hold: Self.lossHold)
        depacketizer = HPHEVCDepacketizer()
        decoder.reset()
        requestKeyframe(tiles: Array(0..<group.count), reason: .groupAdopted, now: now)
    }

    private func drainAssembler(now: Double) {
        let batch = assembler.collect(now: now)
        if !batch.units.isEmpty { roostSignposter.emitEvent("Units ready", "\(batch.units.count)") }
        windowUnits += batch.units.count
        windowLosses += batch.losses.count
        for loss in batch.losses {
            if loss.tile == 0 { decoder.noteGap() }
            requestKeyframe(tiles: [loss.tile], reason: .incompleteUnit, now: now)
        }
        guard !batch.units.isEmpty else { return }
        var frames: [HPDecodedFrame] = []
        let decode = roostSignposter.beginInterval("Decode", "\(batch.units.count) units")
        let outputs = decoder.submit(batch.units)
        roostSignposter.endInterval("Decode", decode)
        for output in outputs {
            switch output {
            case .frame(let frame):
                frames.append(frame)
                if frame.tile == 0 { windowPictures += 1 }
            case .problem(let problem): decoderProblem(problem)
            }
        }
        deliver(frames)
    }

    private func deliver(_ frames: [HPDecodedFrame]) {
        guard !frames.isEmpty else { return }
        roostSignposter.emitEvent("Decoded", "\(frames.count) tiles")
        let now = Self.now()
        lastPicture = now
        if !loggedFirstFrame {
            loggedFirstFrame = true
            trace("first decoded tile \(frames[0].tile) height \(frames[0].height)")
        }
        tracker.noteDecodedFrame(at: now)
        guard canvas.width > 0 else { return }
        display?.drawTiles(frames.map { RemoteDisplay.Tile(pixelBuffer: $0.pixelBuffer, row: $0.tile * $0.height) }, canvasWidth: canvas.width, canvasHeight: canvas.height)
        pictureSink.yield(HPPictureBatch(frames: frames, canvasWidth: canvas.width, canvasHeight: canvas.height))
    }

    private func decoderProblem(_ problem: HPDecoderProblem) {
        let now = Self.now()
        trace("decoder problem \(problem)")
        switch problem {
        case .missingParameterSets(let tile): requestKeyframe(tiles: [tile], reason: .missingParameterSets, now: now)
        case .decodeFailed(let tile, _): requestKeyframe(tiles: [tile], reason: .decoderRejected, now: now)
        case .missingReferences(let tile): requestKeyframe(tiles: [tile], reason: .missingReferences, now: now)
        case .formatDescriptionFailed, .sessionCreationFailed: requestKeyframe(tiles: [0], reason: .decoderRejected, now: now)
        }
    }

    private func requestKeyframe(tiles: [Int], reason: HPKeyframeReason, now: Double) {
        guard let group = currentGroup else { return }
        for tile in policy.request(tiles: tiles, reason: reason, at: now) where tile < group.count {
            let target = group.ssrcs[tile]
            firSequence &+= 1
            audioSocket.send(rtcpSender.protect(HPRTCP.keyframeRequest(senderSSRC: videoSSRC, targetSSRC: target, firSequence: firSequence)))
        }
    }

    private func tickLoop() async {
        var elapsed = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            elapsed += 50
            let now = Self.now()
            adoptGroupIfNeeded(now: now)
            drainAssembler(now: now)
            if lastPicture > 0 {
                let stalled = policy.pollStall(now: now, lastPicture: lastPicture, tileCount: tileCount)
                if !stalled.isEmpty { requestKeyframe(tiles: stalled, reason: .stall, now: now) }
                if policy.shouldResetDecoder(now: now, lastPicture: lastPicture) { decoder.reset() }
            }
            if elapsed >= 500 {
                elapsed = 0
                await keepalive()
            }
        }
    }

    private func keepalive() async {
        ticks += 1
        audioSocket.send(audioKeepalive.protect(payload: [0x00, 0x68, 0x34, 0x00]))
        let rtcp = HPRTCP.emptySenderReport(senderSSRC: videoSSRC) + HPRTCP.emptyReceiverReport(senderSSRC: videoSSRC)
        audioSocket.send(rtcpSender.protect(rtcp))
        await sendQuietly(HPMessages.cursorPollRequest())
        if ticks % 2 == 0 { reportStats() }
    }

    private func reportStats() {
        let total = windowUnits + windowLosses
        let stats = HPLinkStats(
            roundTrip: roundTrip.map { .milliseconds(Int(($0 * 1000).rounded())) },
            loss: total > 0 ? Double(windowLosses) / Double(total) : 0,
            picturesPerSecond: windowPictures)
        windowUnits = 0
        windowLosses = 0
        windowPictures = 0
        continuation.yield(.stats(stats))
    }

    // MARK: Input

    private func pointerMessage(_ point: CGPoint) -> [UInt8] {
        let x = min(max(Int(point.x.rounded()), 0), max(canvas.width - 1, 0))
        let y = min(max(Int(point.y.rounded()), 0), max(canvas.height - 1, 0))
        let key = contentKey
        return HPMessages.pointerEvent(buttons: buttons, x: x, y: y) { block in
            HPCrypto.aes128ECBEncrypt(key: key, blocks: block)
        }
    }

    /// Moves the pointer; coordinates are canvas (backing) pixels.
    public func movePointer(to point: CGPoint) async {
        pointer = point
        await sendQuietly(pointerMessage(point))
    }

    public func press(_ button: HPPointerButtons, at point: CGPoint) async {
        buttons.insert(button)
        await movePointer(to: point)
    }

    public func release(_ button: HPPointerButtons, at point: CGPoint) async {
        buttons.remove(button)
        await movePointer(to: point)
    }

    public func click(_ button: HPPointerButtons, at point: CGPoint) async {
        await press(button, at: point)
        await release(button, at: point)
    }

    /// One wheel click per tick; positive `dy` scrolls down. The protocol has no horizontal scroll.
    public func scroll(dy: Int) async {
        let bit: HPPointerButtons = dy > 0 ? .scrollDown : .scrollUp
        var messages: [[UInt8]] = []
        for _ in 0..<min(abs(dy) * 8, 200) {
            buttons.insert(bit)
            messages.append(pointerMessage(pointer))
            buttons.remove(bit)
            messages.append(pointerMessage(pointer))
        }
        do { try await sendBatch(messages) } catch { await fail(error.localizedDescription) }
    }

    public func key(_ keysym: UInt32, down: Bool) async {
        await sendQuietly(HPMessages.keyEvent(down: down, keysym: keysym))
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

    public func sendClipboard(_ text: String) async {
        guard let message = try? HPClipboard.textMessage(text) else { return }
        await sendQuietly(message)
    }

    /// Asks the Mac to resize its virtual display to `width × height` points at `scale`.
    public func resize(logicalWidth: Int, logicalHeight: Int, scale: Double) async {
        requestedDisplay = (logicalWidth, logicalHeight, scale)
        await sendQuietly(displayConfiguration())
    }

    public var canvasSize: CGSize { CGSize(width: canvas.width, height: canvas.height) }
}

private extension Unicode.GeneralCategory {
    var isControlOrFormat: Bool { self == .control || self == .format || self == .unassigned || self == .privateUse }
}
