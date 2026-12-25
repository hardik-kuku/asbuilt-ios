import Foundation

/// Result of closing one scan pass, saved as an array in pass-review.json.
/// Fields added after the first release must stay optional: older scans lack them.
public struct PassReview: Codable, Sendable, Equatable {
    public let number: Int
    public let overlap: Double?
    /// True when at least part of the pass was fused.
    public let included: Bool
    public let message: String
    public var consistentAreas: Int?
    public var newAreas: Int?
    public var heldAreas: Int?
    /// Largest shift (metres) of a possible duplicate between this pass and earlier ones.
    public var largestShift: Double?

    public init(number: Int, overlap: Double?, included: Bool, message: String) {
        self.number = number
        self.overlap = overlap
        self.included = included
        self.message = message
    }

    /// The pass, or part of it, was kept out of the fused cloud.
    public var needsReview: Bool { !included || (heldAreas ?? 0) > 0 }
}
