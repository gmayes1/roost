import CoreGraphics
import Testing
@testable import RoostKit

@Suite struct DuoLayoutTests {
    let aspect: CGFloat = 16 / 9

    @Test func openIsDisplay() {
        let layout = DuoLayout.make(posture: .fullyOpen, content: CGRect(x: 0, y: 82, width: 867, height: 553), window: CGSize(width: 951, height: 669), remoteAspect: aspect)
        #expect(layout == .display)
    }

    @Test func unknownHingeIsDisplay() {
        let layout = DuoLayout.make(posture: .unknown, content: CGRect(x: 0, y: 0, width: 382, height: 644), window: CGSize(width: 466, height: 678), remoteAspect: aspect)
        #expect(layout == .display)
    }

    @Test func halfOpenPortraitSplitsAtHorizontalFold() throws {
        let layout = DuoLayout.make(posture: .partiallyOpen, content: CGRect(x: 0, y: 82, width: 669, height: 835), window: CGSize(width: 669, height: 951), remoteAspect: aspect)
        let (screen, deck) = try #require(layout.split)
        let fold: CGFloat = 951.0 / 2 - 82
        #expect(screen == CGRect(x: 0, y: 0, width: 669, height: fold - DuoLayout.foldGap))
        #expect(deck.minY == fold + DuoLayout.foldGap)
        #expect(deck.maxY == 835)
    }

    @Test func halfOpenLandscapeSplitsAtVerticalFold() throws {
        let layout = DuoLayout.make(posture: .partiallyOpen, content: CGRect(x: 0, y: 0, width: 867, height: 635), window: CGSize(width: 951, height: 669), remoteAspect: aspect)
        let (screen, deck) = try #require(layout.split)
        #expect(screen.width == 951.0 / 2 - DuoLayout.foldGap)
        #expect(deck.minX == 951.0 / 2 + DuoLayout.foldGap)
        #expect(deck.maxX == 867)
    }

    @Test func closedPutsScreenOnTopAndDeckBelow() throws {
        let layout = DuoLayout.make(posture: .closed, content: CGRect(x: 0, y: 0, width: 382, height: 644), window: CGSize(width: 466, height: 678), remoteAspect: aspect)
        let (screen, deck) = try #require(layout.split)
        let fittedPad = 644 - (382 / aspect).rounded() - DuoLayout.foldGap - DuoLayout.deckChrome
        #expect(deck.height - DuoLayout.deckChrome == fittedPad * 0.25)
        #expect(deck.minY == screen.maxY + DuoLayout.foldGap)
        #expect(deck.maxY == 644)
        #expect(screen.height > (382 / aspect).rounded())
    }
}

@Suite struct TrackpadTests {
    typealias T = Trackpad.Touch

    @Test func oneFingerMoves() {
        var pad = Trackpad()
        #expect(pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0) == [])
        #expect(pad.update([T(id: 1, location: CGPoint(x: 30, y: 15))], at: 0.05) == [.move(dx: 20, dy: 5)])
        #expect(pad.update([T(id: 1, location: CGPoint(x: 30, y: 15), ended: true)], at: 0.5) == [])
    }

    @Test func quickTapClicks() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0)
        #expect(pad.update([T(id: 1, location: CGPoint(x: 11, y: 10), ended: true)], at: 0.1) == [.move(dx: 1, dy: 0), .click(right: false)])
    }

    @Test func twoFingerTapRightClicks() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10)), T(id: 2, location: CGPoint(x: 40, y: 10))], at: 0)
        let actions = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10), ended: true), T(id: 2, location: CGPoint(x: 40, y: 10), ended: true)], at: 0.1)
        #expect(actions == [.click(right: true)])
    }

    @Test func twoFingersScrollWithoutMovingPointer() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 100)), T(id: 2, location: CGPoint(x: 40, y: 100))], at: 0)
        let actions = pad.update([T(id: 1, location: CGPoint(x: 10, y: 75)), T(id: 2, location: CGPoint(x: 40, y: 75))], at: 0.05)
        #expect(actions == [.scroll(dx: 0, dy: 2)])
    }

    @Test func spreadingTwoFingersZoomsWithoutScrolling() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 100, y: 50)), T(id: 2, location: CGPoint(x: 140, y: 50))], at: 0)
        let first = pad.update([T(id: 1, location: CGPoint(x: 90, y: 50)), T(id: 2, location: CGPoint(x: 150, y: 50))], at: 0.05)
        let second = pad.update([T(id: 1, location: CGPoint(x: 80, y: 50)), T(id: 2, location: CGPoint(x: 160, y: 50))], at: 0.1)
        #expect(first == [.zoom(scale: 60.0 / 40.0)])
        #expect(second == [.zoom(scale: 80.0 / 60.0)])
        let end = pad.update([T(id: 1, location: CGPoint(x: 80, y: 50), ended: true), T(id: 2, location: CGPoint(x: 160, y: 50), ended: true)], at: 0.5)
        #expect(end == [])
    }

    @Test func fingerLiftingMidScrollDoesNotJumpPointer() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 100)), T(id: 2, location: CGPoint(x: 40, y: 100))], at: 0)
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 70)), T(id: 2, location: CGPoint(x: 40, y: 70), ended: true)], at: 0.05)
        let actions = pad.update([T(id: 1, location: CGPoint(x: 60, y: 70))], at: 0.1)
        #expect(!actions.contains { if case .move = $0 { true } else { false } })
        #expect(pad.update([T(id: 1, location: CGPoint(x: 60, y: 70), ended: true)], at: 0.6) == [])
    }

    @Test func tapThenTouchDownDrags() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0)
        #expect(pad.update([T(id: 1, location: CGPoint(x: 10, y: 10), ended: true)], at: 0.1) == [.click(right: false)])
        #expect(pad.update([T(id: 2, location: CGPoint(x: 10, y: 10))], at: 0.25) == [.press])
        #expect(pad.update([T(id: 2, location: CGPoint(x: 50, y: 10))], at: 0.4) == [.move(dx: 40, dy: 0)])
        #expect(pad.update([T(id: 2, location: CGPoint(x: 50, y: 10), ended: true)], at: 0.6) == [.release])
    }

    @Test func slowSecondTouchDoesNotDrag() {
        var pad = Trackpad()
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10))], at: 0)
        _ = pad.update([T(id: 1, location: CGPoint(x: 10, y: 10), ended: true)], at: 0.1)
        #expect(pad.update([T(id: 2, location: CGPoint(x: 10, y: 10))], at: 1.0) == [])
    }
}

@Suite struct ScrollAccumulatorTests {
    @Test func wheelUpScrollsUpAndCarriesRemainder() {
        var wheel = ScrollAccumulator(step: 10)
        wheel.begin()
        #expect(wheel.ticks(for: CGPoint(x: 0, y: 15)) == (0, -1))
        #expect(wheel.ticks(for: CGPoint(x: 0, y: 25)) == (0, -1))
        #expect(wheel.ticks(for: CGPoint(x: 0, y: -10)) == (0, 3))
    }

    @Test func beginResets() {
        var wheel = ScrollAccumulator(step: 10)
        _ = wheel.ticks(for: CGPoint(x: 0, y: 9))
        wheel.begin()
        #expect(wheel.ticks(for: CGPoint(x: 0, y: 9)) == (0, 0))
    }
}

private extension DuoLayout {
    var split: (screen: CGRect, deck: CGRect)? {
        if case .split(let screen, let deck) = self { return (screen, deck) }
        return nil
    }
}
