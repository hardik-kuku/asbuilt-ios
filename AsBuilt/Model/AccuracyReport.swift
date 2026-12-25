import Foundation
import AsBuiltCore

/// What the PDF and the JSON say about accuracy. One place, so that a file can never contradict itself:
/// no figure and no grade on HOLD or below three distances, and never the size-corrected figure, because the files
/// are not corrected.
struct AccuracyReport: Codable {
    var status: CheckStatus
    /// True only for `CheckStatus.checked`. It is about the checked distances, not about the whole model.
    var fieldVerified: Bool
    var statement: String
    /// Steps that are still needed before the check counts as complete.
    var missing: [String]
    /// Estimated error of the scan as it is, at 95 % confidence, in metres.
    var estimatedError: Double?
    var grade: LOAClass?

    init(_ checkup: ScanCheckup?, _ refs: FieldReferences) {
        status = CheckStatus.of(checkup, refs)
        fieldVerified = status == .checked
        missing = status == .notChecked || status == .hold ? [] : CheckStatus.missing(checkup, refs)
        guard let r = checkup?.result, status != .notChecked else {
            statement = "Accuracy has not been established for this scan. Match independent site measurements and inspect model completeness before professional use."
            return
        }
        estimatedError = r.reportedError
        grade = r.reportedGrade
        if status == .hold {
            let n = r.holds?.count ?? 0
            statement = "HOLD: \(n) \(n == 1 ? "conflict was" : "conflicts were") found in the reference checks (listed with the checks). No accuracy figure and no grade are given until \(n == 1 ? "it is" : "they are") remeasured or explained."
            return
        }
        let tool = refs.meter.map { "\($0.name), ±\(String(format: "%g", $0.accuracyMM)) mm" } ?? "measuring tool not recorded"
        var text = "\(status == .checked ? "Field reference checks recorded" : "Preliminary reference checks"): \(r.count) \(r.count == 1 ? "distance" : "distances") (\(tool))."
        if let error = estimatedError, let grade {
            text += " Estimated uncertainty ±\(Self.mm(error)) for these checks = \(grade.rawValue) (\(grade.band)), indicative."
        } else {
            text += " Too few distances for an accuracy figure."
        }
        if !missing.isEmpty { text += " Still needed: \(missing.joined(separator: ", "))." }
        if r.scaleApplied, let factor = r.scaleFactor {
            text += " A size correction of \(String(format: "%.5f", factor)) was tried in the analysis only. The exported files are not corrected, and the figures here are for the files as they are."
        }
        statement = text + " Model completeness and unchecked elements require separate review."
    }

    private static func mm(_ metres: Double) -> String { String(format: "%.1f mm", metres * 1000) }
}

/// The check-up as the JSON report gives it. The keys are those of older reports; `u95` and `loa` are left out when
/// no accuracy may be stated, and are for the files as they are.
struct ReportedCheckup: Codable {
    struct Result: Codable {
        var count: Int
        var bias: Double, rmsRaw: Double, maxAbsRaw: Double
        var u95: Double?, loa: LOAClass?
        var repeatability: Double?
        var referenceAccuracy: Double
        var residuals: [Double]
        var warnings: [String]
        var holds: [String]?
        /// Tried in the analysis only; nothing in the files is made bigger or smaller.
        var triedScaleFactor: Double?, triedScaleLeaveOneOutRMS: Double?
    }

    var matches: [ReferenceMatch]
    var updatedAt: Date
    var result: Result?

    init(_ c: ScanCheckup, _ refs: FieldReferences) {
        matches = c.matches
        updatedAt = c.updatedAt
        result = c.result.map { r in
            // In the order of the matches that have a hand-measured distance, like the analysis.
            let raw = c.matches.compactMap { m in
                refs.items.first { $0.id == m.referenceID }?.value.map { m.distance.value - $0 }
            }
            return Result(count: r.count, bias: r.bias, rmsRaw: r.rmsRaw, maxAbsRaw: r.maxAbsRaw, u95: r.reportedError, loa: r.reportedGrade,
                          repeatability: r.repeatability, referenceAccuracy: r.referenceAccuracy, residuals: raw, warnings: r.warnings,
                          holds: r.holds, triedScaleFactor: r.scaleFactor, triedScaleLeaveOneOutRMS: r.rmsLeaveOneOut)
        }
    }
}
