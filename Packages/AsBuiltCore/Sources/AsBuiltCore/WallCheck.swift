import Foundation

/// What the LiDAR shows at one wall of a room layout. All distances in metres.
public struct WallFinding: Hashable, Sendable {
    public enum State: String, Sendable, CaseIterable {
        /// The scanned face lies where the wall is drawn, within 4 cm along its whole length.
        case matches
        /// The scanned face lies behind the drawn one, or is turned. The drawn position is wrong.
        case differs
        /// The scan gives no single answer; see `doubt`. A person has to look.
        case check
        /// Only things in front of the wall were seen. Its position comes from the room scan alone.
        case hidden
        /// Nothing was seen here.
        case notSeen
    }

    /// Why a person has to look.
    public enum Doubt: Hashable, Sendable {
        /// A surface stands this far in front of the drawn wall: the wall itself, a curtain, a panel or furniture.
        case standsInFront(Double)
        /// Two large faces this far apart: a window or door that is not marked, a panel or a curtain.
        case twoSurfaces(Double)
        /// Part of the length lies further back: an alcove, a niche, or the wall beside a wardrobe.
        case partFurtherBack(Double, share: Double)
        /// Part of the length stands further forward: a step, or a cupboard up to the ceiling.
        case partFurtherForward(Double, share: Double)
        /// The ceiling goes on this far behind the drawn wall, as it does above a wardrobe.
        case ceilingGoesOn(Double)
        /// The surface ends at this height although the ceiling is higher.
        case endsBelowCeiling(Double)
        /// No ceiling was seen, and the surface only up to this height.
        case topNotScanned(Double)
    }

    public var state: State
    public var doubt: Doubt?
    /// Scanned face relative to the drawn one at the middle of the wall; positive = further into the room.
    /// Nil when no face stands out.
    public var offset: Double?
    /// Change of that distance per metre along the wall's axis.
    public var slope = 0.0
    /// Largest distance between the drawn and the scanned face along the wall.
    public var distance = 0.0
    /// Parts of the wall, measured from its start, where its surface was not seen at any height.
    /// Its position there is inferred from the rest of the wall.
    public var unseen: [ClosedRange<Double>] = []
    /// Corner to corner along the scanned faces. Nil unless this wall and both neighbours gave one clear answer.
    public var scannedLength: Double?
    /// Elevation of the scanned floor and ceiling in front of this wall (Z up, project coordinates).
    public var floor: Double?
    public var ceiling: Double?

    public init(state: State) { self.state = state }

    public var scannedHeight: Double? {
        guard let floor, let ceiling, ceiling > floor else { return nil }
        return ceiling - floor
    }

    /// Is the scanned position clear enough to measure with?
    public var isClear: Bool { state == .matches || state == .differs }
}

/// The room-side face of a drawn wall in plan: x runs along it from its start, d into the room.
struct DrawnFace {
    let start: Vec3
    let along: Vec3
    let inward: Vec3
    let length: Double
    let foot: Double
    let height: Double

    init(_ e: BoxElement, among elements: [BoxElement]) {
        along = Vec3(e.xAxis.x, e.xAxis.y, 0).normalized
        inward = Vec3(-along.y, along.x, 0) * PlanTools.scannedSide(of: e, among: elements)
        start = e.center - along * (e.length / 2) + inward * (e.thickness / 2)
        length = e.length
        height = e.height
        foot = e.center.z - e.height / 2
    }

    var middle: Vec3 { start + along * (length / 2) }
    var end: Vec3 { start + along * length }
}

/// Compares the walls of a room layout with the surfaces the LiDAR saw.
///
/// Nothing can be seen through a wall. So the wall is the rearmost surface that faces the room along enough of its
/// length, and a surface behind the drawn face proves that the drawn position is wrong, for example when the room scan
/// drew the wall along the front of a wardrobe. A surface in front proves nothing: then a person has to look.
///
/// Both sides come from the same sensor, so a match is not a proof of accuracy.
/// Reference with the checked results: `06 Field Check/wall-check-sim`.
public enum WallCheck {
    /// Closer than this counts as the same surface.
    public static let tolerance = 0.04
    /// Written into `confidence` of a wall that the user moved with `moved(_:wall:to:)`.
    public static let movedNote = "Moved to the scanned wall face"
    /// Written into `confidence` by `withScannedHeight(_:_:)`.
    public static let heightNote = "Height set from the scan"
    /// Squares on the wall face.
    private static let cell = 0.10
    /// Corners and the edges at floor and ceiling are rounded in a scan, so this margin is left out.
    private static let edge = 0.10
    /// How far behind and in front of the drawn face to look.
    private static let reach = 0.9

    /// A surface point seen from the wall.
    private struct Spot {
        var x: Double, d: Double, h: Double
        /// Parts of its facing direction: into the room, along the wall, up.
        var inward: Double, along: Double, up: Double
    }

    /// A door, window or opening on the wall face.
    private struct Hole {
        var from: Double, to: Double, bottom: Double, top: Double

        /// Frames and reveals lie outside the opening itself, so 12 cm around it are left out as well.
        func covers(_ x: Double, _ h: Double) -> Bool {
            x > from - 0.12 && x < to + 0.12 && h > bottom - 0.12 && h < top + 0.12
        }
    }

    /// One flat surface parallel to the wall, or nearly so.
    private struct Layer {
        var offset = 0.0, slope = 0.0
        /// Per column of squares: was it seen there?
        var seen: [Bool] = []
        /// Where it begins and ends along the wall.
        var first = 0.0, last = 0.0
        /// Shares of all squares, of all columns, and of the columns where it reaches the ceiling.
        var share = 0.0, columns = 0.0, top = 0.0
        /// The same for the columns it covers, and for columns whose top is behind something else.
        var ownTop = 0.0, blockedTop = 0.0
        /// Height where most of it ends.
        var end = 0.0
    }

    // MARK: Check

    /// One finding per element, in the same order. Nil for everything that is not a wall.
    public static func findings(_ elements: [BoxElement], surface: ScannedSurface) -> [WallFinding?] {
        guard !surface.isEmpty else { return elements.map { _ in nil } }
        var points: [Vec3] = [], normals: [Vec3] = []
        points.reserveCapacity(surface.count)
        normals.reserveCapacity(surface.count)
        for i in 0..<surface.count {
            points.append(surface.point(i).zUp)
            normals.append(surface.normal(i).zUp)
        }
        let faces = drawnFaces(elements)
        var holes = [[Hole]](repeating: [], count: elements.count)
        for e in elements where [.door, .window, .opening].contains(e.kind) {
            guard let host = PlanTools.hostWall(of: e, among: elements), let face = faces[host.index] else { continue }
            let middle = face.length / 2 + host.along, bottom = e.center.z - e.height / 2 - face.foot
            holes[host.index].append(Hole(from: middle - e.length / 2, to: middle + e.length / 2, bottom: bottom, top: bottom + e.height))
        }
        var out = [WallFinding?](repeating: nil, count: elements.count)
        for i in elements.indices {
            guard let face = faces[i] else { continue }
            out[i] = judge(spots(points, normals, near: face), face, holes: holes[i])
        }
        // Lengths need the neighbouring walls, so they come last.
        let judged = out
        for i in elements.indices {
            guard var finding = judged[i], finding.isClear else { continue }
            finding.scannedLength = scannedLength(i, faces, judged)
            out[i] = finding
        }
        return out
    }

    private static func drawnFaces(_ elements: [BoxElement]) -> [DrawnFace?] {
        elements.map { $0.kind == .wall && $0.length > 0 && $0.height > 0 ? DrawnFace($0, among: elements) : nil }
    }

    private static func spots(_ points: [Vec3], _ normals: [Vec3], near face: DrawnFace) -> [Spot] {
        var out: [Spot] = []
        for i in points.indices {
            let v = points[i] - face.start
            let d = v.x * face.inward.x + v.y * face.inward.y
            guard d > -reach, d < 1.2 else { continue }
            let x = v.x * face.along.x + v.y * face.along.y
            guard x > 0, x < face.length else { continue }
            let n = normals[i]
            out.append(Spot(x: x, d: d, h: points[i].z - face.foot,
                            inward: n.x * face.inward.x + n.y * face.inward.y,
                            along: n.x * face.along.x + n.y * face.along.y, up: n.z))
        }
        return out
    }

    private static func judge(_ spots: [Spot], _ face: DrawnFace, holes: [Hole]) -> WallFinding {
        let floor = level(spots, length: face.length, near: 0, facingUp: true)
        let ceiling = level(spots, length: face.length, near: face.height, facingUp: false)
        let height = ceiling.map { max(0.5, min(face.height + 0.8, $0)) } ?? face.height
        let view = layers(spots, length: face.length, height: height, holes: holes)

        var finding = WallFinding(state: .notSeen)
        finding.floor = floor.map { $0 + face.foot }
        finding.ceiling = ceiling.map { $0 + face.foot }
        finding.unseen = [0...face.length]

        // Rearmost first. Nothing can be seen through a wall, so the wall is the rearmost surface
        // along enough of the length ...
        let all = view.layers.sorted { $0.offset < $1.offset }
        guard let most = all.map({ $0.columns }).max() else { return finding }
        let wide = all.indices.filter { all[$0].columns >= 0.5 * most }
        var main = wide[0]
        // ... unless it ends below the ceiling and a similar surface in front of it does not: a niche.
        let rear = all[main]
        if rear.top < 0.3 {
            let front = wide.dropFirst().first(where: { i in
                all[i].top >= 0.3 && all[i].columns >= 0.8 * rear.columns && all[i].share >= 0.6 * rear.share
            })
            if let front, all[front].offset - rear.offset < 0.45 { main = front }
        }
        // A window, door leaf or shallow niche the room scan did not mark: the larger face around it is the wall.
        let inner = all[main]
        for i in wide {
            let l = all[i], gap = l.offset - inner.offset
            guard gap > 0, gap < 0.15, l.share >= inner.share, l.columns >= inner.columns else { continue }
            if l.first <= inner.first && l.last >= inner.last {
                main = i
                break
            }
        }

        let wall = all[main]
        let atStart = wall.offset - wall.slope * face.length / 2, atEnd = wall.offset + wall.slope * face.length / 2
        let distance = max(abs(atStart), abs(atEnd))
        let isBehind = wall.offset <= tolerance
        if distance > tolerance && !isBehind && wall.top < 0.3 {
            finding.state = .hidden // only things that end below the ceiling
            return finding
        }
        finding.offset = wall.offset
        finding.slope = wall.slope
        finding.distance = distance
        finding.unseen = gaps(counted: view.counted, seen: wall.seen, length: face.length)
        if distance > tolerance && !isBehind {
            finding.state = .check
            finding.doubt = .standsInFront(wall.offset)
            return finding
        }
        finding.state = distance <= tolerance ? .matches : .differs
        finding.doubt = doubt(all, main, spots, face, ceiling: ceiling)
        if finding.doubt != nil { finding.state = .check }
        return finding
    }

    /// Anything that speaks against taking surface `main` for the wall.
    private static func doubt(_ all: [Layer], _ main: Int, _ spots: [Spot], _ face: DrawnFace,
                              ceiling: Double?) -> WallFinding.Doubt? {
        let wall = all[main]
        for i in all.indices where i != main {
            let gap = abs(all[i].offset - wall.offset)
            if gap < 0.15 && all[i].columns >= 0.5 * wall.columns { return .twoSurfaces(gap) }
        }
        for l in all where l.offset < wall.offset - tolerance {
            let touchesEnd = l.first <= 0.25 || l.last >= face.length - 0.25
            if l.columns >= 0.2 || (l.columns >= 0.08 && l.ownTop >= 0.5 && touchesEnd) {
                return .partFurtherBack(wall.offset - l.offset, share: l.columns)
            }
        }
        let inFront = all.filter { $0.offset > wall.offset && $0.columns >= 0.3 }
        for l in inFront {
            // Nothing of the wall is seen above or beside it in these columns.
            let covered = l.seen.filter { $0 }.count
            let both = zip(l.seen, wall.seen).filter { $0.0 && $0.1 }.count
            if Double(both) < 0.3 * Double(covered) { return .partFurtherForward(l.offset - wall.offset, share: l.columns) }
        }
        if inFront.isEmpty && wall.offset > -0.2 {
            let behind = ceilingBehind(spots, length: face.length, ceiling: ceiling ?? face.height)
            if behind.share >= 0.3 { return .ceilingGoesOn(behind.depth) }
        }
        guard wall.top + wall.blockedTop < 0.3 else { return nil }
        if let ceiling {
            if inFront.isEmpty && wall.end < ceiling - 0.25 { return .endsBelowCeiling(wall.end) }
        } else if wall.end < face.height - 0.5 {
            return .topNotScanned(wall.end)
        }
        return nil
    }

    // MARK: Surfaces

    /// Height of the floor or ceiling in front of the wall: the outermost level that is large enough.
    private static func level(_ spots: [Spot], length: Double, near expected: Double, facingUp: Bool) -> Double? {
        let step = 0.02
        var heights: [Double] = []
        var squares: [Int: Set<Int>] = [:]
        for s in spots {
            let up = facingUp ? s.up : -s.up
            guard up > 0.9, s.d > 0.1, s.x > edge, s.x < length - edge, abs(s.h - expected) < 0.8 else { continue }
            heights.append(s.h)
            squares[Int((s.h / step).rounded()), default: []].insert(Int(s.x / cell) * 1000 + Int(s.d / cell))
        }
        guard heights.count >= 8, let lowest = squares.keys.min(), let highest = squares.keys.max() else { return nil }
        let sizes: [Int] = (lowest...highest).map { k in
            squares[k - 1, default: []].union(squares[k, default: []]).union(squares[k + 1, default: []]).count
        }
        guard let most = sizes.max(), most >= 8 else { return nil }
        let enough = max(8, 0.25 * Double(most))
        let large = sizes.indices.filter { Double(sizes[$0]) >= enough }
        guard let outer = facingUp ? large.first : large.last else { return nil }
        var best = outer
        for k in max(0, outer - 2)...min(sizes.count - 1, outer + 2) where sizes[k] > sizes[best] { best = k }
        return median(heights.filter { abs(Int(($0 / step).rounded()) - lowest - best) <= 1 })
    }

    /// How far the ceiling goes on behind the drawn face without a gap, and along which share of the wall.
    private static func ceilingBehind(_ spots: [Spot], length: Double, ceiling: Double) -> (depth: Double, share: Double) {
        let columns = max(1, Int((length / cell).rounded(.up)))
        var got = [Set<Int>](repeating: [], count: columns)
        var otherSide = Set<Int>()
        for s in spots where s.d < 0 {
            if s.inward < -0.9 && s.d > -0.5 { otherSide.insert(Int(s.x / cell)) }
            if s.up < -0.9 && abs(s.h - ceiling) < 0.08 && s.x > edge && s.x < length - edge {
                got[min(columns - 1, Int(s.x / cell))].insert(Int(-s.d / cell))
            }
        }
        // The wall was also scanned from the next room, so that ceiling is not this room's.
        if Double(otherSide.count) > 0.2 * Double(columns) { return (0, 0) }
        var deep: [Double] = []
        for c in 0..<columns {
            var k = 0
            while (max(0, c - 1)...min(columns - 1, c + 1)).contains(where: { got[$0].contains(k) }) { k += 1 }
            if k >= 2 { deep.append(Double(k) * cell) }
        }
        return (median(deep) ?? 0, Double(deep.count) / Double(columns))
    }

    /// The surfaces that face the room near the drawn wall, and which columns of squares count (outside openings).
    private static func layers(_ spots: [Spot], length: Double, height: Double, holes: [Hole]) -> (layers: [Layer], counted: [Bool]) {
        let columns = max(1, Int((length / cell).rounded(.up))), rows = max(1, Int((height / cell).rounded(.up)))
        var counts = [Bool](repeating: false, count: columns * rows)
        for c in 0..<columns {
            for r in 0..<rows {
                let x = (Double(c) + 0.5) * cell, h = (Double(r) + 0.5) * cell
                guard x >= edge, x <= length - edge, h >= edge, h <= height - edge else { continue }
                counts[c * rows + r] = !holes.contains(where: { $0.covers(x, h) })
            }
        }
        let total = counts.filter { $0 }.count
        let counted: [Bool] = (0..<columns).map { c in counts[(c * rows)..<(c * rows + rows)].contains(true) }

        // Points that face the room, with their square. x is measured from the middle of the wall.
        var square: [Int] = [], x: [Double] = [], d: [Double] = [], turn: [Double] = []
        var blocked = Set<Int>()
        for s in spots where s.x > edge && s.x < length - edge && s.h < height - edge {
            if s.h > height - 0.45 && s.d > tolerance && s.d < 0.8 { blocked.insert(Int(s.x / cell)) }
            guard s.inward > 0.9, s.h > edge, s.d < reach else { continue }
            let i = min(columns - 1, Int(s.x / cell)) * rows + min(rows - 1, Int(s.h / cell))
            guard counts[i] else { continue }
            square.append(i)
            x.append(s.x - length / 2)
            d.append(s.d)
            turn.append(atan2(-s.along, s.inward) * 180 / Double.pi)
        }
        guard total >= 10, d.count >= 10, let typical = median(turn) else { return ([], counted) }

        let need = max(12, 0.04 * Double(total))
        let found = planes(square, x, d, turn, squares: columns * rows, typical: typical, need: need)
        // Every point belongs to the nearest surface.
        var owner = [Int](repeating: -1, count: d.count)
        for i in d.indices {
            var best = tolerance
            for (k, p) in found.enumerated() {
                let gap = abs(d[i] - p.offset - p.slope * x[i])
                if gap < best {
                    best = gap
                    owner[i] = k
                }
            }
        }
        let countedRows = (0..<rows).filter { r in (0..<columns).contains(where: { counts[$0 * rows + r] }) }
        let topRows = countedRows.suffix(2)
        func reachesTop(_ squares: [Bool], _ c: Int) -> Bool { topRows.contains(where: { squares[c * rows + $0] }) }
        let topCounted: [Bool] = (0..<columns).map { reachesTop(counts, $0) }
        let countedColumns = max(1, counted.filter { $0 }.count), topColumns = max(1, topCounted.filter { $0 }.count)

        var out: [Layer] = []
        for (k, p) in found.enumerated() {
            var mine = [Bool](repeating: false, count: columns * rows)
            for i in d.indices where owner[i] == k { mine[square[i]] = true }
            let size = mine.filter { $0 }.count
            guard Double(size) >= need else { continue }
            var l = Layer()
            l.offset = p.offset
            l.slope = p.slope
            l.seen = (0..<columns).map { c in mine[(c * rows)..<(c * rows + rows)].contains(true) }
            let own = l.seen.indices.filter { l.seen[$0] }
            guard let first = own.first, let last = own.last else { continue }
            l.first = Double(first) * cell
            l.last = Double(last + 1) * cell
            l.share = Double(size) / Double(total)
            l.columns = Double(own.count) / Double(countedColumns)
            let ownTop = own.filter { topCounted[$0] }
            let reached = ownTop.filter { reachesTop(mine, $0) }.count
            l.top = Double(reached) / Double(topColumns)
            l.ownTop = Double(reached) / Double(max(1, ownTop.count))
            let covered = (0..<columns).filter { topCounted[$0] && blocked.contains($0) && !reachesTop(mine, $0) }.count
            l.blockedTop = Double(covered) / Double(topColumns)
            for r in 0..<rows {
                let width = (0..<columns).filter { mine[$0 * rows + r] }.count
                if Double(width) >= 0.3 * Double(own.count) { l.end = Double(r + 1) * cell }
            }
            out.append(l)
        }
        return (out, counted)
    }

    /// Finds up to six flat surfaces, the one that covers most squares first.
    private static func planes(_ square: [Int], _ x: [Double], _ d: [Double], _ turn: [Double],
                               squares: Int, typical: Double, need: Double) -> [(offset: Double, slope: Double)] {
        let step = 0.01, low = -180, bins = 361
        let middle = (max(-5, min(5, typical)) * 2).rounded() / 2
        var found: [(offset: Double, slope: Double)] = []
        var used = [Bool](repeating: false, count: d.count)
        // Which square was counted in which 1 cm step, by number of the try. Saves clearing the table every time.
        var mark = [UInt16](repeating: 0, count: bins * squares)
        var attempt: UInt16 = 0
        func gap(_ i: Int, _ p: (offset: Double, slope: Double)) -> Double { abs(d[i] - p.offset - p.slope * x[i]) }
        for _ in 0..<6 {
            var best = (size: -1, offset: 0.0, slope: 0.0)
            for degrees in [middle, middle - 0.5, middle + 0.5, middle - 1, middle + 1] {
                attempt += 1
                let slope = tan(degrees * Double.pi / 180)
                var sizes = [Int](repeating: 0, count: bins)
                for i in d.indices where !used[i] {
                    let b = Int(((d[i] - slope * x[i]) / step).rounded()) - low
                    for n in (b - 1)...(b + 1) {
                        let bin = max(0, min(bins - 1, n)), at = bin * squares + square[i]
                        if mark[at] != attempt {
                            mark[at] = attempt
                            sizes[bin] += 1
                        }
                    }
                }
                guard let size = sizes.max(), let bin = sizes.firstIndex(of: size) else { continue }
                if size > best.size + (degrees == middle ? 0 : 2) {
                    best = (size: size, offset: Double(bin + low) * step, slope: slope)
                }
            }
            guard Double(best.size) >= 0.6 * need else { break }
            var plane = (offset: best.offset, slope: best.slope)
            for limit in [0.03, 0.02, 0.02] {
                let members = d.indices.filter { !used[$0] && gap($0, plane) < limit }
                guard members.count >= 10 else { break }
                plane = fit(members, x, d, turn)
            }
            for i in d.indices where gap(i, plane) < tolerance { used[i] = true }
            found.append(plane)
        }
        return found
    }

    /// Least-squares line through these points. Its direction stays within 0.75 degrees of the direction the points
    /// face: a line through two parallel surfaces is not a wall.
    private static func fit(_ members: [Int], _ x: [Double], _ d: [Double], _ turn: [Double]) -> (offset: Double, slope: Double) {
        let n = Double(members.count)
        let mx = members.reduce(0.0) { $0 + x[$1] } / n, md = members.reduce(0.0) { $0 + d[$1] } / n
        var xx = 0.0, xd = 0.0
        for i in members {
            xx += (x[i] - mx) * (x[i] - mx)
            xd += (x[i] - mx) * (d[i] - md)
        }
        let facing = median(members.map { turn[$0] }) ?? 0
        let least = tan((facing - 0.75) * Double.pi / 180), most = tan((facing + 0.75) * Double.pi / 180)
        let slope = xx > 1e-9 ? xd / xx : tan(facing * Double.pi / 180)
        if slope >= least && slope <= most { return (offset: md - slope * mx, slope: slope) }
        let limited = max(least, min(most, slope))
        return (offset: median(members.map { d[$0] - limited * x[$0] }) ?? md, slope: limited)
    }

    /// Parts of the wall of at least 30 cm without any seen surface. Parts taken up by openings do not count.
    private static func gaps(counted: [Bool], seen: [Bool], length: Double) -> [ClosedRange<Double>] {
        let columns = counted.indices.filter { counted[$0] }
        var out: [ClosedRange<Double>] = []
        var k = 0
        while k < columns.count {
            guard !seen[columns[k]] else { k += 1; continue }
            var last = k
            while last + 1 < columns.count && !seen[columns[last + 1]] && columns[last + 1] == columns[last] + 1 { last += 1 }
            // The margin at a corner belongs to the part next to it.
            let from = columns[k] <= 1 ? 0 : Double(columns[k]) * cell
            let end = Double(columns[last] + 1) * cell, to = end >= length - 0.25 ? length : end
            if to - from >= 0.3 { out.append(from...to) }
            k = last + 1
        }
        return out
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let v = values.sorted(), half = v.count / 2
        return v.count % 2 == 1 ? v[half] : (v[half - 1] + v[half]) / 2
    }

    // MARK: Corners

    /// The scanned face as a line in plan.
    private static func scannedLine(_ face: DrawnFace, _ finding: WallFinding) -> (point: Vec3, direction: Vec3) {
        (point: face.middle + face.inward * (finding.offset ?? 0), direction: (face.along + face.inward * finding.slope).normalized)
    }

    /// The wall that meets wall `i` at its start or end: the nearest wall end within 80 cm that is not nearly parallel.
    private static func neighbour(of i: Int, atEnd: Bool, _ faces: [DrawnFace?]) -> (index: Int, atEnd: Bool)? {
        guard let face = faces[i] else { return nil }
        let corner = atEnd ? face.end : face.start
        var best: (index: Int, atEnd: Bool)?
        var nearest = 0.8
        for (k, other) in faces.enumerated() {
            guard k != i, let other, abs(face.along.dot(other.along)) <= 0.906 else { continue }
            for theirEnd in [false, true] {
                let v = (theirEnd ? other.end : other.start) - corner
                let gap = Vec3(v.x, v.y, 0).length
                if gap < nearest {
                    nearest = gap
                    best = (index: k, atEnd: theirEnd)
                }
            }
        }
        return best
    }

    /// Where two lines meet in plan. Nil when they are within 25 degrees of parallel.
    private static func crossing(_ p: Vec3, _ u: Vec3, _ q: Vec3, _ v: Vec3) -> Vec3? {
        let c = u.x * v.y - u.y * v.x
        guard abs(c) >= 0.42 else { return nil }
        return p + u * (((q.x - p.x) * v.y - (q.y - p.y) * v.x) / c)
    }

    private static func scannedLength(_ i: Int, _ faces: [DrawnFace?], _ findings: [WallFinding?]) -> Double? {
        guard let face = faces[i], let own = findings[i] else { return nil }
        let line = scannedLine(face, own)
        var corners: [Vec3] = []
        for atEnd in [false, true] {
            guard let n = neighbour(of: i, atEnd: atEnd, faces), let other = faces[n.index], let theirs = findings[n.index], theirs.isClear else { return nil }
            let next = scannedLine(other, theirs)
            guard let corner = crossing(line.point, line.direction, next.point, next.direction) else { return nil }
            corners.append(corner)
        }
        return (corners[1] - corners[0]).dot(line.direction)
    }

    // MARK: Correction

    /// The layout with one wall moved to its scanned face. The walls beside it get longer or shorter so that the corners
    /// close again, and its doors and windows move along. Nothing else changes. Only call this when the user asks for it.
    public static func moved(_ elements: [BoxElement], wall index: Int, to finding: WallFinding) -> [BoxElement] {
        guard elements.indices.contains(index), finding.offset != nil else { return elements }
        let faces = drawnFaces(elements)
        guard let old = faces[index] else { return elements }
        let line = scannedLine(old, finding)
        let along = line.direction, inward = (old.inward - old.along * finding.slope).normalized
        var out = elements
        var corners: [Vec3] = []
        for atEnd in [false, true] {
            if let n = neighbour(of: index, atEnd: atEnd, faces), let other = faces[n.index],
               let corner = crossing(line.point, along, other.start, other.along) {
                corners.append(corner)
                guard let next = stretched(out, n.index, atEnd: n.atEnd, to: corner) else { return elements }
                out[n.index] = next
            } else {
                corners.append(line.point + along * ((atEnd ? old.end : old.start) - line.point).dot(along))
            }
        }
        let length = (corners[1] - corners[0]).dot(along)
        guard length > 0.1 else { return elements }
        var wall = elements[index]
        let center = (corners[0] + corners[1]) / 2 - inward * (wall.thickness / 2)
        wall.center = Vec3(center.x, center.y, wall.center.z)
        wall.xAxis = along
        wall.length = length
        wall.scannedSide = PlanTools.scannedSide(of: elements[index], among: elements)
        wall.confidence = noted(wall.confidence, movedNote)
        out[index] = wall
        for i in elements.indices where [.door, .window, .opening].contains(elements[i].kind) {
            guard let host = PlanTools.hostWall(of: elements[i], among: elements), host.index == index else { continue }
            let e = elements[i], v = e.center - old.middle
            let x = v.x * old.along.x + v.y * old.along.y, d = v.x * old.inward.x + v.y * old.inward.y
            let place = line.point + along * x + inward * d
            out[i].center = Vec3(place.x, place.y, e.center.z)
            let a = Vec3(e.xAxis.x, e.xAxis.y, 0)
            out[i].xAxis = (along * a.dot(old.along) + inward * a.dot(old.inward)).normalized
        }
        return out
    }

    /// A wall with one end moved along its own line to the corner. Nil when nothing would be left of it.
    private static func stretched(_ elements: [BoxElement], _ index: Int, atEnd: Bool, to corner: Vec3) -> BoxElement? {
        var e = elements[index]
        let face = DrawnFace(e, among: elements)
        let v = corner - face.start
        let x = v.x * face.along.x + v.y * face.along.y
        let from = atEnd ? 0 : x, to = atEnd ? x : e.length
        guard to - from > 0.1 else { return nil }
        e.scannedSide = PlanTools.scannedSide(of: e, among: elements)
        e.center = e.center + face.along * ((from + to) / 2 - e.length / 2)
        e.length = to - from
        return e
    }

    /// The same wall from the scanned floor to the scanned ceiling.
    public static func withScannedHeight(_ e: BoxElement, _ finding: WallFinding) -> BoxElement {
        guard let floor = finding.floor, let height = finding.scannedHeight else { return e }
        var out = e
        out.height = height
        out.center.z = floor + height / 2
        out.confidence = noted(e.confidence, heightNote)
        return out
    }

    private static func noted(_ notes: String?, _ new: String) -> String {
        guard let notes else { return new }
        return notes.contains(new) ? notes : notes + "; " + new
    }
}
