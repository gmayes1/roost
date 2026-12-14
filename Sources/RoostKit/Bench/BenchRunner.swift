import CoreGraphics
import Foundation
import QuartzCore

public struct BenchInput: Sendable {
    public var press: @Sendable (CGPoint) async -> Void
    public var release: @Sendable (CGPoint) async -> Void

    public init(
        press: @escaping @Sendable (CGPoint) async -> Void, release: @escaping @Sendable (CGPoint) async -> Void
    ) {
        self.press = press
        self.release = release
    }
}

public struct BenchReport: Codable, Sendable {
    public struct Spread: Codable, Sendable {
        public var count: Int
        public var p50: Double
        public var p95: Double
        public var p99: Double
        public var max: Double
    }

    public struct Rate: Codable, Sendable {
        public var seconds: Double
        public var distinctFrames: Int
        public var receivedFPS: Double
        public var arrivalFPS: Double
        public var sourceFPS: Double
        public var skippedFrames: Int
        public var misreads: Int
        public var perSecond: [Int]
        public var intervalMS: Spread?
    }

    public struct Click: Codable, Sendable {
        public var index: Int
        public var sent: Date?
        public var decodedMS: Double?
        public var presentedMS: Double?
    }

    public var path: String
    public var note: String
    public var started: Date
    public var canvas: [Int]
    public var idle: Rate?
    public var interactive: Rate?
    public var clicks: [Click]
    public var decodedMS: Spread?
    public var presentedMS: Spread?
    public var decodeToPresentMS: Spread?
    public var presentIntervalMS: Spread?
    public var drawToTargetMS: Spread?
    public var targetToPresentMS: Spread?
    public var misses: Int

    public var summary: String {
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "–" }
        var lines = ["\(path) \(note) canvas \(canvas.map(String.init).joined(separator: "x"))"]
        if let idle {
            lines.append(
                "idle fps \(f(idle.receivedFPS)) (while arriving \(f(idle.arrivalFPS))) of source \(f(idle.sourceFPS)), skipped \(idle.skippedFrames), interval p99 \(f(idle.intervalMS?.p99)) ms"
            )
        }
        if let interactive {
            lines.append(
                "interactive fps \(f(interactive.receivedFPS)) of source \(f(interactive.sourceFPS)), skipped \(interactive.skippedFrames)"
            )
        }
        if let gap = decodeToPresentMS {
            lines.append(
                "decoded→presented p50 \(f(gap.p50)) p95 \(f(gap.p95)) ms, present interval p50 \(f(presentIntervalMS?.p50)) ms"
            )
        }
        lines.append(
            "touch→decoded p50 \(f(decodedMS?.p50)) p95 \(f(decodedMS?.p95)) max \(f(decodedMS?.max)) ms (n=\(decodedMS?.count ?? 0), misses \(misses))"
        )
        if let presentedMS {
            lines.append(
                "touch→presented p50 \(f(presentedMS.p50)) p95 \(f(presentedMS.p95)) max \(f(presentedMS.max)) ms")
        }
        return lines.joined(separator: "\n")
    }

    static func decodeToPresent(
        _ decoded: [PatternProbe.Mark], _ presented: [PatternProbe.Mark], from start: Double, to end: Double
    ) -> Spread? {
        var gaps: [Double] = []
        var cursor = presented.startIndex
        for mark in decoded where mark.time >= start && mark.time < end {
            while cursor < presented.endIndex, presented[cursor].sequence < mark.sequence { cursor += 1 }
            guard cursor < presented.endIndex else { break }
            gaps.append((presented[cursor].time - mark.time) * 1000)
        }
        return spread(gaps)
    }

    static func intervals(_ marks: [PatternProbe.Mark], from start: Double, to end: Double) -> Spread? {
        let window = marks.filter { $0.time >= start && $0.time < end }
        return spread(zip(window, window.dropFirst()).map { ($1.time - $0.time) * 1000 })
    }

    static func spread(_ values: [Double]) -> Spread? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded()))] }
        return Spread(count: sorted.count, p50: at(0.5), p95: at(0.95), p99: at(0.99), max: sorted.last!)
    }

    static func rate(_ marks: [PatternProbe.Mark], from start: Double, to end: Double) -> Rate? {
        let window = marks.filter { $0.time >= start && $0.time < end }
        guard window.count >= 2, let first = window.first, let last = window.last else { return nil }
        let modulus = 1 << BenchPattern.counterBits
        let plausible = 240
        var skipped = 0
        var misreads = 0
        var span = 0
        var intervals: [Double] = []
        var previous = first.value
        for (a, b) in zip(window, window.dropFirst()) {
            intervals.append((b.time - a.time) * 1000)
            let step = (b.value - previous + modulus) % modulus
            guard step < plausible else {
                misreads += 1
                if (b.value - a.value + modulus) % modulus < plausible { previous = b.value }
                continue
            }
            previous = b.value
            span += step
            if step > 1 { skipped += step - 1 }
        }
        let seconds = end - start
        var buckets = [Int](repeating: 0, count: max(1, Int(seconds.rounded(.up))))
        for mark in window { buckets[min(buckets.count - 1, Int(mark.time - start))] += 1 }
        let elapsed = last.time - first.time
        return Rate(
            seconds: seconds, distinctFrames: window.count, receivedFPS: Double(window.count) / seconds,
            arrivalFPS: Double(window.count - 1) / elapsed, sourceFPS: Double(span) / elapsed, skippedFrames: skipped,
            misreads: misreads, perSecond: buckets,
            intervalMS: spread(intervals))
    }
}

public enum BenchRunner {
    public static func waitForPattern(_ probe: PatternProbe, timeout: Duration = .seconds(30)) async -> CGRect? {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline, !Task.isCancelled {
            if let box = probe.box, probe.hasCounter { return box }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    public static func run(
        probe: PatternProbe, path: String, note: String, clicks: Int = 40, idleSeconds: Double = 10,
        input: BenchInput, log: @Sendable (String) -> Void = { _ in }
    ) async -> BenchReport? {
        guard let box = await waitForPattern(probe) else {
            log("pattern not found")
            return nil
        }
        let canvas = probe.snapshot().canvas
        log("pattern at \(box) on \(Int(canvas.width))x\(Int(canvas.height))")
        let idleStart = CACurrentMediaTime()
        do { try await Task.sleep(for: .seconds(idleSeconds)) } catch { return nil }
        let idleEnd = CACurrentMediaTime()

        var results: [BenchReport.Click] = []
        var misses = 0
        let interactiveStart = CACurrentMediaTime()
        for index in 0..<clicks {
            guard !Task.isCancelled else { return nil }
            guard let current = probe.box else {
                misses += 1
                try? await Task.sleep(for: .milliseconds(300))
                continue
            }
            let before = probe.lastClick ?? -1
            let expected = (before + 1) % (1 << BenchPattern.clickBits)
            let point = BenchPattern.target(in: current)
            let sentAt = Date.now
            let sent = CACurrentMediaTime()
            await input.press(point)
            var decoded: PatternProbe.Mark?
            let deadline = sent + 1.5
            var released = false
            while CACurrentMediaTime() < deadline {
                if let hit = probe.click(after: sent) {
                    decoded = hit
                    break
                }
                if !released, CACurrentMediaTime() - sent > 0.03 {
                    released = true
                    await input.release(point)
                }
                try? await Task.sleep(for: .milliseconds(1))
            }
            if !released { await input.release(point) }
            var presentedMS: Double?
            if let decoded {
                let wait = CACurrentMediaTime() + 0.25
                while CACurrentMediaTime() < wait {
                    if let shown = probe.presentation(of: decoded.sequence) {
                        presentedMS = (shown.time - sent) * 1000
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                if decoded.value != expected { log("click \(index): expected \(expected) saw \(decoded.value)") }
            } else {
                misses += 1
                log("click \(index) miss cells \(probe.cellReport(now: CACurrentMediaTime()))")
            }
            let decodedMS = decoded.map { ($0.time - sent) * 1000 }
            results.append(
                BenchReport.Click(index: index, sent: sentAt, decodedMS: decodedMS, presentedMS: presentedMS))
            log("click \(index) decoded \(decodedMS.map { String(format: "%.1f", $0) } ?? "miss") ms")
            try? await Task.sleep(for: .milliseconds(Int.random(in: 150...350)))
        }
        let interactiveEnd = CACurrentMediaTime()
        let snapshot = probe.snapshot()
        let counters = snapshot.counters
        let presented = results.compactMap(\.presentedMS)
        return BenchReport(
            path: path, note: note, started: Date(timeIntervalSinceNow: idleStart - CACurrentMediaTime()),
            canvas: [Int(canvas.width), Int(canvas.height)],
            idle: BenchReport.rate(counters, from: idleStart, to: idleEnd),
            interactive: BenchReport.rate(counters, from: interactiveStart, to: interactiveEnd),
            clicks: results, decodedMS: BenchReport.spread(results.compactMap(\.decodedMS)),
            presentedMS: BenchReport.spread(presented),
            decodeToPresentMS: BenchReport.decodeToPresent(
                counters, snapshot.presented, from: interactiveStart, to: interactiveEnd),
            presentIntervalMS: BenchReport.intervals(snapshot.presented, from: interactiveStart, to: interactiveEnd),
            drawToTargetMS: BenchReport.spread(probe.stages.leads),
            targetToPresentMS: BenchReport.spread(probe.stages.lates),
            misses: misses)
    }
}
