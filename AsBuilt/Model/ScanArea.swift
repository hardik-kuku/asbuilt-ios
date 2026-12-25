import Foundation
import AsBuiltCore

/// The part of a scan that is wanted, as a box that a person sets in the 3D view: for example without the building next
/// door. It lies along the walls. The scan files stay complete; only `area.json` is written.
struct ScanArea: Equatable {
    enum Side: String, CaseIterable, Identifiable {
        case left = "Left", right = "Right", front = "Front", back = "Back", bottom = "Bottom", top = "Top"
        var id: String { rawValue }
        /// 0 along the main direction, 1 across it, 2 up.
        var axis: Int { self == .left || self == .right ? 0 : self == .front || self == .back ? 1 : 2 }
        /// The side with the smaller coordinate.
        var isLow: Bool { self == .left || self == .front || self == .bottom }
    }

    /// Two sides are never closer together than this.
    static let smallest = 0.3
    /// A side that was not set lies this far outside the scan, so it leaves nothing out.
    private static let open = 1000.0

    /// Direction of the box in plan, radians, anticlockwise from X (Z up).
    let angle: Double
    /// The scan itself: smallest and largest position in the three directions.
    let low: [Double], high: [Double]
    /// Sides that were moved inwards. The others leave nothing out.
    private(set) var limits: [Side: Double] = [:]

    /// - Parameter points: positions of the scan, Z up.
    init?(angle: Double, points: some Sequence<Vec3>) {
        var low = [Double](repeating: .infinity, count: 3), high = [Double](repeating: -.infinity, count: 3)
        let c = cos(angle), s = sin(angle)
        for p in points where p.x.isFinite && p.y.isFinite && p.z.isFinite {
            let q = [p.x * c + p.y * s, p.y * c - p.x * s, p.z]
            for k in 0..<3 { low[k] = min(low[k], q[k]); high[k] = max(high[k], q[k]) }
        }
        guard (0..<3).allSatisfy({ low[$0] <= high[$0] }) else { return nil }
        self.angle = angle
        self.low = low
        self.high = high
    }

    /// Where a side is now.
    subscript(side: Side) -> Double { limits[side] ?? (side.isLow ? low : high)[side.axis] }

    /// Where a side can be moved to. Nil for a scan that is too small in this direction.
    func range(_ side: Side) -> ClosedRange<Double>? {
        let k = side.axis
        let from = side.isLow ? low[k] : self[Self.opposite(side)] + Self.smallest
        let to = side.isLow ? self[Self.opposite(side)] - Self.smallest : high[k]
        return to - from > 0.01 ? from...to : nil
    }

    private static func opposite(_ side: Side) -> Side {
        switch side {
        case .left: return .right
        case .right: return .left
        case .front: return .back
        case .back: return .front
        case .bottom: return .top
        case .top: return .bottom
        }
    }

    /// Moves one side. At the edge of the scan it leaves nothing out any more.
    mutating func move(_ side: Side, to value: Double) {
        guard value.isFinite, let range = range(side) else { return }
        let v = min(range.upperBound, max(range.lowerBound, value))
        let isOpen = side.isLow ? v <= low[side.axis] + 0.005 : v >= high[side.axis] - 0.005
        limits[side] = isOpen ? nil : v
    }

    mutating func reset() { limits = [:] }
    var isWhole: Bool { limits.isEmpty }
    /// Length, width and height of the box in metres.
    var size: [Double] { [self[.right] - self[.left], self[.back] - self[.front], self[.top] - self[.bottom]] }

    private func corner(_ u: Double, _ v: Double) -> PlanPoint {
        PlanPoint(u * cos(angle) - v * sin(angle), u * sin(angle) + v * cos(angle))
    }

    /// The eight corners (Z up), the four at the bottom first, and the edges between them.
    var corners: [Vec3] {
        [self[.bottom], self[.top]].flatMap { z in
            [corner(self[.left], self[.front]), corner(self[.right], self[.front]), corner(self[.right], self[.back]), corner(self[.left], self[.back])]
                .map { Vec3($0.x, $0.y, z) }
        }
    }
    static let edges: [UInt32] = [0, 1, 1, 2, 2, 3, 3, 0, 4, 5, 5, 6, 6, 7, 7, 4, 0, 4, 1, 5, 2, 6, 3, 7]
    /// Corners of one side of the box, in order around it.
    static func face(_ side: Side) -> [Int] {
        switch side {
        case .left: return [0, 3, 7, 4]
        case .right: return [1, 2, 6, 5]
        case .front: return [0, 1, 5, 4]
        case .back: return [3, 2, 6, 7]
        case .bottom: return [0, 1, 2, 3]
        case .top: return [4, 5, 6, 7]
        }
    }

    // MARK: File

    /// `Exporter` and `BoxElement.approved(in:)` leave out what lies outside the area. The app and the report say so.
    static let limitsFiles = true

    static func file(in dir: URL) -> URL { dir.appendingPathComponent("area.json") }

    /// The area that was saved for a scan. Nil: the whole scan is wanted. When the saved area cannot be read, a region that
    /// holds nothing: the files must not quietly contain what the user wanted to leave out.
    static func region(in dir: URL) -> ScanRegion? {
        if isUnreadable(in: dir) { return ScanRegion(lowest: 1, highest: 0) }
        return JSONIO.read(ScanRegion.self, from: file(in: dir)).flatMap { $0.isUnlimited ? nil : $0 }
    }

    /// An area was saved, but the file is damaged.
    static func isUnreadable(in dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: file(in: dir).path) && JSONIO.read(ScanRegion.self, from: file(in: dir)) == nil
    }

    static let unreadable = "The saved scan area cannot be read, so nothing of the scan is exported. Open the 3D view, choose Area and set it again."

    /// The box as a region. Nil when it leaves nothing out.
    var region: ScanRegion? {
        guard !isWhole else { return nil }
        func far(_ side: Side) -> Double { limits[side] ?? (side.isLow ? low[side.axis] - Self.open : high[side.axis] + Self.open) }
        let hasPlan = limits.keys.contains { $0.axis < 2 }
        let outline = [corner(far(.left), far(.front)), corner(far(.right), far(.front)), corner(far(.right), far(.back)), corner(far(.left), far(.back))]
        return ScanRegion(outline: hasPlan ? outline : [], lowest: limits[.bottom], highest: limits[.top])
    }

    /// Takes over a saved box. False when the region has another shape or direction; then this box stays as it is.
    mutating func take(_ r: ScanRegion) -> Bool {
        var new = self
        new.reset()
        if !r.outline.isEmpty {
            guard r.outline.count == 4 else { return false }
            let c = cos(angle), s = sin(angle)
            let q = r.outline.map { (u: $0.x * c + $0.y * s, v: $0.y * c - $0.x * s) }
            guard abs(q[0].v - q[1].v) < 0.01, abs(q[1].u - q[2].u) < 0.01, abs(q[2].v - q[3].v) < 0.01, abs(q[3].u - q[0].u) < 0.01,
                  q[0].u < q[1].u, q[0].v < q[3].v else { return false }
            for (side, value) in [(Side.left, q[0].u), (.right, q[1].u), (.front, q[0].v), (.back, q[3].v)] { new.set(side, value) }
        }
        if let z = r.lowest { new.set(.bottom, z) }
        if let z = r.highest { new.set(.top, z) }
        self = new
        return true
    }

    private mutating func set(_ side: Side, _ value: Double) {
        if side.isLow ? value > low[side.axis] : value < high[side.axis] { limits[side] = value }
    }

    /// Saves the box, or takes the limit away when it leaves nothing out.
    func save(to dir: URL) throws {
        let file = Self.file(in: dir)
        if let region { try JSONIO.write(region, to: file) }
        else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
