import Foundation
import AsBuiltCore

/// The drawn elements of a scan while a person selects, changes and deletes them in 3D.
///
/// The captured layout (`elements.json`) is never written. Saving writes `elements-edited.json`, which plans and
/// building models are made from. Every step can be undone until it is saved.
struct ElementEdits {
    static let note = "Edited by operator"

    private(set) var elements: [BoxElement]
    private(set) var saved: [BoxElement]
    private var earlier: [[BoxElement]] = []
    /// The corrected layout is there but cannot be read, so the captured one is shown.
    private(set) var isFallback = false

    init(_ elements: [BoxElement]) {
        self.elements = BoxElement.withIDs(elements)
        saved = self.elements
    }

    static func load(_ dir: URL) -> ElementEdits? {
        let edited = dir.appendingPathComponent("elements-edited.json")
        let captured = JSONIO.read([BoxElement].self, from: dir.appendingPathComponent("elements.json"))
        if let own = JSONIO.read([BoxElement].self, from: edited) { return ElementEdits(own) }
        guard FileManager.default.fileExists(atPath: edited.path) else { return captured.map(ElementEdits.init) }
        var out = ElementEdits(captured ?? [])
        out.isFallback = true
        return out
    }

    /// For reports and files: the corrected layout exists but the captured one had to be used.
    static func warning(_ dir: URL) -> String? {
        guard load(dir)?.isFallback == true else { return nil }
        return "The corrected elements of this scan could not be read. The elements from the scan are used, without your corrections."
    }

    var isChanged: Bool { elements != saved }
    var canUndo: Bool { !earlier.isEmpty }
    subscript(id: UUID?) -> BoxElement? { elements.first { $0.id == id } }

    // MARK: Changes

    private mutating func change(_ id: UUID, _ body: (inout BoxElement) -> Void) {
        guard let i = elements.firstIndex(where: { $0.id == id }) else { return }
        var new = elements[i]
        body(&new)
        guard new.isValid, new != elements[i] else { return }
        let old = elements[i]
        let geometry = [(old.center - new.center).length, (old.xAxis - new.xAxis).length, abs(old.length - new.length),
                        abs(old.height - new.height), abs(old.thickness - new.thickness), abs((old.pitch ?? 0) - (new.pitch ?? 0))]
        // Reports and building models then say that this size or place was not measured by the scanner.
        let notes = new.confidence ?? ""
        if (geometry.max() ?? 0) > 1e-9, !notes.contains(Self.note), !notes.contains("Manual entry") {
            new.confidence = [new.confidence, Self.note].compactMap { $0 }.joined(separator: "; ")
        }
        earlier.append(elements)
        elements[i] = new
    }

    mutating func rename(_ id: UUID, _ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { change(id) { $0.name = clean } }
    }

    mutating func setType(_ id: UUID, _ type: ElementType) {
        change(id) { if ElementType.of($0) != type { $0 = $0.changed(to: type) } }
    }

    /// Sets one size in metres. What stays in place: the scanned face of a wall when its thickness changes, the foot of
    /// everything that stands upright when its height changes, otherwise the middle.
    /// - Parameter end: for the length, the end that moves (-1 start, 1 end). Nil: both ends move.
    mutating func resize(_ id: UUID, _ field: ElementSize.Field, to metres: Double, moving end: Double? = nil) {
        guard metres.isFinite, metres > 0 else { return }
        let all = elements
        change(id) { e in
            let growth = metres - e[field]
            switch field {
            case .thickness where e.kind == .wall:
                e = PlanTools.withThickness(metres, e, among: all)
                // A typed thickness is no longer the placeholder.
                e.confidence = e.confidence.map { $0.components(separatedBy: "; ").filter { !$0.contains(PlanTools.assumedThicknessNote) }.joined(separator: "; ") }
                    .flatMap { $0.isEmpty ? nil : $0 }
            case .height where !e.kind.isRun && e.kind != .slab:
                e.height = metres
                e.center.z += growth / 2
            case .length:
                e.length = metres
                if let end { e.center = e.center + e.axis * (end * growth / 2) }
            default:
                e[field] = metres
            }
        }
    }

    enum Direction { case along, across, up }

    mutating func move(_ id: UUID, _ direction: Direction, by metres: Double) {
        change(id) { e in
            switch direction {
            case .along: e.center = e.center + e.axis * metres
            case .across: e.center = e.center + e.planNormal.normalized * metres
            case .up: e.center.z += metres
            }
        }
    }

    /// Turns the element about its middle, seen from above, anticlockwise.
    mutating func turn(_ id: UUID, degrees: Double) {
        let a = degrees * Double.pi / 180
        change(id) { $0.xAxis = Vec3($0.xAxis.x * cos(a) - $0.xAxis.y * sin(a), $0.xAxis.x * sin(a) + $0.xAxis.y * cos(a), 0).normalized }
    }

    /// Slope of a beam, pipe, duct or tray. Positive: the end of the length is higher. 90 is a riser.
    mutating func setSlope(_ id: UUID, degrees: Double) {
        guard abs(degrees) <= 90 else { return }
        change(id) { if $0.kind.isRun { $0.pitch = degrees == 0 ? nil : degrees } }
    }

    /// A person looked at a detected element and says that it is there.
    mutating func confirm(_ id: UUID) { change(id) { $0.review = .confirmed } }

    mutating func delete(_ id: UUID) {
        guard elements.contains(where: { $0.id == id }) else { return }
        earlier.append(elements)
        elements.removeAll { $0.id == id }
    }

    mutating func undo() { if let last = earlier.popLast() { elements = last } }

    // MARK: Saving

    mutating func save(to dir: URL) throws {
        let file = dir.appendingPathComponent("elements-edited.json")
        if isFallback, FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.copyItem(at: file, to: dir.appendingPathComponent("elements-edited.unreadable-\(FileNames.stamp()).json"))
        }
        try JSONIO.write(elements, to: file)
        saved = elements
        earlier = []
        isFallback = false
    }

    // MARK: Selecting

    static func isShown(_ e: BoxElement) -> Bool { e.isValid && !e.isLeftOut }
    static func isUnchecked(_ e: BoxElement) -> Bool { e.isUnchecked }

    struct Hit: Equatable {
        let id: UUID
        /// Distance along the ray, in metres.
        let distance: Double
        /// The end of the element nearer to the tap: -1 start, 1 end.
        let end: Double
    }

    /// Elements under a tap, nearest first. The ray is in project coordinates (Z up).
    /// - Parameters:
    ///   - pad: how far beside an element a tap still counts, so that a thin pipe can be selected with a finger.
    ///   - top: elements that begin above this height are not shown and cannot be tapped.
    func hits(origin: Vec3, direction: Vec3, pad: Double, top: Double? = nil) -> [Hit] {
        let ray = direction.normalized
        guard ray.length > 0 else { return [] }
        return elements.compactMap { e -> (hit: Hit, order: Double)? in
            guard let id = e.id, Self.isShown(e), top.map({ e.bottom <= $0 }) ?? true else { return nil }
            let across = e.planNormal.normalized, start = origin - e.center
            // A door lies inside its wall, so it is made a little thicker to be hit first.
            let isFitting = e.kind == .door || e.kind == .window || e.kind == .opening
            let sides = [(e.axis, e.length / 2), (across, max(e.thickness, isFitting ? 0.3 : 0.02) / 2), (e.up, e.height / 2)]
            func cross(_ pad: Double) -> (Double, Double)? {
                var near = -Double.infinity, far = Double.infinity
                for (side, half) in sides {
                    let p = start.dot(side), d = ray.dot(side), h = half + pad
                    if abs(d) < 1e-12 { if abs(p) > h { return nil }; continue }
                    let a = (-h - p) / d, b = (h - p) / d
                    near = max(near, min(a, b)); far = min(far, max(a, b))
                }
                return near <= far && far > 0 ? (max(near, 0), far) : nil
            }
            guard let span = cross(0) ?? cross(pad) else { return nil }
            let point = origin + ray * span.0
            let hit = Hit(id: id, distance: span.0, end: (point - e.center).dot(e.axis) < 0 ? -1 : 1)
            // What the finger really touched comes before what it only came near to.
            return (hit, span.0 + (cross(0) == nil ? 1000 : 0))
        }
        .sorted { $0.order < $1.order }.map(\.hit)
    }

    /// The element a tap selects. Tapping the same place again goes to the next one behind it.
    static func next(_ hits: [Hit], after selected: UUID?) -> Hit? {
        guard let i = hits.firstIndex(where: { $0.id == selected }) else { return hits.first }
        return hits[(i + 1) % hits.count]
    }
}

/// Surface and edges of an element, for drawing. Project coordinates (Z up).
struct ElementShape {
    var points: [Vec3] = []
    var triangles: [UInt32] = []
    var edges: [UInt32] = []

    init(_ e: BoxElement) {
        let across = e.planNormal.normalized, sides = e.isRound ? 24 : 4
        // Section in two directions, swept along the third.
        let sweep: Vec3, u: Vec3, v: Vec3
        if e.isRound, !e.kind.isRun {
            sweep = e.up * (e.height / 2); u = e.axis * (e.length / 2); v = across * (max(e.thickness, 0.01) / 2)
        } else {
            sweep = e.axis * (e.length / 2); u = across * (max(e.thickness, 0.01) / 2); v = e.up * (e.height / 2)
        }
        for end in [-1.0, 1.0] {
            for k in 0..<sides {
                let a = (Double(k) + (sides == 4 ? 0.5 : 0)) * 2 * Double.pi / Double(sides), r = sides == 4 ? 2.0.squareRoot() : 1
                points.append(e.center + sweep * end + u * (cos(a) * r) + v * (sin(a) * r))
            }
        }
        let n = UInt32(sides)
        for k in 0..<n {
            let next = (k + 1) % n
            triangles += [k, next, n + next, k, n + next, n + k]
            edges += [k, next, n + k, n + next]
            if sides == 4 || k % 6 == 0 { edges += [k, n + k] }
        }
        for k in 1..<(n - 1) { triangles += [0, k + 1, k, n, n + k, n + k + 1] }
    }
}
