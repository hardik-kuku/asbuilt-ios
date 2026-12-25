import Foundation

/// One of the two main directions of the building in plan, with the way across it.
enum PlanAxis: CaseIterable {
    case x, y

    var direction: Vec3 { self == .x ? Vec3(1, 0, 0) : Vec3(0, 1, 0) }

    @inline(__always)
    func along(_ p: Vec3) -> Double { self == .x ? p.x : p.y }
    @inline(__always)
    func across(_ p: Vec3) -> Double { self == .x ? p.y : p.x }

    func point(along a: Double, across c: Double, z: Double) -> Vec3 { self == .x ? Vec3(a, c, z) : Vec3(c, a, z) }
}

/// A square of a grid over the plan.
struct PlanCell: Hashable {
    var x: Int
    var y: Int

    init(_ x: Int, _ y: Int) {
        self.x = x
        self.y = y
    }

    init(_ p: Vec3, size: Double) {
        x = Int((p.x / size).rounded(.down))
        y = Int((p.y / size).rounded(.down))
    }

    var key: Int64 { PointHash.key(Int64(x), Int64(y), 0) }
}

/// Plan cells sorted into rows along one direction. Rows are counted from the first one that holds a cell.
struct CellRows {
    struct Cell {
        var along: Int
        /// Place in the list of cells the rows were made from.
        var index: Int
    }

    /// Grid number of row 0.
    let first: Int
    private let cells: [Cell]
    /// Where each row begins in `cells`.
    private let start: [Int]

    /// Uses the cells for which `include` holds.
    init(_ list: [PlanCell], along axis: PlanAxis, where include: (Int) -> Bool = { _ in true }) {
        func row(_ i: Int) -> Int { axis == .x ? list[i].y : list[i].x }
        let used = list.indices.filter(include)
        let low = used.map(row).min() ?? 0, high = used.map(row).max() ?? -1
        var next = [Int](repeating: 0, count: high - low + 2)
        for i in used { next[row(i) - low + 1] += 1 }
        for k in 1..<next.count { next[k] += next[k - 1] }
        first = low
        start = next
        var sorted = [Cell](repeating: Cell(along: 0, index: 0), count: used.count)
        for i in used {
            sorted[next[row(i) - low]] = Cell(along: axis == .x ? list[i].x : list[i].y, index: i)
            next[row(i) - low] += 1
        }
        for k in 0..<(start.count - 1) { sorted[start[k]..<start[k + 1]].sort { $0.along < $1.along } }
        cells = sorted
    }

    var count: Int { start.count - 1 }

    func size(of row: Int) -> Int { start[row + 1] - start[row] }

    /// The cells of some neighbouring rows, one row after the other. Rows that do not exist are left out.
    func cells(from: Int, to: Int) -> ArraySlice<Cell> {
        let low = max(0, from), high = min(count, to + 1)
        return low < high ? cells[start[low]..<start[high]] : []
    }

    /// Number of cells from the first to the last one of the longest run in a row. Up to 20 missing cells are bridged.
    func longestRun(_ row: Int) -> Int {
        var best = 0, run = 0
        var previous: Int?
        for c in cells(from: row, to: row) {
            if let previous, c.along - previous <= 21 { run += c.along - previous } else { run = 1 }
            best = max(best, run)
            previous = c.along
        }
        return best
    }

    /// Runs along some neighbouring rows taken together: first and last cell. Only a gap of more than 1 m splits them.
    static func runs(_ cells: ArraySlice<Cell>, size: Double) -> [(first: Int, last: Int)] {
        let places = cells.map { $0.along }.sorted()
        guard var from = places.first, var last = places.first else { return [] }
        var out: [(first: Int, last: Int)] = []
        for k in places {
            if Double(k) * size - Double(last) * size > DetectorSettings.bridgedGap {
                out.append((first: from, last: last))
                from = k
            }
            last = k
        }
        out.append((first: from, last: last))
        return out
    }
}
