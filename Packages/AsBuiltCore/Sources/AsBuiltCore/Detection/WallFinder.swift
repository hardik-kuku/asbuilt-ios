import Foundation

/// Walls: upright surface that is there at every height up to 2 m or more, in long straight runs along the building.
extension Detection {
    /// Finds the walls and returns the cells with upright surface that belong to none of them.
    mutating func findWalls() -> [PlanCell] {
        let cells = standingCells(), size = DetectorSettings.uprightCell
        var isWall = [Bool](repeating: false, count: cells.count)
        var faces: [Element] = []
        for axis in PlanAxis.allCases {
            let rows = CellRows(cells, along: axis) { !isWall[$0] }
            let enough = Double(Int(DetectorSettings.shortestWall / size)) * 0.6
            // The fullest rows first; equally full ones in their own order.
            let order = (0..<rows.count).filter { Double(rows.size(of: $0)) >= enough }
                .sorted { rows.size(of: $0) != rows.size(of: $1) ? rows.size(of: $0) > rows.size(of: $1) : $0 < $1 }
            for k in order {
                let band = rows.cells(from: k - 1, to: k + 1)
                for run in CellRows.runs(band, size: size) {
                    let from = Double(run.first) * size, last = Double(run.last) * size
                    if last - from + size < DetectorSettings.shortestWall { continue }
                    let new = band.filter { $0.along >= run.first && $0.along <= run.last && !isWall[$0.index] }
                    if Double(new.count) < 0.5 * (last - from) / size { continue }
                    for c in new { isWall[c.index] = true }
                    let across = (from: Double(rows.first + k - 1) * size - 0.02, to: Double(rows.first + k + 2) * size + 0.02)
                    let side = BuildingScan.Surface.side(of: axis)
                    let points = scan.numbers(axis, along: (from, last + size), across: across) { scan.surfaces[$0].contains(side) }
                    if points.count < 20 { continue }
                    if let face = wallFace(points, along: axis, from: from, last: last) {
                        use(points)
                        faces.append(face)
                    } else {
                        for c in new { isWall[c.index] = false }
                    }
                }
            }
        }
        walls = Detection.paired(faces)
        return cells.indices.filter { !isWall[$0] }.map { cells[$0] }
    }

    /// Plan cells with upright surface in at least half of the height slices between 0.3 m above the floor and the ceiling
    /// or the lowest beam, sorted by place.
    private func standingCells() -> [PlanCell] {
        let bottom = floor + 0.3, slice = DetectorSettings.slice
        var top = ceiling.map { $0 - 0.15 } ?? floor + 2.4
        for b in beams { top = min(top, b.bottom - 0.1) }
        let slices = max(1, Int((top - bottom) / slice))
        top = bottom + Double(slices) * slice
        var index = KeyIndex(), seen = KeyIndex()
        var cells: [PlanCell] = [], counts: [Int] = []
        for (p, surface) in zip(scan.points, scan.surfaces) where surface.contains(.upright) && p.z > bottom && p.z < top {
            let cell = PlanCell(p, size: DetectorSettings.uprightCell)
            let k = index.insert(cell.key), height = Int64((p.z - bottom) / slice)
            if k == cells.count {
                cells.append(cell)
                counts.append(0)
            }
            let known = seen.count
            if seen.insert(PointHash.key(Int64(k), height, 0)) == known { counts[k] += 1 }
        }
        let least = DetectorSettings.sliceShare * Double(slices)
        return cells.indices.filter { Double(counts[$0]) >= least }.map { cells[$0] }
            .sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
    }

    /// One scanned face of a wall. Nil when it ends well below the ceiling: furniture or a low partition.
    /// `last`: start of its last cell.
    private func wallFace(_ numbers: [Int], along axis: PlanAxis, from: Double, last: Double) -> Element? {
        let points = scan.points, to = last + DetectorSettings.uprightCell
        var places = Percentiles(numbers.map { axis.across(points[$0]) }), heights = Percentiles(numbers.map { points[$0].z })
        let middle = axis.point(along: (from + to) / 2, across: places.median(), z: 0)
        var top = heights.percentile(99.5)
        let lowest = (beams.map { $0.bottom } + [ceiling ?? .infinity]).min() ?? .infinity
        if lowest < .infinity && top < lowest - 0.25 { return nil }

        // Corners under a ceiling are not flat, so a face that comes close enough reaches the ceiling or the beam above it.
        var remarks: [ElementDetector.Remark] = [.thicknessNotSeen]
        let above = beams.filter { b in
            let d = b.distance(to: middle)
            return b.axis == axis && d.across <= b.thickness / 2 + 0.1 && d.along < b.length / 2
        }.map { $0.bottom }.min()
        if let above, top > above - 0.25, top < above + 0.1 {
            top = above
        } else if let ceiling, top > ceiling - 0.25 {
            top = ceiling
        } else if let ceiling, top > ceiling - 1 {
            remarks.append(.topNotSeen(top - floor))
        }
        // Counted like the reference: the last cell may reach one step further than the others.
        let steps = SeenSteps.number(in: last - from)
        var seen = SeenSteps(from: from, steps: steps + 1)
        for i in numbers { seen.mark(axis.along(points[i])) }
        var wall = Element(kind: .wall, isRound: false, center: Vec3(middle.x, middle.y, (floor + top) / 2), xAxis: axis.direction,
                           length: to - from, height: top - floor, thickness: 0, facesSeen: nil, seenShare: nil,
                           pointCount: numbers.count, remarks: remarks)
        wall.setSeenShare(Double(seen.count) / Double(steps))
        return wall
    }

    /// Two parallel faces 6 to 50 cm apart become one wall with a measured thickness.
    private static func paired(_ faces: [Element]) -> [Element] {
        var out: [Element] = []
        var isPaired = [Bool](repeating: false, count: faces.count)
        for i in faces.indices where !isPaired[i] {
            var wall = faces[i]
            for j in faces.indices.dropFirst(i + 1) where !isPaired[j] && faces[j].axis == wall.axis {
                let other = faces[j], d = wall.distance(to: other.center)
                guard d.across >= 0.06, d.across <= 0.5, d.along < 0.5 * min(wall.length, other.length) else { continue }
                wall.center = Vec3((wall.center.x + other.center.x) / 2, (wall.center.y + other.center.y) / 2, wall.center.z)
                wall.thickness = d.across
                wall.length = max(wall.length, other.length)
                wall.remarks.removeAll { $0 == .thicknessNotSeen }
                isPaired[j] = true
                break
            }
            out.append(wall)
        }
        return out
    }
}
