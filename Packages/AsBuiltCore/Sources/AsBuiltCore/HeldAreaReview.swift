import Foundation

/// The user's decisions about what a pass held back: areas of older scans (`RepeatPassCheck`, `region` is the area
/// index) or parts of newer ones (`PassAlignment`, `region` is `[part id]`).
///
/// History is append-only: every decision and every undo is a new entry, so the full
/// trail is kept. The current state of an area is its latest non-undone decision;
/// an area with no decision stays held (kept out of the model, kept on disk).
public struct HeldAreaLedger: Codable, Sendable, Equatable {
    public enum Decision: String, Codable, Sendable {
        /// Real geometry (for example a second beam close beside the first): add it to the model.
        case addToModel
        /// The same surfaces, shifted: add them at the proposed correction.
        case alignAndAdd
        /// The same geometry seen twice or misaligned: keep it out of the model.
        case keepOut
    }

    public struct Entry: Codable, Sendable, Equatable {
        public let pass: Int
        public let region: [Int]
        /// nil marks an undo of the previous decision for this area.
        public let decision: Decision?
        public let date: Date
        public let note: String?

        public init(pass: Int, region: [Int], decision: Decision?, date: Date = Date(), note: String? = nil) {
            self.pass = pass
            self.region = region
            self.decision = decision
            self.date = date
            self.note = note
        }
    }

    public private(set) var history: [Entry] = []

    public init(history: [Entry] = []) { self.history = history }

    /// Latest standing decision for one area, or nil while it is still held for review.
    public func decision(pass: Int, region: [Int]) -> Decision? {
        var stack: [Decision] = []
        for e in history where e.pass == pass && e.region == region {
            if let d = e.decision { stack.append(d) } else if !stack.isEmpty { stack.removeLast() }
        }
        return stack.last
    }

    public mutating func decide(pass: Int, region: [Int], _ decision: Decision, note: String? = nil, date: Date = Date()) {
        history.append(Entry(pass: pass, region: region, decision: decision, date: date, note: note))
    }

    /// Undoes the latest standing decision for one area. Returns false when there is none.
    @discardableResult
    public mutating func undo(pass: Int, region: [Int], date: Date = Date()) -> Bool {
        guard decision(pass: pass, region: region) != nil else { return false }
        history.append(Entry(pass: pass, region: region, decision: nil, date: date))
        return true
    }

    /// Areas currently added to the model, per pass.
    public func addedAreas() -> [Int: Set<[Int]>] {
        var keys: Set<String> = []
        var out: [Int: Set<[Int]>] = [:]
        for e in history {
            let k = "\(e.pass)|\(e.region)"
            guard !keys.contains(k) else { continue }
            keys.insert(k)
            if decision(pass: e.pass, region: e.region) == .addToModel {
                out[e.pass, default: []].insert(e.region)
            }
        }
        return out
    }
}

public enum HeldAreaMerge {
    /// Builds the reviewed model cloud: the untouched original fused cloud plus the points
    /// of held areas the user added. `held` maps a pass number to its held cloud.
    /// The original and the held files are never modified.
    public static func reviewedCloud(original: PointCloud, held: [Int: PointCloud],
                                     regionSize: Double, ledger: HeldAreaLedger) -> PointCloud {
        var out = original
        let added = ledger.addedAreas()
        guard regionSize > 0 else { return out }
        for pass in held.keys.sorted() {
            guard let areas = added[pass], !areas.isEmpty, let cloud = held[pass] else { continue }
            for i in 0..<cloud.count {
                let p = cloud.point(i)
                guard areas.contains(RepeatPassCheck.regionIndex(p, size: regionSize)) else { continue }
                out.positions.append(contentsOf: cloud.positions[(3 * i)..<(3 * i + 3)])
                out.colors.append(contentsOf: cloud.colors[(3 * i)..<(3 * i + 3)])
            }
        }
        return out
    }

    /// Points of `cloud` inside one area (for highlighting it).
    public static func points(of cloud: PointCloud, region: [Int], regionSize: Double) -> PointCloud {
        var out = PointCloud()
        guard regionSize > 0 else { return out }
        for i in 0..<cloud.count where RepeatPassCheck.regionIndex(cloud.point(i), size: regionSize) == region {
            out.positions.append(contentsOf: cloud.positions[(3 * i)..<(3 * i + 3)])
            out.colors.append(contentsOf: cloud.colors[(3 * i)..<(3 * i + 3)])
        }
        return out
    }
}
