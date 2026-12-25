import Foundation

/// Bluetooth LE details of digital laser distance meters.
///
/// Bosch GLM (50 C / 50-27 C / 100 C ...): from public reverse-engineering
/// (github.com/ketan/Bosch-GLM50C-Rangefinder). Packets starting C0 55 10 06
/// carry the distance as float32 little-endian (metres) at byte 7.
///
/// Leica DISTO (D2, X3, X4, D5 ...): service 3AB10100-... is confirmed by forum posts;
/// which characteristic carries the distance differs between sources (3AB10101 or
/// 3AB1010D), so both are accepted (float32 little-endian, metres).
/// VERIFY on the first field test with the app's Bluetooth log.
public enum LaserMeterBLE {
    public static let leicaService = "3AB10100-F831-4395-B29D-570977D5BF94"
    public static let leicaDistanceCharacteristics: Set<String> = [
        "3AB10101-F831-4395-B29D-570977D5BF94",
        "3AB1010D-F831-4395-B29D-570977D5BF94"
    ]

    public static let boschService = "02A6C0D0-0451-4000-B000-FB3210111989"
    public static let boschCharacteristic = "02A6C0D1-0451-4000-B000-FB3210111989"
    /// Written after subscribing so the meter pushes each measurement.
    public static let boschEnableSync: [UInt8] = [0xC0, 0x55, 0x02, 0x01, 0x00, 0x1A]

    /// Distance in metres, or nil when the packet is not a distance.
    public static func parse(characteristic: String, bytes: [UInt8]) -> Double? {
        let ch = characteristic.uppercased()
        if ch == boschCharacteristic {
            guard bytes.count >= 11,
                  bytes[0] == 0xC0, bytes[1] == 0x55, bytes[2] == 0x10, bytes[3] == 0x06 else { return nil }
            return plausible(Double(float32LE(bytes, at: 7)))
        }
        if leicaDistanceCharacteristics.contains(ch) {
            guard bytes.count >= 4 else { return nil }
            return plausible(Double(float32LE(bytes, at: 0)))
        }
        return nil
    }

    static func float32LE(_ b: [UInt8], at o: Int) -> Float {
        Float(bitPattern: readU32(b, o))
    }

    static func plausible(_ v: Double) -> Double? {
        (v.isFinite && v > 0.01 && v < 400) ? v : nil
    }
}
