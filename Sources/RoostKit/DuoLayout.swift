import CoreGraphics

public enum DuoPosture: Sendable, Equatable {
    case unknown
    case closed
    case partiallyOpen
    case fullyOpen
}

public enum DuoLayout: Equatable, Sendable {
    case display
    case split(screen: CGRect, deck: CGRect)

    public static let foldGap: CGFloat = 12
    public static let deckChrome: CGFloat = 62
    public static let closedPadFraction: CGFloat = 0.25

    public static func make(posture: DuoPosture, content: CGRect, window: CGSize, remoteAspect: CGFloat) -> DuoLayout {
        let local = CGRect(origin: .zero, size: content.size)
        switch posture {
        case .unknown, .fullyOpen:
            return .display
        case .partiallyOpen:
            if window.height > window.width {
                let fold = window.height / 2 - content.minY
                guard fold > 0, fold < local.height else { return .display }
                let screen = CGRect(x: 0, y: 0, width: local.width, height: fold - foldGap)
                let deck = CGRect(x: 0, y: fold + foldGap, width: local.width, height: local.height - fold - foldGap)
                return .split(screen: screen, deck: deck)
            } else {
                let fold = window.width / 2 - content.minX
                guard fold > 0, fold < local.width else { return .display }
                let screen = CGRect(x: 0, y: 0, width: fold - foldGap, height: local.height)
                let deck = CGRect(x: fold + foldGap, y: 0, width: local.width - fold - foldGap, height: local.height)
                return .split(screen: screen, deck: deck)
            }
        case .closed:
            let aspect = remoteAspect > 0 ? remoteAspect : 16 / 9
            let fitted = (local.width / aspect).rounded()
            let fittedDeck = local.height - min(fitted, local.height * 0.45) - foldGap
            let pad = max(fittedDeck - deckChrome, 0) * closedPadFraction
            let screenHeight = local.height - foldGap - deckChrome - pad
            let screen = CGRect(x: 0, y: 0, width: local.width, height: screenHeight)
            let deck = CGRect(
                x: 0, y: screenHeight + foldGap, width: local.width, height: local.height - screenHeight - foldGap)
            return .split(screen: screen, deck: deck)
        }
    }
}
