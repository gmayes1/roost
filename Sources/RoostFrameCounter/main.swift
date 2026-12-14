import AppKit
import QuartzCore
import RoostKit

@MainActor
final class PatternView: NSView {
    private var counter = 0
    private var clicks = 0
    private var cells: [CALayer] = []
    private var link: CADisplayLink?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let root = CALayer()
        root.isGeometryFlipped = true
        root.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).cgColor
        layer = root
        for row in 0..<BenchPattern.rows {
            for column in 0..<BenchPattern.columns {
                let cell = CALayer()
                cell.frame = BenchPattern.cellFrame(column: column, row: row)
                cell.backgroundColor = NSColor.black.cgColor
                root.addSublayer(cell)
                cells.append(cell)
            }
        }
        render()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        counter += 1
        render()
    }

    override func mouseDown(with event: NSEvent) {
        clicks += 1
        render()
        note("down \(clicks) count=\(event.clickCount)")
    }

    override func mouseUp(with event: NSEvent) {
        note("up count=\(event.clickCount)")
    }

    private func note(_ line: String) {
        FileHandle.standardError.write(
            Data("\(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) \(line)\n".utf8))
    }

    private func render() {
        let bits =
            BenchPattern.bits(counter % 65536, count: 16) + BenchPattern.bits(clicks % 256, count: 8)
            + [Bool](repeating: clicks % 2 == 1, count: 8)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (cell, on) in zip(cells, bits) {
            cell.backgroundColor = on ? NSColor.white.cgColor : NSColor.black.cgColor
        }
        CATransaction.commit()
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    var windows: [NSPanel] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        place()
        Task {
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didChangeScreenParametersNotification)
            {
                place()
            }
        }
    }

    func place() {
        for window in windows {
            window.contentView = nil
            window.close()
        }
        windows = NSScreen.screens.map(window(on:))
        let screens = NSScreen.screens.map { "\($0.localizedName) \($0.frame)" }.joined(separator: ", ")
        FileHandle.standardError.write(
            Data("\(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) screens: \(screens)\n".utf8))
    }

    func window(on screen: NSScreen) -> NSPanel {
        let size = BenchPattern.size
        let visible = screen.visibleFrame
        let origin = NSPoint(x: visible.minX + 40, y: visible.maxY - 40 - size.height)
        let window = NSPanel(
            contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isOpaque = true
        window.hasShadow = false
        window.contentView = PatternView(frame: NSRect(origin: .zero, size: size))
        window.orderFrontRegardless()
        return window
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
