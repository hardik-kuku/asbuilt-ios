import Foundation

/// USIBD Level of Accuracy bands (stated at 95 % confidence, i.e. ~2 sigma).
public enum LOAClass: String, Codable, Sendable, CaseIterable {
    case loa50 = "LOA50"
    case loa40 = "LOA40"
    case loa30 = "LOA30"
    case loa20 = "LOA20"
    case loa10 = "LOA10"

    public var band: String {
        switch self {
        case .loa50: return "0-1 mm"
        case .loa40: return "1-5 mm"
        case .loa30: return "5-15 mm"
        case .loa20: return "15-50 mm"
        case .loa10: return "over 50 mm"
        }
    }

    /// Classifies an accuracy value at 95 % confidence (metres).
    public static func classify(u95 metres: Double) -> LOAClass {
        let mm = metres * 1000
        if mm <= 1 { return .loa50 }
        if mm <= 5 { return .loa40 }
        if mm <= 15 { return .loa30 }
        if mm <= 50 { return .loa20 }
        return .loa10
    }
}

/// One check distance: digital meter value vs the same distance in the scan.
public struct CheckPair: Codable, Sendable {
    public var name: String
    /// Digital meter value (metres) - the field truth.
    public var reference: Double
    /// Same distance measured in the merged scan (metres).
    public var scan: Double
    /// Same distance measured in each single scan pass (metres).
    public var passValues: [Double]

    public init(name: String, reference: Double, scan: Double, passValues: [Double] = []) {
        self.name = name
        self.reference = reference
        self.scan = scan
        self.passValues = passValues
    }
}

public struct AccuracyResult: Codable, Sendable {
    public var count: Int
    /// Mean error scan - meter (metres). Positive = scan too long.
    public var bias: Double
    public var rmsRaw: Double
    public var maxAbsRaw: Double
    /// Best scale factor: corrected = scan x factor (needs 3+ checks).
    public var scaleFactor: Double?
    public var rmsAfterScale: Double?
    /// Honest error after scale correction: each check is predicted with a scale
    /// fitted on the *other* checks (leave-one-out cross-validation).
    public var rmsLeaveOneOut: Double?
    public var scaleApplied: Bool
    /// Analysis figure at 95 % confidence (metres), after the size correction when that was applied.
    /// Do not show it as a result: use `reportedError`.
    public var u95: Double
    public var loa: LOAClass
    /// How well the 2-3 passes agree with each other (metres, RMS of std. deviations).
    public var repeatability: Double?
    /// Accuracy of the digital meter used as truth (metres).
    public var referenceAccuracy: Double
    /// Error of each check after the chosen correction (metres), same order as input.
    public var residuals: [Double]
    public var warnings: [String]
    /// Reasons the evidence conflicts. When present, the LOA grade must not be presented as a result:
    /// show "Hold" and resolve each reason (remeasure, check units or endpoints) first.
    /// Optional so check-ups saved before this field existed still decode.
    public var holds: [String]?

    public var isHeld: Bool { !(holds ?? []).isEmpty }

    /// Fewer checked distances than this say too little for an accuracy figure.
    public static let enough = 3
    public var isEnough: Bool { count >= Self.enough }

    /// Error of the scan and its files as they are, at 95 % confidence (metres). A size correction is only tried in the
    /// analysis: nothing is made bigger or smaller, so with `scaleApplied` the corrected `u95` is not valid for the files.
    public var fileError: Double { scaleApplied ? max(2 * rmsRaw, referenceAccuracy) : u95 }
    public var fileGrade: LOAClass { LOAClass.classify(u95: fileError) }

    /// The only figure and grade that may ever be shown or written to a file. Nil when the evidence conflicts or when too
    /// few distances were checked. The app also asks for a tested tool and repeated readings: see `AccuracyReport`.
    public var reportedError: Double? { isHeld || !isEnough ? nil : fileError }
    public var reportedGrade: LOAClass? { reportedError.map(LOAClass.classify(u95:)) }
}

public enum AccuracyAnalyzer {
    /// - Parameters:
    ///   - applyScale: use the scale correction (only when 3+ checks exist).
    ///   - referenceAccuracy: the meter's own accuracy (metres), e.g. 0.0015.
    ///   - repeatLimit: largest allowed difference between passes for one check (metres).
    ///     Larger differences put the result on hold instead of being averaged away.
    public static func analyze(_ input: [CheckPair], applyScale: Bool, referenceAccuracy: Double,
                               repeatLimit: Double = 0.01) -> AccuracyResult? {
        let pairs = input.filter { $0.reference > 0 && $0.scan > 0 && $0.reference.isFinite && $0.scan.isFinite }
        guard !pairs.isEmpty else { return nil }

        let raw = pairs.map { $0.scan - $0.reference }
        let bias = mean(raw)
        let rmsRaw = rms(raw)
        let maxAbs = raw.map { abs($0) }.max() ?? 0
        var warnings: [String] = []

        var scale: Double?
        var rmsScaled: Double?
        var loo: Double?
        if pairs.count >= 3 {
            let s = fitScale(pairs)
            scale = s
            rmsScaled = rms(pairs.map { s * $0.scan - $0.reference })
            var looResiduals: [Double] = []
            for i in pairs.indices {
                var others = pairs
                others.remove(at: i)
                let si = fitScale(others)
                looResiduals.append(si * pairs[i].scan - pairs[i].reference)
            }
            loo = rms(looResiduals)
        } else {
            warnings.append("Only \(pairs.count) check distance(s). Measure at least 3 (5 or more is better) so the scale can be checked.")
        }
        if pairs.count < 5 {
            warnings.append("Fewer than 5 checks: treat the accuracy figure as indicative.")
        }

        let applied = applyScale && scale != nil && loo != nil
        let basis = applied ? (loo ?? rmsRaw) : rmsRaw
        var u95 = 2 * basis
        if u95 < referenceAccuracy {
            u95 = referenceAccuracy
            warnings.append("Result is limited by the meter's own accuracy (\(mm(referenceAccuracy)) mm).")
        }
        let residuals: [Double]
        if applied, let s = scale {
            residuals = pairs.map { s * $0.scan - $0.reference }
        } else {
            residuals = raw
        }

        var spreads: [Double] = []
        for p in pairs where p.passValues.count >= 2 {
            spreads.append(sampleStdDev(p.passValues))
        }
        let repeatability: Double? = spreads.isEmpty ? nil : rms(spreads)
        if let rep = repeatability, rep > 0.005, rep > 1.5 * basis {
            warnings.append("Scan passes disagree (repeatability \(mm(rep)) mm): possible drift. Rescan slower or in smaller parts.")
        }
        let holds = holdReasons(pairs, repeatLimit: repeatLimit)
        if let s = scale, abs(s - 1) > 0.005, !applied {
            warnings.append(String(format: "Scan scale is off by %.2f %%: switch on scale correction or rescan.", (1 / s - 1) * 100))
        }

        return AccuracyResult(count: pairs.count,
                              bias: bias,
                              rmsRaw: rmsRaw,
                              maxAbsRaw: maxAbs,
                              scaleFactor: scale,
                              rmsAfterScale: rmsScaled,
                              rmsLeaveOneOut: loo,
                              scaleApplied: applied,
                              u95: u95,
                              loa: LOAClass.classify(u95: u95),
                              repeatability: repeatability,
                              referenceAccuracy: referenceAccuracy,
                              residuals: residuals,
                              warnings: warnings,
                              holds: holds.isEmpty ? nil : holds)
    }

    /// Factors between common length units. A scan/meter ratio near one of these suggests
    /// a value entered in the wrong unit (mm, cm, m, in, ft) rather than a scan error.
    static let unitFactors: [(factor: Double, label: String)] = [
        (1000, "mm vs m"), (100, "cm vs m"), (10, "mm vs cm"),
        (304.8, "mm vs ft"), (39.3701, "in vs m"), (25.4, "mm vs in"),
        (12, "in vs ft"), (3.28084, "ft vs m"), (2.54, "cm vs in"),
    ]

    /// Checks that cannot be graded: a probable unit mistake, a gross disagreement, or passes
    /// that disagree by more than `repeatLimit`. Nothing is converted or averaged here.
    static func holdReasons(_ pairs: [CheckPair], repeatLimit: Double) -> [String] {
        var reasons: [String] = []
        for p in pairs {
            let ratio = p.scan / p.reference
            if let unit = unitFactors.first(where: { abs(ratio / $0.factor - 1) < 0.03 || abs(ratio * $0.factor - 1) < 0.03 }) {
                let factor = (ratio >= 1 ? "" : "1/") + String(format: "%g", unit.factor)
                reasons.append("\(p.name): scan \(metres(p.scan)) m vs meter \(metres(p.reference)) m differ by a factor of about \(factor). "
                               + "Possible unit mistake (\(unit.label)). Check the unit; nothing was converted.")
            } else if abs(ratio - 1) > 0.1 {
                reasons.append("\(p.name): scan differs from meter by \(String(format: "%+.0f", (ratio - 1) * 100)) %. "
                               + "Check endpoints, units and registration before grading.")
            }
            if p.passValues.count >= 2, let lo = p.passValues.min(), let hi = p.passValues.max(), hi - lo > repeatLimit {
                reasons.append("\(p.name): passes disagree by \(mm(hi - lo)) mm (limit \(mm(repeatLimit)) mm). Check viewpoint, tracking and the picked points; do not average the passes.")
            }
        }
        return reasons
    }

    /// Least-squares scale s minimising sum (s*scan - reference)^2.
    static func fitScale(_ pairs: [CheckPair]) -> Double {
        var num = 0.0, den = 0.0
        for p in pairs {
            num += p.reference * p.scan
            den += p.scan * p.scan
        }
        return den > 0 ? num / den : 1
    }

    static func mean(_ v: [Double]) -> Double {
        v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
    }

    static func rms(_ v: [Double]) -> Double {
        v.isEmpty ? 0 : (v.reduce(0) { $0 + $1 * $1 } / Double(v.count)).squareRoot()
    }

    static func sampleStdDev(_ v: [Double]) -> Double {
        guard v.count >= 2 else { return 0 }
        let m = mean(v)
        let ss = v.reduce(0) { $0 + ($1 - m) * ($1 - m) }
        return (ss / Double(v.count - 1)).squareRoot()
    }

    static func metres(_ value: Double) -> String {
        String(format: "%.4f", value)
    }

    static func mm(_ metres: Double) -> String {
        String(format: "%.1f", metres * 1000)
    }
}
