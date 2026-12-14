import CoreGraphics

public enum BenchPattern {
    public static let columns = 8
    public static let rows = 4
    public static let cell: CGFloat = 48
    public static let gap: CGFloat = 8
    public static let counterBits = 16
    public static let clickBits = 8

    public static var size: CGSize {
        CGSize(
            width: gap + CGFloat(columns) * (cell + gap),
            height: gap + CGFloat(rows) * (cell + gap))
    }

    public static func cellFrame(column: Int, row: Int) -> CGRect {
        CGRect(
            x: gap + CGFloat(column) * (cell + gap), y: gap + CGFloat(row) * (cell + gap),
            width: cell, height: cell)
    }

    public static func counterCell(bit: Int) -> (column: Int, row: Int) {
        (bit % columns, bit / columns)
    }

    public static func clickCell(bit: Int) -> (column: Int, row: Int) { (bit, 2) }

    public static let targetRow = 3

    public static func gray(_ value: Int) -> Int { value ^ (value >> 1) }

    public static func fromGray(_ gray: Int) -> Int {
        var value = gray
        var shift = gray >> 1
        while shift != 0 {
            value ^= shift
            shift >>= 1
        }
        return value
    }

    public static func bits(_ value: Int, count: Int) -> [Bool] {
        let g = gray(value)
        return (0..<count).map { g & (1 << (count - 1 - $0)) != 0 }
    }

    public static func value(_ bits: [Bool]) -> Int {
        fromGray(bits.reduce(0) { ($0 << 1) | ($1 ? 1 : 0) })
    }

    public static func cellCenter(column: Int, row: Int, in box: CGRect) -> CGPoint {
        let frame = cellFrame(column: column, row: row)
        let sx = box.width / size.width
        let sy = box.height / size.height
        return CGPoint(x: box.minX + frame.midX * sx, y: box.minY + frame.midY * sy)
    }

    public static func target(in box: CGRect) -> CGPoint {
        let left = cellCenter(column: 0, row: targetRow, in: box)
        let right = cellCenter(column: columns - 1, row: targetRow, in: box)
        return CGPoint(x: (left.x + right.x) / 2, y: left.y)
    }
}
