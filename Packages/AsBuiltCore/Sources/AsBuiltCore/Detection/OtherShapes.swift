import Foundation

/// Everything that was not recognised, in separate pieces: nothing is thrown away.
extension Detection {
    mutating func keepOthers() {
        for e in beams + walls + columns { useSurroundings(of: e) }
        let points = scan.points, low = floor + 0.03, high = (ceiling ?? .infinity) - 0.03
        let left = points.indices.filter { !isUsed[$0] && points[$0].z > low && points[$0].z < high }
        guard !left.isEmpty else { return }

        // 10 cm cubes that touch, also at a corner, belong to one piece.
        var index = KeyIndex(), keys: [Int64] = []
        var cubeOf = [Int32](repeating: 0, count: left.count)
        for (n, i) in left.enumerated() {
            let key = PointHash.key(points[i], cell: 0.1), k = index.insert(key)
            if k == keys.count { keys.append(key) }
            cubeOf[n] = Int32(k)
        }
        var neighbours: [Int64] = []
        let middle = PointHash.key(0, 0, 0)
        for x: Int64 in -1...1 {
            for y: Int64 in -1...1 {
                for z: Int64 in -1...1 { neighbours.append(PointHash.key(x, y, z) - middle) }
            }
        }
        var pieceOf = [Int32](repeating: -1, count: keys.count)
        var firstKeys: [Int64] = []
        for start in keys.indices where pieceOf[start] < 0 {
            let piece = Int32(firstKeys.count)
            var first = keys[start]
            pieceOf[start] = piece
            var open = [start]
            while let k = open.popLast() {
                first = min(first, keys[k])
                for step in neighbours {
                    let next = index.find(keys[k] + step)
                    if next < 0 || pieceOf[next] >= 0 { continue }
                    pieceOf[next] = piece
                    open.append(next)
                }
            }
            firstKeys.append(first)
        }
        let table = CellTable(count: left.count) { Int64(pieceOf[Int(cubeOf[$0])]) }
        // Sorted by place, so that the same scan always gives the same list.
        for piece in firstKeys.indices.sorted(by: { firstKeys[$0] < firstKeys[$1] }) {
            let range = table.range(Int64(piece))
            if range.count >= 60 { others.append(shape(range.map { left[Int(table.order[$0])] })) }
        }
    }

    /// Takes everything within 5 cm of an element out of the search.
    private mutating func useSurroundings(of e: Element) {
        let axis = e.axis, a = axis.along(e.center), b = axis.across(e.center)
        let half = (along: e.length / 2 + 0.05, across: max(e.thickness, 0.02) / 2 + 0.05)
        use(scan.numbers(axis, along: (a - half.along, a + half.along), across: (b - half.across, b + half.across)) { i in
            abs(scan.points[i].z - e.center.z) <= e.height / 2 + 0.05
        })
    }

    private func shape(_ numbers: [Int]) -> Element {
        func spread(_ place: (Vec3) -> Double) -> (low: Double, high: Double) {
            var values = Percentiles(numbers.map { place(scan.points[$0]) })
            return (values.percentile(1), values.percentile(99))
        }
        let x = spread { $0.x }, y = spread { $0.y }, z = spread { $0.z }
        let isAlongX = x.high - x.low >= y.high - y.low
        let length = max(x.high - x.low, y.high - y.low), width = min(x.high - x.low, y.high - y.low), height = z.high - z.low
        let isRun = z.low > floor + 2 && length >= 4 * max(width, height) && max(width, height) <= 0.6
        return Element(kind: isRun ? .duct : .object, isRound: false,
                       center: Vec3((x.low + x.high) / 2, (y.low + y.high) / 2, (z.low + z.high) / 2),
                       xAxis: (isAlongX ? PlanAxis.x : PlanAxis.y).direction, length: length, height: height, thickness: width,
                       facesSeen: nil, seenShare: nil, pointCount: numbers.count, remarks: [isRun ? .overheadRun : .notRecognised])
    }
}
