import Foundation

/// Reads a number the way people type it. The number keypad shows a comma or a point, depending on the iPhone's region.
enum TypedNumber {
    static func value(_ text: String) -> Double? {
        var plain = ""
        var marks: [Character] = []
        for c in text where !c.isWhitespace {
            if let digit = c.wholeNumberValue, (0...9).contains(digit) { plain += "\(digit)" }
            else if c == "." || c == "," || c == "\u{066B}" { plain += "."; marks.append(c) }
            else { return nil }
        }
        // "1.234,5" and "1,234.5" are not clear enough for a measurement, so they are not accepted.
        guard marks.count <= 1, plain.contains(where: { $0 != "." }), let v = Double(plain), v.isFinite else { return nil }
        return v
    }

    /// A measured size must be more than zero.
    static func positive(_ text: String) -> Double? { value(text).flatMap { $0 > 0 ? $0 : nil } }
}

/// Unit of a typed measurement. Everything is stored in metres.
enum LengthUnit: String, CaseIterable {
    case mm, m, inch = "in", ft

    var metres: Double {
        switch self {
        case .mm: return 0.001
        case .m: return 1
        case .inch: return 0.0254
        case .ft: return 0.3048
        }
    }

    /// Units that fit the choice in Profile ("metric", "imperial" or "both").
    static func choices(for units: String) -> [LengthUnit] {
        switch units {
        case "metric": return [.mm, .m]
        case "imperial": return [.inch, .ft]
        default: return allCases
        }
    }

    /// Too short or too long for a distance in a building, so probably the wrong unit. A caliper measures small parts.
    static func looksWrong(_ metres: Double, caliper: Bool) -> Bool { metres > 60 || (metres < 0.05 && !caliper) }
}
