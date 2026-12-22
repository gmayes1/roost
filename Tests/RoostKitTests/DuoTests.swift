import CoreGraphics
import Testing

@testable import RoostKit

@Suite struct DuoLayoutTests {
    let aspect: CGFloat = 16 / 9

    @Test func `Roomy window shows the picture under the bars`() {
        let layout = DuoLayout.make(
            size: CGSize(width: 867, height: 553), topInset: 82, bottomInset: 34, fold: nil, stacks: false,
            remoteAspect: aspect)
        #expect(layout.arrangement == .display)
        #expect(layout.screen == CGRect(x: 0, y: -82, width: 867, height: 669))
        #expect(layout.deck == nil)
    }

    @Test func `Sideways fold puts the deck below it`() throws {
        let fold = CGRect(x: 0, y: 380, width: 669, height: 27)
        let layout = DuoLayout.make(
            size: CGSize(width: 669, height: 835), topInset: 82, fold: fold, stacks: false, remoteAspect: aspect)
        let deck = try #require(layout.deck)
        #expect(layout.arrangement == .folded)
        #expect(layout.screen == CGRect(x: 0, y: 0, width: 669, height: 380))
        #expect(deck == CGRect(x: 0, y: 407, width: 669, height: 428))
    }

    @Test func `Upright fold puts the deck beside it`() throws {
        let fold = CGRect(x: 462, y: 0, width: 27, height: 635)
        let layout = DuoLayout.make(
            size: CGSize(width: 867, height: 635), fold: fold, stacks: false, remoteAspect: aspect)
        let deck = try #require(layout.deck)
        #expect(layout.screen == CGRect(x: 0, y: 0, width: 462, height: 635))
        #expect(deck == CGRect(x: 489, y: 0, width: 378, height: 635))
    }

    @Test func `Narrow window ignores a fold reported while closing`() {
        let layout = DuoLayout.make(
            size: CGSize(width: 390, height: 635), fold: CGRect(x: 0, y: 455, width: 669, height: 40), stacks: true,
            remoteAspect: aspect)
        #expect(layout.arrangement == .stacked)
    }

    @Test func `Narrow window puts screen on top and deck below`() throws {
        let layout = DuoLayout.make(
            size: CGSize(width: 382, height: 644), fold: nil, stacks: true, remoteAspect: aspect)
        let deck = try #require(layout.deck)
        let fittedPad = 644 - (382 / aspect).rounded() - DuoLayout.stackGap - DuoLayout.deckChrome
        #expect(deck.height - DuoLayout.deckChrome == fittedPad * 0.25)
        #expect(deck.minY == layout.screen.maxY + DuoLayout.stackGap)
        #expect(deck.maxY == 644)
        #expect(layout.screen.height > (382 / aspect).rounded())
    }

    @Test(arguments: [0, 40, 120])
    func `Keyboard squeezing a narrow window never makes a negative size`(height: CGFloat) throws {
        let layout = DuoLayout.make(
            size: CGSize(width: 382, height: height), fold: nil, stacks: true, remoteAspect: aspect)
        #expect(layout.screen.height >= 0)
        #expect(try #require(layout.deck).height >= 0)
    }
}

@Suite struct TrackpadTests {
    typealias T = Trackpad.Touch

    @Test func `One finger moves`() {
        var pad = Trackpad()
        #expect(pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0) == [])
        #expect(pad.update([T(id: 1, location: CGPoint(x: 30, y: 15))], at: 0.05) == [.move(dx: 20, dy: 5)])
        #expect(pad.update([T(id: 1, location: CGPoint(x: 30, y: 15), ended: true)], at: 0.5) == [])
    }

    @Test func `Quick tap clicks`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0)
        #expect(
            pad.update([T(id: 1, location: CGPoint(x: 11, y: 10), ended: true)], at: 0.1) == [
                .move(dx: 1, dy: 0), .click(right: false),
            ])
    }

    @Test func `Two finger tap right clicks`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10)), T(id: 2, location: CGPoint(x: 40, y: 10))], at: 0)
        let actions = pad.update(
            [
                T(id: 1, location: CGPoint(x: 10, y: 10), ended: true),
                T(id: 2, location: CGPoint(x: 40, y: 10), ended: true),
            ], at: 0.1)
        #expect(actions == [.click(right: true)])
    }

    @Test func `Two fingers scroll without moving pointer`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 100)), T(id: 2, location: CGPoint(x: 40, y: 100))], at: 0)
        let actions = pad.update(
            [T(id: 1, location: CGPoint(x: 10, y: 75)), T(id: 2, location: CGPoint(x: 40, y: 75))], at: 0.05)
        #expect(actions == [.scroll(dx: 0, dy: 2)])
    }

    @Test func `Motion spent deciding still scrolls`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 100)), T(id: 2, location: CGPoint(x: 40, y: 100))], at: 0)
        var actions: [Trackpad.Action] = []
        for step in 1...10 {
            let y = 100 - CGFloat(step) * 3
            actions += pad.update(
                [T(id: 1, location: CGPoint(x: 10, y: y)), T(id: 2, location: CGPoint(x: 40, y: y))],
                at: Double(step) * 0.016)
        }
        let ticks = actions.reduce(0) { total, action in
            if case .scroll(_, let dy) = action { return total + dy }
            return total
        }
        #expect(ticks == 3)
    }

    @Test func `Spreading two fingers zooms without scrolling`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 100, y: 50)), T(id: 2, location: CGPoint(x: 140, y: 50))], at: 0)
        let first = pad.update(
            [T(id: 1, location: CGPoint(x: 90, y: 50)), T(id: 2, location: CGPoint(x: 150, y: 50))], at: 0.05)
        let second = pad.update(
            [T(id: 1, location: CGPoint(x: 80, y: 50)), T(id: 2, location: CGPoint(x: 160, y: 50))], at: 0.1)
        #expect(first == [.zoom(scale: 60.0 / 40.0)])
        #expect(second == [.zoom(scale: 80.0 / 60.0)])
        let end = pad.update(
            [
                T(id: 1, location: CGPoint(x: 80, y: 50), ended: true),
                T(id: 2, location: CGPoint(x: 160, y: 50), ended: true),
            ], at: 0.5)
        #expect(end == [])
    }

    @Test func `Finger lifting mid-scroll does not jump the pointer`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 100)), T(id: 2, location: CGPoint(x: 40, y: 100))], at: 0)
        _ = pad.update(
            [T(id: 1, location: CGPoint(x: 10, y: 70)), T(id: 2, location: CGPoint(x: 40, y: 70), ended: true)],
            at: 0.05)
        let actions = pad.update([T(id: 1, location: CGPoint(x: 60, y: 70))], at: 0.1)
        #expect(!actions.contains { if case .move = $0 { true } else { false } })
        #expect(pad.update([T(id: 1, location: CGPoint(x: 60, y: 70), ended: true)], at: 0.6) == [])
    }

    @Test func `Tap then touch down drags`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0)
        #expect(pad.update([T(id: 1, location: CGPoint(x: 10, y: 10), ended: true)], at: 0.1) == [.click(right: false)])
        #expect(pad.update([T(id: 2, location: CGPoint(x: 10, y: 10))], at: 0.25) == [.press])
        #expect(pad.update([T(id: 2, location: CGPoint(x: 50, y: 10))], at: 0.4) == [.move(dx: 40, dy: 0)])
        #expect(pad.update([T(id: 2, location: CGPoint(x: 50, y: 10), ended: true)], at: 0.6) == [.release])
    }

    @Test func `Slow second touch does not drag`() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0)
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10), ended: true)], at: 0.1)
        #expect(pad.update([T(id: 2, location: CGPoint(x: 10, y: 10))], at: 1.0) == [])
    }
}

@Suite struct ScrollAccumulatorTests {
    @Test func `Wheel up scrolls up and carries remainder`() {
        var wheel = ScrollAccumulator(step: 10)
        wheel.begin()
        #expect(wheel.ticks(for: CGPoint(x: 0, y: 15)) == (0, -1))
        #expect(wheel.ticks(for: CGPoint(x: 0, y: 25)) == (0, -1))
        #expect(wheel.ticks(for: CGPoint(x: 0, y: -10)) == (0, 3))
    }

    @Test func `Begin resets`() {
        var wheel = ScrollAccumulator(step: 10)
        _ = wheel.ticks(for: CGPoint(x: 0, y: 9))
        wheel.begin()
        #expect(wheel.ticks(for: CGPoint(x: 0, y: 9)) == (0, 0))
    }
}
