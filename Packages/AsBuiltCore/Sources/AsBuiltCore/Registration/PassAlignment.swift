import Foundation

/// How one pass fits what was recorded before it. Saved as alignment-passN.json.
///
/// Positions, boxes and corrections use the capture frame (metres, Y up). A correction is a proposal:
/// it is applied only when the user accepts it, and the recorded points stay as they are.
public struct PassAlignment: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// The first surfaces, or a new area reached with unbroken tracking: nothing to compare with.
        case start
        /// Lies on surfaces recorded before.
        case confirmed
        /// Shares too little to check, but tracking was unbroken from a piece that fits.
        case linked
        /// The same surfaces, shifted. The correction is certain within the limits of the check.
        case shifted
        /// Does not fit, and no certain correction was found.
        case uncertain

        /// Kept out of the model until the user decides.
        public var isHeld: Bool { self == .shifted || self == .uncertain }
    }

    /// About eight seconds of scanning.
    public struct Piece: Codable, Sendable, Equatable {
        /// Seconds since the pass began.
        public let start: Double
        public let end: Double
        /// Pieces with the same number were recorded with unbroken tracking.
        public let run: Int
        public let state: State
        /// Proposed correction of a held piece.
        public let correction: Placement?
        /// How far the correction moves the piece (metres).
        public let shift: Double?
    }

    /// Something that was kept out of the model and is decided on as a whole.
    public struct Part: Codable, Sendable, Equatable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            /// The same surfaces, shifted; the correction is certain within the limits of the check.
            case shifted
            /// Does not fit; the correction, if any, is a guess.
            case uncertain
            /// A small place that differs from earlier scans: a moved thing, a person, or a local double.
            case changed
        }

        /// Its points in review-passN.ply that share one proposed correction.
        public struct Slice: Codable, Sendable, Equatable {
            public let first: Int
            public let count: Int
            public let correction: Placement?

            public init(first: Int, count: Int, correction: Placement?) {
                self.first = first
                self.count = count
                self.correction = correction
            }
        }

        public let id: Int
        public let kind: Kind
        public let slices: [Slice]
        /// Box around the part as recorded.
        public let low: Vec3
        public let high: Vec3
        /// Largest proposed move (metres).
        public let shift: Double?
        /// Seconds since the pass began; nil for changed places.
        public let start: Double?
        public let end: Double?

        public init(id: Int, kind: Kind, slices: [Slice], low: Vec3, high: Vec3,
                    shift: Double? = nil, start: Double? = nil, end: Double? = nil) {
            self.id = id
            self.kind = kind
            self.slices = slices
            self.low = low
            self.high = high
            self.shift = shift
            self.start = start
            self.end = end
        }

        public var pointCount: Int { slices.reduce(0) { $0 + $1.count } }
    }

    public let pass: Int
    /// Typical distance across the surface between matching scans of this pass (metres). An estimate of noise, not of accuracy.
    public let noise: Double
    /// Surfaces closer than this across were treated as the same surface (metres).
    public let tolerance: Double
    public let pieces: [Piece]
    public var parts: [Part]

    public init(pass: Int, noise: Double, tolerance: Double, pieces: [Piece], parts: [Part] = []) {
        self.pass = pass
        self.noise = noise
        self.tolerance = tolerance
        self.pieces = pieces
        self.parts = parts
    }

    public var isFullyAccepted: Bool { parts.isEmpty && !pieces.contains { $0.state.isHeld } }

    /// Plain-language summary for the capture screen, pass-review.json and the report.
    public var message: String {
        func seconds(_ list: [Part]) -> Int { Int(list.reduce(0.0) { $0 + ($1.end ?? 0) - ($1.start ?? 0) }.rounded()) }
        let shifted = parts.filter { $0.kind == .shifted }
        let uncertain = parts.filter { $0.kind == .uncertain }
        let changed = parts.filter { $0.kind == .changed }
        var text: [String] = []
        if !shifted.isEmpty {
            let cm = shifted.compactMap(\.shift).max().map { String(format: " by up to %.0f cm", $0 * 100) } ?? ""
            text.append("\(seconds(shifted)) s of this pass is shifted\(cm) against earlier scans. It is kept separate; a correction is ready to review")
        }
        if !uncertain.isEmpty {
            text.append("\(seconds(uncertain)) s of this pass does not fit earlier scans and no certain correction was found. It is kept separate")
        }
        if !changed.isEmpty {
            text.append("\(changed.count) place\(changed.count == 1 ? "" : "s") changed since an earlier scan (moved object, person or local double), kept separate")
        }
        if !text.isEmpty { return text.joined(separator: ". ") }
        // The first pass has only itself to be compared with.
        if pass > 1, pieces.contains(where: { $0.state == .confirmed }) { return "Fits the earlier scans; verify on site" }
        return pass == 1 ? "Baseline saved" : "New area added. It shares too little with earlier scans to check its position"
    }
}
