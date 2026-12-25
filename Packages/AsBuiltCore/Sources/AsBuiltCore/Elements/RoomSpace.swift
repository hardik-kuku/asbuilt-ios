import Foundation

/// A position in plan, metres.
public struct PlanPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

/// A closed outline in plan. The last corner is joined to the first one, which is not repeated.
public enum PlanPolygon {
    /// Positive when the corners run counter-clockwise.
    public static func signedArea(_ p: [PlanPoint]) -> Double {
        guard p.count >= 3, let origin = p.first else { return 0 }
        var twice = 0.0
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            // Measured from the first corner, so that large site coordinates cost no digits.
            twice += (a.x - origin.x) * (b.y - origin.y) - (b.x - origin.x) * (a.y - origin.y)
        }
        return twice / 2
    }

    public static func area(_ p: [PlanPoint]) -> Double { abs(signedArea(p)) }

    public static func perimeter(_ p: [PlanPoint]) -> Double {
        guard p.count >= 2 else { return 0 }
        return p.indices.reduce(0.0) { (sum: Double, i: Int) -> Double in
            let a = p[i], b = p[(i + 1) % p.count]
            return sum + hypot(b.x - a.x, b.y - a.y)
        }
    }

    /// Also right for outlines with corners that point inwards.
    public static func contains(_ p: [PlanPoint], _ x: Double, _ y: Double) -> Bool {
        guard p.count >= 3 else { return false }
        var inside = false
        var j = p.count - 1
        for i in p.indices {
            let a = p[i], b = p[j]
            if (a.y > y) != (b.y > y), x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}

/// A room: its floor between the wall faces, and the heights that were scanned.
public struct RoomSpace: Hashable, Codable, Sendable {
    /// Stays the same when the room is renamed or exported again.
    public var id: UUID?
    public var name: String
    /// Corners of the floor (Z up, metres), counter-clockwise.
    public var outline: [PlanPoint]
    /// Elevation of the floor.
    public var floor: Double
    /// Elevation of the ceiling. Nil when no ceiling was scanned.
    public var ceiling: Double?
    /// What is not certain, in words.
    public var confidence: String?
    public var details: ElementDetails?

    public init(name: String, outline: [PlanPoint], floor: Double, ceiling: Double? = nil, confidence: String? = nil, id: UUID? = nil) {
        self.name = name
        self.outline = PlanPolygon.signedArea(outline) < 0 ? Array(outline.reversed()) : outline
        self.floor = floor
        self.ceiling = ceiling
        self.confidence = confidence
        self.id = id
    }

    public var area: Double { PlanPolygon.area(outline) }
    public var perimeter: Double { PlanPolygon.perimeter(outline) }

    public var height: Double? {
        guard let ceiling, ceiling > floor else { return nil }
        return ceiling - floor
    }

    /// For one flat ceiling. Nil when its height was not scanned.
    public var volume: Double? { height.map { $0 * area } }

    /// A place inside the room for its name, also in an L-shaped one.
    public var labelPoint: PlanPoint {
        guard let first = outline.first, outline.count >= 3 else { return outline.first ?? PlanPoint(0, 0) }
        let xs = outline.map(\.x), ys = outline.map(\.y)
        let x0 = xs.min() ?? first.x, x1 = xs.max() ?? first.x, y0 = ys.min() ?? first.y, y1 = ys.max() ?? first.y
        var best = first, most = -1.0
        for i in 1..<16 {
            for j in 1..<16 {
                let x = x0 + (x1 - x0) * Double(i) / 16, y = y0 + (y1 - y0) * Double(j) / 16
                guard PlanPolygon.contains(outline, x, y) else { continue }
                let room = distanceToEdge(x, y)
                if room > most + 1e-9 {
                    most = room
                    best = PlanPoint(x, y)
                }
            }
        }
        return best
    }

    private func distanceToEdge(_ x: Double, _ y: Double) -> Double {
        var least = Double.infinity
        for i in outline.indices {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            let dx = b.x - a.x, dy = b.y - a.y, square = dx * dx + dy * dy
            let t = square > 0 ? max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / square)) : 0
            least = min(least, hypot(x - a.x - t * dx, y - a.y - t * dy))
        }
        return least
    }
}
