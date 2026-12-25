import Foundation
import AsBuiltCore

/// What an accuracy check may be called. Screens, the PDF and the JSON all ask here, so that they cannot disagree.
enum CheckStatus: String, Codable {
    /// No distance was compared.
    case notChecked
    /// The evidence conflicts. No accuracy figure and no grade may be given.
    case hold
    /// Compared, but too little for the agreed check. `CheckStatus.missing` says what is needed.
    case preliminary
    /// At least three distances, each measured twice or more, with a tool that passed its own test, and nothing conflicts.
    /// It says something about these distances only, not about the whole model.
    case checked

    static let neededDistances = 3

    static func of(_ checkup: ScanCheckup?, _ refs: FieldReferences) -> CheckStatus {
        guard let checkup = checkup?.current(with: refs), let result = checkup.result, result.count > 0 else { return .notChecked }
        if result.isHeld { return .hold }
        return missing(checkup, refs).isEmpty ? .checked : .preliminary
    }

    /// Steps that are still needed, in words for the user.
    static func missing(_ checkup: ScanCheckup?, _ refs: FieldReferences) -> [String] {
        var out: [String] = []
        // One distance that was read three times is still one distance.
        let count = min(checkup?.result?.count ?? 0, checkup?.used(with: refs).count ?? 0)
        if count < neededDistances { out.append("check at least \(neededDistances) distances") }
        if refs.meter == nil { out.append("choose your measuring tool") }
        if !refs.selfTestPassed { out.append("test your tool") }
        let used = Set(checkup?.matches.map(\.referenceID) ?? [])
        if refs.items.contains(where: { used.contains($0.id) && $0.value != nil && $0.readings.count < 2 }) {
            out.append("measure every distance at least twice")
        }
        return out
    }
}
