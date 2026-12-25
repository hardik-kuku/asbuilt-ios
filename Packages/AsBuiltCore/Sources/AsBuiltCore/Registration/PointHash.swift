import Foundation

/// Packed grid-cell key -> position in insertion order (0, 1, 2 ...).
/// Open addressing: aligning a pass does many millions of lookups, too many for Dictionary.
struct KeyIndex {
    private var keys: [Int64]
    private var values: [Int32]
    private(set) var count = 0
    private static let vacant = Int64.min

    init(capacity: Int = 0) {
        var size = 16
        while size < capacity * 2 { size *= 2 }
        keys = [Int64](repeating: KeyIndex.vacant, count: size)
        values = [Int32](repeating: 0, count: size)
    }

    @inline(__always)
    private static func firstSlot(_ key: Int64, _ mask: Int) -> Int {
        var h = UInt64(bitPattern: key)
        h ^= h >> 33
        h = h &* 0xff51_afd7_ed55_8ccd
        h ^= h >> 33
        return Int(truncatingIfNeeded: h) & mask
    }

    /// Position of `key`, or -1 when it was never inserted.
    @inline(__always)
    func find(_ key: Int64) -> Int {
        let mask = keys.count - 1
        var i = KeyIndex.firstSlot(key, mask)
        while true {
            let k = keys[i]
            if k == key { return Int(values[i]) }
            if k == KeyIndex.vacant { return -1 }
            i = (i + 1) & mask
        }
    }

    /// Position of `key`, inserting it when it is new.
    mutating func insert(_ key: Int64) -> Int {
        if (count + 1) * 2 > keys.count { grow() }
        let mask = keys.count - 1
        var i = KeyIndex.firstSlot(key, mask)
        while keys[i] != KeyIndex.vacant {
            if keys[i] == key { return Int(values[i]) }
            i = (i + 1) & mask
        }
        keys[i] = key
        values[i] = Int32(count)
        count += 1
        return count - 1
    }

    private mutating func grow() {
        let oldKeys = keys
        let oldValues = values
        keys = [Int64](repeating: KeyIndex.vacant, count: oldKeys.count * 2)
        values = [Int32](repeating: 0, count: oldKeys.count * 2)
        let mask = keys.count - 1
        for j in 0..<oldKeys.count where oldKeys[j] != KeyIndex.vacant {
            var i = KeyIndex.firstSlot(oldKeys[j], mask)
            while keys[i] != KeyIndex.vacant { i = (i + 1) & mask }
            keys[i] = oldKeys[j]
            values[i] = oldValues[j]
        }
    }
}

/// Item numbers grouped by grid cell.
struct CellTable {
    private let cells: KeyIndex
    private let start: [Int32]
    /// Item numbers; the items of one cell stand together.
    let order: [Int32]

    init(count: Int, key: (Int) -> Int64) {
        var index = KeyIndex(capacity: count / 8)
        var cellOf = [Int32](repeating: 0, count: count)
        for i in 0..<count { cellOf[i] = Int32(index.insert(key(i))) }
        var first = [Int32](repeating: 0, count: index.count + 1)
        for c in cellOf { first[Int(c) + 1] += 1 }
        for c in 0..<index.count { first[c + 1] += first[c] }
        var next = first
        var sorted = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            let c = Int(cellOf[i])
            sorted[Int(next[c])] = Int32(i)
            next[c] += 1
        }
        cells = index
        start = first
        order = sorted
    }

    /// Where the items of one cell stand in `order`; empty for a vacant cell.
    @inline(__always)
    func range(_ key: Int64) -> Range<Int> {
        let c = cells.find(key)
        return c < 0 ? 0..<0 : Int(start[c])..<Int(start[c + 1])
    }
}

/// Uniform-grid spatial hash over a fixed point array.
struct PointHash {
    let points: [Vec3]
    let cell: Double
    private let table: CellTable

    static func key(_ p: Vec3, cell: Double) -> Int64 {
        key(Int64((p.x / cell).rounded(.down)), Int64((p.y / cell).rounded(.down)), Int64((p.z / cell).rounded(.down)))
    }

    static func key(_ x: Int64, _ y: Int64, _ z: Int64) -> Int64 {
        let bias: Int64 = 1 << 20, mask: Int64 = (1 << 21) - 1
        return (((x + bias) & mask) << 42) | (((y + bias) & mask) << 21) | ((z + bias) & mask)
    }

    /// Range of cell numbers that touch `center` ± `r` along one axis.
    @inline(__always)
    static func cells(_ center: Double, _ r: Double, _ cell: Double) -> ClosedRange<Int64> {
        Int64(((center - r) / cell).rounded(.down))...Int64(((center + r) / cell).rounded(.down))
    }

    init(_ points: [Vec3], cell: Double) {
        self.points = points
        self.cell = cell
        table = CellTable(count: points.count) { PointHash.key(points[$0], cell: cell) }
    }

    /// Calls `body` with the number of every point within `r` of `p`, and its offset from `p`.
    @inline(__always)
    func forEach(near p: Vec3, within r: Double, _ body: (Int, Vec3) -> Void) {
        let r2 = r * r
        for x in PointHash.cells(p.x, r, cell) {
            for y in PointHash.cells(p.y, r, cell) {
                for z in PointHash.cells(p.z, r, cell) {
                    for t in table.range(PointHash.key(x, y, z)) {
                        let i = Int(table.order[t])
                        let d = points[i] - p
                        if d.dot(d) <= r2 { body(i, d) }
                    }
                }
            }
        }
    }

    func indices(near p: Vec3, within r: Double) -> [Int] {
        var out: [Int] = []
        forEach(near: p, within: r) { i, _ in out.append(i) }
        return out
    }

    func nearest(to p: Vec3, within r: Double) -> Int? {
        var best: Int?
        var bestD = Double.infinity
        forEach(near: p, within: r) { i, d in
            let l = d.dot(d)
            if l < bestD { bestD = l; best = i }
        }
        return best
    }

    /// Groups points that are connected by steps of at most `reach`.
    static func clusters(_ points: [Vec3], reach: Double) -> [[Int]] {
        let hash = PointHash(points, cell: reach)
        var seen = [Bool](repeating: false, count: points.count)
        var out: [[Int]] = []
        for i in 0..<points.count where !seen[i] {
            seen[i] = true
            var group = [i]
            var next = 0
            while next < group.count {
                hash.forEach(near: points[group[next]], within: reach) { j, _ in
                    if !seen[j] { seen[j] = true; group.append(j) }
                }
                next += 1
            }
            out.append(group)
        }
        return out
    }
}

/// An axis-aligned box around some points.
struct Bounds {
    var low = Vec3(.infinity, .infinity, .infinity)
    var high = Vec3(-.infinity, -.infinity, -.infinity)

    init() {}

    init<S: Sequence>(_ points: S) where S.Element == Vec3 {
        for p in points { add(p) }
    }

    mutating func add(_ p: Vec3) {
        low = Vec3(min(low.x, p.x), min(low.y, p.y), min(low.z, p.z))
        high = Vec3(max(high.x, p.x), max(high.y, p.y), max(high.z, p.z))
    }

    var isEmpty: Bool { low.x > high.x }
    var center: Vec3 { (low + high) * 0.5 }
    var size: Vec3 { high - low }
    /// Radius of the sphere through the corners.
    var radius: Double { size.length / 2 }
    /// Longest horizontal extent (diagonal of the footprint).
    var footprint: Double { (size.x * size.x + size.z * size.z).squareRoot() }

    @inline(__always)
    func contains(_ p: Vec3) -> Bool {
        p.x >= low.x && p.y >= low.y && p.z >= low.z && p.x <= high.x && p.y <= high.y && p.z <= high.z
    }

    func grown(by m: Vec3) -> Bounds {
        var b = self
        b.low = low - m
        b.high = high + m
        return b
    }
}
