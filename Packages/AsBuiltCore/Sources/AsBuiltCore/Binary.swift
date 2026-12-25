import Foundation

public enum FormatError: LocalizedError, CustomStringConvertible {
    case empty(String)
    case notPLY
    case unsupported(String)
    case truncated
    case badFile(String)

    /// The app shows `localizedDescription`, which would otherwise be a bare code.
    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .empty(let what): return "Nothing to export: \(what) is empty."
        case .notPLY: return "Not a PLY file."
        case .unsupported(let what): return "Unsupported file layout: \(what)."
        case .truncated: return "File is truncated."
        case .badFile(let what): return "Unreadable file: \(what)."
        }
    }
}

/// Little-endian binary writer used by every exporter.
public struct ByteWriter {
    public private(set) var bytes: [UInt8] = []

    public init(capacity: Int = 0) {
        bytes.reserveCapacity(capacity)
    }

    public var count: Int { bytes.count }
    public var data: Data { Data(bytes) }

    public mutating func u8(_ v: UInt8) { bytes.append(v) }
    public mutating func i8(_ v: Int8) { bytes.append(UInt8(bitPattern: v)) }

    public mutating func u16(_ v: UInt16) {
        bytes.append(UInt8(truncatingIfNeeded: v))
        bytes.append(UInt8(truncatingIfNeeded: v >> 8))
    }

    public mutating func u32(_ v: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: v))
        bytes.append(UInt8(truncatingIfNeeded: v >> 8))
        bytes.append(UInt8(truncatingIfNeeded: v >> 16))
        bytes.append(UInt8(truncatingIfNeeded: v >> 24))
    }

    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }

    public mutating func u64(_ v: UInt64) {
        u32(UInt32(truncatingIfNeeded: v))
        u32(UInt32(truncatingIfNeeded: v >> 32))
    }

    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
    public mutating func f64(_ v: Double) { u64(v.bitPattern) }

    public mutating func ascii(_ s: String) { bytes.append(contentsOf: Array(s.utf8)) }

    /// Fixed-length, zero-padded text field.
    public mutating func fixedASCII(_ s: String, length: Int) {
        var a = Array(s.utf8.prefix(length))
        while a.count < length { a.append(0) }
        bytes.append(contentsOf: a)
    }

    public mutating func append(_ other: [UInt8]) { bytes.append(contentsOf: other) }
    public mutating func append(_ other: Data) { bytes.append(contentsOf: other) }

    public mutating func pad(toMultipleOf m: Int, with value: UInt8 = 0) {
        while bytes.count % m != 0 { bytes.append(value) }
    }
}

/// Fast ASCII number writer for big text exports (XYZ, PTS, OBJ...).
/// `String(format:)` is far too slow for millions of points.
public struct DecimalText {
    public private(set) var bytes: [UInt8] = []

    public init(capacity: Int = 0) {
        bytes.reserveCapacity(capacity)
    }

    public var data: Data { Data(bytes) }

    private static let pow10: [Int64] = [1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000]

    /// Writes `v` rounded to `decimals` places, e.g. fixed(1.23456, 4) -> "1.2346".
    public mutating func fixed(_ v: Double, decimals: Int) {
        let d = max(0, min(8, decimals))
        guard v.isFinite, abs(v) < 1e9 else {
            bytes.append(48) // "0"
            return
        }
        let p = Self.pow10[d]
        var iv = Int64((v * Double(p)).rounded())
        if iv < 0 {
            bytes.append(45) // "-"
            iv = -iv
        }
        integer(iv / p)
        if d > 0 {
            bytes.append(46) // "."
            var frac = iv % p
            var digits = [UInt8](repeating: 48, count: d)
            var i = d - 1
            while i >= 0 {
                digits[i] = UInt8(48 + frac % 10)
                frac /= 10
                i -= 1
            }
            bytes.append(contentsOf: digits)
        }
    }

    public mutating func integer(_ v: Int64) {
        if v < 0 {
            bytes.append(45)
            integer(-v)
            return
        }
        if v >= 10 { integer(v / 10) }
        bytes.append(UInt8(48 + v % 10))
    }

    public mutating func int(_ v: Int) { integer(Int64(v)) }
    public mutating func text(_ s: String) { bytes.append(contentsOf: Array(s.utf8)) }
    public mutating func byte(_ b: UInt8) { bytes.append(b) }
    public mutating func space() { bytes.append(32) }
    public mutating func newline() { bytes.append(10) }
}

@inline(__always) func readU16(_ b: [UInt8], _ o: Int) -> UInt16 {
    UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
}

@inline(__always) func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
    UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
}

@inline(__always) func readU64(_ b: [UInt8], _ o: Int) -> UInt64 {
    UInt64(readU32(b, o)) | (UInt64(readU32(b, o + 4)) << 32)
}
