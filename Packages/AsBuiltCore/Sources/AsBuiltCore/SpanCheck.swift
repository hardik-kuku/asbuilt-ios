import Foundation

/// Independent test of two repeated measurements of the same visible marks.
/// Distances are metres. The result is limited to these marks and never changes scan scale.
public enum SpanCheck: String, Codable, Sendable {
    case withinLimits, missingEvidence, unknownScale, trackingUnstable, invalidInput, repeatDisagreement, referenceDisagreement

    public static func evaluate(first: Double?, second: Double?, reference: Double?, tolerance: Double?,
                                repeatLimit: Double?, confirmed: Bool, metric: Bool, stable: Bool) -> SpanCheck {
        guard confirmed, let first, let second else { return .missingEvidence }
        guard metric else { return .unknownScale }
        guard stable else { return .trackingUnstable }
        guard let reference, let tolerance, let repeatLimit,
              [first, second, reference, tolerance, repeatLimit].allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return .invalidInput
        }
        guard abs(first - second) <= repeatLimit else { return .repeatDisagreement }
        guard abs(first - reference) <= tolerance, abs(second - reference) <= tolerance else { return .referenceDisagreement }
        return .withinLimits
    }

    /// Reject a discontinuity, absent depth or any non-high-confidence pixel in a 3×3 patch.
    /// The center measurement is retained without replacing it with neighboring values.
    public static func centerDepth(_ depth: [Float], confidence: [Bool], maxSpread: Double = 0.01) -> Float? {
        guard depth.count == 9, confidence.count == 9, confidence.allSatisfy({ $0 }),
              maxSpread.isFinite, maxSpread > 0,
              depth.allSatisfy({ $0.isFinite && $0 > 0 }),
              let lo = depth.min(), let hi = depth.max(), Double(hi - lo) <= maxSpread else { return nil }
        return depth[4]
    }
}
