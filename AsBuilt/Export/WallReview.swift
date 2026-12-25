import Foundation
import AsBuiltCore

extension BoxElement {
    /// The layout of a scan: the user's corrected one if there is one, otherwise the one that was captured.
    static func layout(in dir: URL) -> [BoxElement]? {
        JSONIO.read([BoxElement].self, from: dir.appendingPathComponent("elements-edited.json"))
            ?? JSONIO.read([BoxElement].self, from: dir.appendingPathComponent("elements.json"))
    }

    /// The layout for files and reports: without the elements the user left out, without those found by
    /// the app that nobody confirmed yet, and without those outside the scan area.
    static func approved(in dir: URL) -> [BoxElement]? {
        layout(in: dir).map { list in inside(withIDs(list).filter { !$0.isLeftOut && !$0.isWaiting }, ScanArea.region(in: dir)) }
    }
}

extension WallFinding {
    /// The surface may be a low partition or a wardrobe; then the room height is not its height.
    var endsBelowCeiling: Bool {
        if case .endsBelowCeiling = doubt { return true }
        return false
    }
}

/// Compares the walls of a room scan with the surface the LiDAR recorded, and says the result in plain words.
enum WallReview {
    struct Comparison: Sendable {
        let elements: [BoxElement]
        /// One per element, nil for everything that is not a wall.
        let findings: [WallFinding?]

        func finding(for e: BoxElement) -> WallFinding? { elements.firstIndex(of: e).flatMap { findings[$0] } }

        /// Walls that a person still has to look at.
        var open: Int { zip(elements, findings).filter { WallReview.needsLook($0, $1) }.count }
        var notMeasured: Int { findings.filter { $0?.state == .hidden || $0?.state == .notSeen }.count }
    }

    /// Written into `confidence` when the user has looked at a wall on site.
    static let checkedNote = "Position checked on site by operator"

    /// The recorded surface. Room scans from before build 7 have none; those that kept the LiDAR mesh are compared with
    /// that. Nil without evidence: mesh.bin then holds the drawn room itself, which would always match.
    static func surface(in dir: URL) -> ScannedSurface? {
        func data(_ name: String) -> Data? { try? Data(contentsOf: dir.appendingPathComponent(name)) }
        let surface: ScannedSurface
        if let stored = data("surface.bin").flatMap({ try? ScannedSurface.decode($0) }) {
            surface = stored
        } else {
            guard let drawn = data("room-model-mesh.bin"), let observed = data("mesh.bin"), observed != drawn,
                  let mesh = try? MeshIO.decode(observed) else { return nil }
            surface = ScannedSurface(mesh: mesh)
        }
        return surface.isEmpty ? nil : surface
    }

    static func load(_ dir: URL) -> Comparison? {
        guard let elements = BoxElement.approved(in: dir), elements.contains(where: { $0.kind == .wall }),
              let seen = surface(in: dir) else { return nil }
        return Comparison(elements: elements, findings: WallCheck.findings(elements, surface: seen))
    }

    /// Compares a new room scan, logs the result and returns a line for its notes. Nil when there is nothing to compare.
    static func checkNewScan(_ dir: URL) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let c = load(dir) else { return nil }
            var walls: [[String: Any]] = []
            for (e, finding) in zip(c.elements, c.findings) {
                guard let f = finding else { continue }
                var row: [String: Any] = ["wall": e.name, "state": f.state.rawValue, "length_mm": millimetres(e.length),
                                          "height_mm": millimetres(e.height), "hidden_mm": millimetres(hidden(f))]
                if let v = f.offset { row["offset_mm"] = millimetres(v) }
                if let v = f.scannedLength { row["scanned_length_mm"] = millimetres(v) }
                if let v = f.scannedHeight { row["scanned_height_mm"] = millimetres(v) }
                if let d = f.doubt { row["why"] = String(describing: d) }
                walls.append(row)
            }
            Diagnostics.log("wall_check", ["walls": walls])
            return summary(c.findings)
        }.value
    }

    // MARK: Words

    static func needsLook(_ e: BoxElement, _ f: WallFinding?) -> Bool {
        guard let f, f.state == .differs || f.state == .check else { return false }
        return e.confidence?.contains(checkedNote) != true
    }

    /// For example "3 matching, 1 different, 2 to check, 1 not measured".
    static func summary(_ findings: [WallFinding?]) -> String {
        func count(_ s: WallFinding.State) -> Int { findings.filter { $0?.state == s }.count }
        let parts: [(Int, String)] = [(count(.matches), "matching"), (count(.differs), "different"), (count(.check), "to check"),
                                      (count(.hidden) + count(.notSeen), "not measured")]
        return parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }

    /// A few words for a list row.
    static func status(_ e: BoxElement, _ f: WallFinding) -> String {
        if e.confidence?.contains(checkedNote) == true { return "checked on site" }
        switch f.state {
        case .matches: return f.unseen.isEmpty ? "matches the scan" : "matches the scan, partly hidden"
        case .differs: return "differs from the scan"
        case .check: return "please check"
        case .hidden: return "hidden, not measured"
        case .notSeen: return "not scanned"
        }
    }

    static func text(_ f: WallFinding, units: String) -> String {
        func m(_ v: Double) -> String { Fmt.measurement(v, units: units) }
        switch f.state {
        case .hidden: return "Hidden from the scanner, for example by furniture. Its position was not measured."
        case .notSeen: return "Not seen by the scanner. Its position was not measured."
        case .matches, .differs, .check: break
        }
        var out = "Matches the scan within \(m(WallCheck.tolerance))."
        if f.state == .differs {
            let back = -(f.offset ?? 0)
            out = back > 0.6 * f.distance ? "The scan shows this wall \(m(back)) further back."
                                          : "The scan shows this wall turned, by up to \(m(f.distance)) at one end."
        } else if f.state == .check {
            out = "Please check: " + (f.doubt.map { reason($0, units: units) } ?? "the scan gives no clear answer.")
        }
        let gone = hidden(f)
        return gone > 0 ? out + " \(m(gone)) of its length was hidden from the scanner." : out
    }

    private static func reason(_ doubt: WallFinding.Doubt, units: String) -> String {
        func m(_ v: Double) -> String { Fmt.measurement(v, units: units) }
        func percent(_ share: Double) -> String { String(format: "%.0f %% of its length", share * 100) }
        switch doubt {
        case .standsInFront(let d):
            return "a surface stands \(m(d)) in front of it. It may be the wall itself, a curtain, a panel or furniture."
        case .twoSurfaces(let d):
            return "the scan shows two surfaces \(m(d)) apart. There may be a window, a door, a panel or a curtain."
        case .partFurtherBack(let d, share: let share):
            return "\(percent(share)) lies \(m(d)) further back. It may be an alcove, or the wall beside a wardrobe."
        case .partFurtherForward(let d, share: let share):
            return "\(percent(share)) stands \(m(d)) further forward. It may be a step in the wall, or a cupboard."
        case .ceilingGoesOn(let d):
            return "the ceiling goes on \(m(d)) behind it. The wall may be drawn along the front of a wardrobe."
        case .endsBelowCeiling(let h):
            return "its surface ends \(m(h)) above the floor, below the ceiling. It may be a wardrobe or a partition."
        case .topNotScanned(let h):
            return "it was scanned only up to \(m(h)). Scan the top of the wall up to the ceiling."
        }
    }

    /// One line per wall, for reports. Always metric, like the rest of the report.
    static func lines(_ c: Comparison) -> [(text: String, needsLook: Bool)] {
        zip(c.elements, c.findings).compactMap { (e, finding) -> (text: String, needsLook: Bool)? in
            guard let f = finding else { return nil }
            var line = "\(e.name): " + (e.confidence?.contains(checkedNote) == true ? "Checked on site by operator. " : "") + text(f, units: "metric")
            if let length = f.scannedLength { line += " Length \(Fmt.m(e.length)), between the scanned walls \(Fmt.m(length))." }
            return (text: line, needsLook: needsLook(e, f))
        }
    }

    /// The layout with the result added to the notes of each wall, for the BIM file.
    static func annotated(_ c: Comparison) -> [BoxElement] {
        zip(c.elements, c.findings).map { (e, finding) -> BoxElement in
            guard let f = finding else { return e }
            var out = e
            out.confidence = [e.confidence, "LiDAR comparison: " + text(f, units: "metric")].compactMap { $0 }.joined(separator: "; ")
            return out
        }
    }

    private static func hidden(_ f: WallFinding) -> Double { f.unseen.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) } }
    private static func millimetres(_ v: Double) -> Int { Int((v * 1000).rounded()) }
}
