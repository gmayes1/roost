import CoreGraphics

struct UpscaleSize: Equatable, Sendable {
    let width: Int
    let height: Int

    static let maximumScale = 3.0
    static let maximumPixels = 4096 * 4096

    init?(source: (width: Int, height: Int), target: CGSize) {
        guard source.width > 0, source.height > 0 else { return nil }
        let width = Int(target.width.rounded())
        let height = Int(target.height.rounded())
        guard width > source.width, height > source.height, width <= 16384, height <= 16384,
            Double(width) <= Double(source.width) * Self.maximumScale,
            width * height <= Self.maximumPixels
        else { return nil }
        self.width = width
        self.height = height
    }

    func pixelRect(at origin: CGPoint, scale: CGFloat) -> CGRect {
        CGRect(
            x: (origin.x * scale).rounded(), y: (origin.y * scale).rounded(), width: CGFloat(width),
            height: CGFloat(height))
    }
}
