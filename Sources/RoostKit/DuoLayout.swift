import CoreGraphics

public struct DuoLayout: Equatable, Sendable {
    public enum Arrangement: Sendable, Equatable {
        case display
        case stacked
        case folded
    }

    public static let stackGap: CGFloat = 12
    public static let deckChrome: CGFloat = 62
    public static let stackedPadFraction: CGFloat = 0.25

    public let arrangement: Arrangement
    public let screen: CGRect
    public let deck: CGRect?

    public static func make(
        size: CGSize, topInset: CGFloat = 0, bottomInset: CGFloat = 0, fold: CGRect?, stacks: Bool,
        remoteAspect: CGFloat
    ) -> DuoLayout {
        if stacks { return stacked(size: size, remoteAspect: remoteAspect) }
        if let fold, let layout = folded(size: size, fold: fold) { return layout }
        let screen = CGRect(x: 0, y: -topInset, width: size.width, height: size.height + topInset + bottomInset)
        return DuoLayout(arrangement: .display, screen: screen, deck: nil)
    }

    private static func folded(size: CGSize, fold: CGRect) -> DuoLayout? {
        if fold.height > fold.width {
            guard fold.minX > 0, fold.maxX < size.width else { return nil }
            return DuoLayout(
                arrangement: .folded,
                screen: CGRect(x: 0, y: 0, width: fold.minX, height: size.height),
                deck: CGRect(x: fold.maxX, y: 0, width: size.width - fold.maxX, height: size.height))
        }
        guard fold.minY > 0, fold.maxY < size.height else { return nil }
        return DuoLayout(
            arrangement: .folded,
            screen: CGRect(x: 0, y: 0, width: size.width, height: fold.minY),
            deck: CGRect(x: 0, y: fold.maxY, width: size.width, height: size.height - fold.maxY))
    }

    private static func stacked(size: CGSize, remoteAspect: CGFloat) -> DuoLayout {
        let aspect = remoteAspect > 0 ? remoteAspect : 16 / 9
        let fitted = (size.width / aspect).rounded()
        let fittedDeck = size.height - min(fitted, size.height * 0.45) - stackGap
        let pad = max(fittedDeck - deckChrome, 0) * stackedPadFraction
        let screenHeight = max(size.height - stackGap - deckChrome - pad, 0)
        let top = screenHeight + stackGap
        return DuoLayout(
            arrangement: .stacked,
            screen: CGRect(x: 0, y: 0, width: size.width, height: screenHeight),
            deck: CGRect(x: 0, y: top, width: size.width, height: max(size.height - top, 0)))
    }
}
