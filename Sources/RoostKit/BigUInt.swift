import Foundation

/// Fixed-purpose unsigned big integer for finite-field Diffie-Hellman.
/// Limbs are little-endian UInt64.
struct BigUInt: Equatable, Sendable {
    var limbs: [UInt64]

    init(limbs: [UInt64]) {
        self.limbs = limbs
        normalize()
    }

    init(_ value: UInt64) {
        self.init(limbs: [value])
    }

    init(bigEndian bytes: some Collection<UInt8>) {
        var limbs = [UInt64](repeating: 0, count: (bytes.count + 7) / 8)
        for (index, byte) in bytes.reversed().enumerated() {
            limbs[index / 8] |= UInt64(byte) << (UInt64(index % 8) * 8)
        }
        self.init(limbs: limbs)
    }

    func bigEndianBytes(count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        for index in 0..<count {
            let limb = index / 8
            guard limb < limbs.count else { break }
            out[count - 1 - index] = UInt8(truncatingIfNeeded: limbs[limb] >> (UInt64(index % 8) * 8))
        }
        return out
    }

    var isZero: Bool { limbs.allSatisfy { $0 == 0 } }

    var bitWidth: Int {
        guard let last = limbs.last, last != 0 else { return 0 }
        return (limbs.count - 1) * 64 + (64 - last.leadingZeroBitCount)
    }

    func bit(_ index: Int) -> Bool {
        let limb = index / 64
        guard limb < limbs.count else { return false }
        return (limbs[limb] >> UInt64(index % 64)) & 1 == 1
    }

    private mutating func normalize() {
        while limbs.count > 1, limbs.last == 0 { limbs.removeLast() }
        if limbs.isEmpty { limbs = [0] }
    }

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        compare(lhs.limbs, rhs.limbs) < 0
    }

    fileprivate static func compare(_ a: [UInt64], _ b: [UInt64]) -> Int {
        let count = max(a.count, b.count)
        for index in stride(from: count - 1, through: 0, by: -1) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// self^exponent mod modulus, using Montgomery multiplication. Modulus must be odd.
    func power(_ exponent: BigUInt, modulus: BigUInt) -> BigUInt {
        let context = Montgomery(modulus: modulus)
        var result = context.one
        let base = context.toMontgomery(self)
        for index in stride(from: exponent.bitWidth - 1, through: 0, by: -1) {
            result = context.multiply(result, result)
            if exponent.bit(index) {
                result = context.multiply(result, base)
            }
        }
        return BigUInt(limbs: context.fromMontgomery(result))
    }
}

private struct Montgomery {
    let modulus: [UInt64]
    let count: Int
    let inverse: UInt64
    let rSquared: [UInt64]
    let one: [UInt64]

    init(modulus value: BigUInt) {
        precondition(value.limbs[0] & 1 == 1, "Montgomery modulus must be odd")
        modulus = value.limbs
        count = modulus.count

        var inv: UInt64 = 1
        for _ in 0..<6 { inv = inv &* (2 &- modulus[0] &* inv) }
        inverse = 0 &- inv

        var r = [UInt64](repeating: 0, count: count)
        r[0] = 1
        for _ in 0..<(2 * 64 * count) {
            Montgomery.doubleMod(&r, modulus)
        }
        rSquared = r

        var unit = [UInt64](repeating: 0, count: count)
        unit[0] = 1
        one = Montgomery.multiply(unit, rSquared, modulus: modulus, inverse: inverse)
    }

    private static func doubleMod(_ value: inout [UInt64], _ modulus: [UInt64]) {
        var carry: UInt64 = 0
        for index in value.indices {
            let next = value[index] >> 63
            value[index] = (value[index] << 1) | carry
            carry = next
        }
        if carry == 1 || BigUInt.compare(value, modulus) >= 0 {
            subtract(&value, modulus)
        }
    }

    private static func subtract(_ value: inout [UInt64], _ other: [UInt64]) {
        var borrow: UInt64 = 0
        for index in value.indices {
            let (d1, o1) = value[index].subtractingReportingOverflow(other[index])
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            value[index] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
    }

    func toMontgomery(_ value: BigUInt) -> [UInt64] {
        var padded = value.limbs
        if padded.count > count || BigUInt.compare(padded, modulus) >= 0 {
            padded = BigUInt.reduce(value, modulus: BigUInt(limbs: modulus)).limbs
        }
        padded += [UInt64](repeating: 0, count: count - padded.count)
        return multiply(padded, rSquared)
    }

    func fromMontgomery(_ value: [UInt64]) -> [UInt64] {
        var unit = [UInt64](repeating: 0, count: count)
        unit[0] = 1
        return multiply(value, unit)
    }

    func multiply(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        Montgomery.multiply(a, b, modulus: modulus, inverse: inverse)
    }

    /// CIOS Montgomery product a * b * R^-1 mod n.
    static func multiply(_ a: [UInt64], _ b: [UInt64], modulus n: [UInt64], inverse: UInt64) -> [UInt64] {
        let s = n.count
        var t = [UInt64](repeating: 0, count: s + 2)
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                n.withUnsafeBufferPointer { n in
                    t.withUnsafeMutableBufferPointer { t in
                        for i in 0..<s {
                            var carry: UInt64 = 0
                            let bi = b[i]
                            for j in 0..<s {
                                let (hi, lo) = a[j].multipliedFullWidth(by: bi)
                                let (s1, c1) = lo.addingReportingOverflow(t[j])
                                let (s2, c2) = s1.addingReportingOverflow(carry)
                                t[j] = s2
                                carry = hi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
                            }
                            let (sum, overflow) = t[s].addingReportingOverflow(carry)
                            t[s] = sum
                            t[s + 1] = overflow ? 1 : 0

                            let m = t[0] &* inverse
                            let (hi0, lo0) = m.multipliedFullWidth(by: n[0])
                            let (_, c0) = lo0.addingReportingOverflow(t[0])
                            carry = hi0 &+ (c0 ? 1 : 0)
                            for j in 1..<s {
                                let (hi, lo) = m.multipliedFullWidth(by: n[j])
                                let (s1, c1) = lo.addingReportingOverflow(t[j])
                                let (s2, c2) = s1.addingReportingOverflow(carry)
                                t[j - 1] = s2
                                carry = hi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
                            }
                            let (sum2, overflow2) = t[s].addingReportingOverflow(carry)
                            t[s - 1] = sum2
                            t[s] = t[s + 1] &+ (overflow2 ? 1 : 0)
                        }
                    }
                }
            }
        }
        var result = Array(t[0..<s])
        if t[s] != 0 || BigUInt.compare(result, n) >= 0 {
            subtract(&result, n)
        }
        return result
    }
}

extension BigUInt {
    /// Slow reduction by shift-and-subtract; used only for out-of-range inputs.
    static func reduce(_ value: BigUInt, modulus: BigUInt) -> BigUInt {
        var remainder = [UInt64](repeating: 0, count: modulus.limbs.count + 1)
        let modulusPadded = modulus.limbs + [0]
        for index in stride(from: value.bitWidth - 1, through: 0, by: -1) {
            var carry: UInt64 = value.bit(index) ? 1 : 0
            for limb in remainder.indices {
                let next = remainder[limb] >> 63
                remainder[limb] = (remainder[limb] << 1) | carry
                carry = next
            }
            if compare(remainder, modulusPadded) >= 0 {
                var borrow: UInt64 = 0
                for limb in remainder.indices {
                    let (d1, o1) = remainder[limb].subtractingReportingOverflow(modulusPadded[limb])
                    let (d2, o2) = d1.subtractingReportingOverflow(borrow)
                    remainder[limb] = d2
                    borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
                }
            }
        }
        return BigUInt(limbs: remainder)
    }
}

extension BigUInt {
    static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var out = [UInt64](repeating: 0, count: count + 1)
        var carry: UInt64 = 0
        for i in 0..<count {
            let a = i < lhs.limbs.count ? lhs.limbs[i] : 0
            let b = i < rhs.limbs.count ? rhs.limbs[i] : 0
            let (s1, o1) = a.addingReportingOverflow(b)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        out[count] = carry
        return BigUInt(limbs: out)
    }

    /// `lhs - rhs`, which must not be negative.
    static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(!(lhs < rhs), "BigUInt subtraction underflow")
        var out = lhs.limbs
        var borrow: UInt64 = 0
        for i in out.indices {
            let b = i < rhs.limbs.count ? rhs.limbs[i] : 0
            let (d1, o1) = out[i].subtractingReportingOverflow(b)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return BigUInt(limbs: out)
    }

    static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        var out = [UInt64](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in lhs.limbs.indices {
            var carry: UInt64 = 0
            let a = lhs.limbs[i]
            guard a != 0 else { continue }
            for j in rhs.limbs.indices {
                let (hi, lo) = a.multipliedFullWidth(by: rhs.limbs[j])
                let (s1, c1) = lo.addingReportingOverflow(out[i + j])
                let (s2, c2) = s1.addingReportingOverflow(carry)
                out[i + j] = s2
                carry = hi &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
            out[i + rhs.limbs.count] = carry
        }
        return BigUInt(limbs: out)
    }

    static func % (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        lhs < rhs ? lhs : reduce(lhs, modulus: rhs)
    }
}
