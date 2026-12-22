import SwiftUI

nonisolated enum Palette {
    static let leaf = Color(red: 0.184, green: 0.420, blue: 0.310)
    static let moss = Color(red: 0.102, green: 0.247, blue: 0.184)
    static let cream = Color(red: 0.984, green: 0.953, blue: 0.882)
    static let sand = Color(red: 0.863, green: 0.796, blue: 0.639)
    static let ink = Color(red: 0.090, green: 0.078, blue: 0.059)
    static let hollow = Color(red: 0.255, green: 0.196, blue: 0.125)
    static let bark = Color(red: 0.353, green: 0.325, blue: 0.263)
    static let roof = Color(red: 0.894, green: 0.341, blue: 0.180)
    static let brick = Color(red: 0.663, green: 0.204, blue: 0.078)
    static let yolk = Color(red: 0.949, green: 0.714, blue: 0.196)
}

nonisolated enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
}

nonisolated enum Radius {
    static let key: CGFloat = 8
    static let board: CGFloat = 12
    static let deck: CGFloat = 20
}

nonisolated enum Motion {
    static let arrive = Animation.spring(duration: 0.3, bounce: 0)
    static let leave = Animation.easeOut(duration: 0.2)
    static let swap = Animation.snappy(duration: 0.2)
    static let hop = Animation.spring(duration: 0.35, bounce: 0.35)
    static let iris = Animation.timingCurve(0.7, 0, 0.2, 1, duration: 0.6)
}
