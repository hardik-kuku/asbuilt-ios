import Foundation

/// Columns: what stands from floor to ceiling after the walls are taken out, 12 cm to 1.2 m across.
extension Detection {
    /// `cells`: plan cells with upright surface that belong to no wall, sorted by place.
    mutating func findColumns(_ cells: [PlanCell]) {
        for group in Detection.groups(cells) where group.count >= 6 {
            guard let column = column(at: group) else { continue }
            columns.append(column)
        }
    }

    /// Cells that are at most five apart stand together.
    private static func groups(_ cells: [PlanCell]) -> [[PlanCell]] {
        var index = KeyIndex(capacity: cells.count)
        for c in cells { _ = index.insert(c.key) }
        var isDone = [Bool](repeating: false, count: cells.count)
        var out: [[PlanCell]] = []
        for i in cells.indices where !isDone[i] {
            isDone[i] = true
            var group = [cells[i]]
            var next = 0
            while next < group.count {
                let c = group[next]
                next += 1
                for x in (c.x - 5)...(c.x + 5) {
                    for y in (c.y - 5)...(c.y + 5) {
                        let k = index.find(PlanCell(x, y).key)
                        if k < 0 || isDone[k] { continue }
                        isDone[k] = true
                        group.append(cells[k])
                    }
                }
            }
            out.append(group)
        }
        return out
    }

    private mutating func column(at cells: [PlanCell]) -> Element? {
        let size = DetectorSettings.uprightCell, limits = DetectorSettings.columnWidth
        let xs = cells.map { $0.x }, ys = cells.map { $0.y }
        guard let firstX = xs.min(), let lastX = xs.max(), let firstY = ys.min(), let lastY = ys.max() else { return nil }
        let x = (from: Double(firstX) * size, to: Double(lastX + 1) * size)
        let y = (from: Double(firstY) * size, to: Double(lastY + 1) * size)
        let least = limits.lowerBound - 0.04, most = limits.upperBound + 0.08
        guard x.to - x.from >= least, x.to - x.from <= most, y.to - y.from >= least, y.to - y.from <= most else { return nil }

        // Up to the ceiling, or to the beam above it.
        var top = ceiling ?? .infinity
        let spot = Vec3((x.from + x.to) / 2, (y.from + y.to) / 2, 0)
        for b in beams {
            let d = b.distance(to: spot)
            if d.along <= b.length / 2 + 0.6 && d.across <= b.thickness / 2 + 0.3 { top = min(top, b.bottom) }
        }
        let numbers = scan.numbers(.x, along: (x.from - 0.10, x.to + 0.10), across: (y.from - 0.10, y.to + 0.10)) { i in
            let z = scan.points[i].z
            return scan.surfaces[i].contains(.upright) && z > floor + 0.05 && z < top - 0.03
        }
        guard numbers.count >= 30 else { return nil }
        let points = numbers.map { scan.points[$0] }
        var heights = Percentiles(points.map { $0.z })
        let highest = heights.percentile(99.5)
        var remarks: [ElementDetector.Remark] = []
        if top == .infinity {
            top = highest
            remarks.append(.heightFromHighestPoint)
        } else if highest < top - 0.2 {
            // Furniture stops low. A column whose top was not scanned stays, with a remark.
            if highest < top - 0.6 || highest < floor + 2.1 { return nil }
            remarks.append(.topNotSeen(highest - floor))
        }

        let circle = CircleFit(points)
        let facesX = FacePair(numbers.filter { scan.surfaces[$0].contains(.facesX) }.map { scan.points[$0].x })
        let facesY = FacePair(numbers.filter { scan.surfaces[$0].contains(.facesY) }.map { scan.points[$0].y })
        let sidesX = Detection.sides(facesX, points.map { $0.x }), sidesY = Detection.sides(facesY, points.map { $0.y })
        var squares = 0.0
        for p in points {
            let dx = min(abs(p.x - sidesX.low), abs(p.x - sidesX.high)), dy = min(abs(p.y - sidesY.low), abs(p.y - sidesY.high))
            let d = min(dx, dy)
            squares += d * d
        }
        let boxError = (squares / Double(points.count)).squareRoot()
        let middle = Vec3((sidesX.low + sidesX.high) / 2, (sidesY.low + sidesY.high) / 2, 0)
        for w in walls where w.thickness > 0 {
            let d = w.distance(to: middle)
            // The end of a wall seen from both sides: its end face and two short pieces of its sides.
            if d.across < w.thickness / 2 + 0.05 && abs(d.along - w.length / 2) < 0.25 { return nil }
        }

        var column = Element(kind: .column, isRound: false, center: Vec3(middle.x, middle.y, (floor + top) / 2), xAxis: Vec3(1, 0, 0),
                             length: sidesX.high - sidesX.low, height: top - floor, thickness: sidesY.high - sidesY.low,
                             facesSeen: nil, seenShare: nil, pointCount: points.count, remarks: remarks)
        if let circle, circle.error < boxError * 0.75, circle.error < 0.03, circle.arc > 150,
           circle.radius >= limits.lowerBound / 2, circle.radius <= limits.upperBound / 2 {
            column.isRound = true
            column.center = Vec3(circle.x, circle.y, column.center.z)
            column.length = 2 * circle.radius
            column.thickness = 2 * circle.radius
        } else {
            guard facesX.seen > 0, facesY.seen > 0 else { return nil } // one flat piece: part of a wall or a panel
            let seen = facesX.seen + facesY.seen
            column.facesSeen = seen
            if seen < 4 { column.remarks.append(.facesSeen(seen)) }
            let isAttached = walls.contains { w in
                let d = w.distance(to: middle), half = (w.axis == .x ? column.thickness : column.length) / 2
                return d.along <= w.length / 2 + 0.1 && d.across - half < 0.06
            }
            if isAttached { column.remarks.append(.attachedToWall) }
        }
        guard column.length <= limits.upperBound, column.thickness <= limits.upperBound else { return nil }
        use(numbers)
        return column
    }

    /// Both outer sides of a column. Unless both faces were seen, they come from the spread of all its points.
    private static func sides(_ faces: FacePair, _ places: [Double]) -> (low: Double, high: Double) {
        if let low = faces.low, let high = faces.high { return (low, high) }
        var spread = Percentiles(places)
        return (spread.percentile(2), spread.percentile(98))
    }
}
