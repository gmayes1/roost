/// X11 keysyms used by RFB KeyEvent messages.
public enum Keysym {
    public static let backspace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let returnKey: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let delete: UInt32 = 0xFFFF
    public static let home: UInt32 = 0xFF50
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let end: UInt32 = 0xFF57
    public static let shift: UInt32 = 0xFFE1
    public static let control: UInt32 = 0xFFE3
    public static let option: UInt32 = 0xFFE9
    public static let command: UInt32 = 0xFFE7

    public static func function(_ number: Int) -> UInt32 { 0xFFBE + UInt32(number - 1) }

    public static func character(_ scalar: Unicode.Scalar) -> UInt32 {
        switch scalar.value {
        case 0x0A, 0x0D: returnKey
        case 0x09: tab
        case 0x08: backspace
        case 0x1B: escape
        case 0x7F: delete
        case 0x20...0x7E, 0xA0...0xFF: scalar.value
        default: 0x0100_0000 | scalar.value
        }
    }

    public static func needsShift(_ scalar: Unicode.Scalar) -> Bool {
        if ("A"..."Z").contains(scalar) { return true }
        return "~!@#$%^&*()_+{}|:\"<>?".unicodeScalars.contains(scalar)
    }
}
