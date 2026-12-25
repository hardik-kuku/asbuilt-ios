import Foundation

/// Beams and wide ceiling drops: level surface between 1.8 m above the floor and the ceiling, in long strips along the
/// building, with side faces that go up from it to the ceiling.
extension Detection {
    /// A strip of level surface that may be an underside.
    private struct Strip {
        /// Start of the first and of the last cell along it.
        var from: Double, last: Double
        /// Its borders across.
        var low: Double, high: Double
    }

    mutating func findBeams() {
        let points = scan.points
        let undersides = points.indices.filter { isUnderside($0) }
        for level in HeightLevels.peaks(undersides.map { points[$0].z }) {
            var index = KeyIndex(), cells: [PlanCell] = []
            for i in undersides where abs(points[i].z - level) < 0.02 {
                let cell = PlanCell(points[i], size: DetectorSettings.undersideCell)
                if index.insert(cell.key) == cells.count { cells.append(cell) }
            }
            // Where beams cross, the crossing belongs to both. Only long runs count, and those keep them apart.
            for axis in PlanAxis.allCases {
                for strip in Detection.strips(CellRows(cells, along: axis)) {
                    if let beam = beam(over: strip, along: axis, near: level) { beams.append(beam) }
                }
            }
        }
    }

    private func isUnderside(_ i: Int) -> Bool {
        let z = scan.points[i].z
        return scan.surfaces[i].contains(.level) && z > floor + DetectorSettings.lowestUnderside && z < (ceiling ?? .infinity) - 0.04
    }

    /// Rows of cells with a long run, together with the rows next to them that have at least half of it.
    private static func strips(_ rows: CellRows) -> [Strip] {
        let size = DetectorSettings.undersideCell, shortest = DetectorSettings.shortestBeam
        let lengths = (0..<rows.count).map { Double(rows.longestRun($0)) * size }
        var out: [Strip] = []
        var k = 0
        while k < lengths.count {
            guard lengths[k] >= shortest else {
                k += 1
                continue
            }
            var last = k
            while last + 1 < lengths.count && lengths[last + 1] >= shortest * 0.5 { last += 1 }
            let low = Double(rows.first + k) * size, high = Double(rows.first + last + 1) * size
            for run in CellRows.runs(rows.cells(from: k, to: last), size: size) {
                let from = Double(run.first) * size, to = Double(run.last) * size
                if to - from + size >= shortest { out.append(Strip(from: from, last: to, low: low, high: high)) }
            }
            k = last + 1
        }
        return out
    }

    private mutating func beam(over s: Strip, along axis: PlanAxis, near level: Double) -> Element? {
        let points = scan.points, surfaces = scan.surfaces
        let end = s.last + DetectorSettings.undersideCell
        let close = scan.numbers(axis, along: (s.from - 0.02, end + 0.02), across: (s.low - 0.02, s.high + 0.02)) { isUnderside($0) }
        func isWithin(_ i: Int) -> Bool {
            let a = axis.along(points[i]), b = axis.across(points[i])
            return abs(points[i].z - level) < 0.08 && a >= s.from && a <= end && b >= s.low && b <= s.high
        }
        let strict = close.filter { abs(points[$0].z - level) < 0.02 }
        guard strict.count >= 20 else { return nil }
        // Two undersides 5 cm apart blur together in a noisy scan: take the usual height over the whole strip.
        let wide = close.filter(isWithin)
        let bottom: Double
        if wide.count >= 20 {
            var heights = Percentiles(wide.map { points[$0].z })
            bottom = heights.median()
        } else {
            bottom = strict.reduce(0.0) { $0 + points[$1].z } / Double(strict.count)
        }
        let strip = close.filter { abs(points[$0].z - level) < 0.02 || (isWithin($0) && abs(points[$0].z - bottom) < 0.05) }

        let middle = axis.point(along: (s.from + s.last) / 2, across: (s.low + s.high) / 2, z: bottom)
        let isKnown = beams.contains { b in
            let d = b.distance(to: middle)
            return b.axis == axis && d.across < 0.12 && abs(b.bottom - bottom) < 0.04 && d.along < b.length / 2
        }
        if isKnown { return nil } // seen again from the neighbouring height level

        var places = Percentiles(strip.map { axis.along(points[$0]) })
        let from = places.percentile(1), to = places.percentile(99)
        let face = BuildingScan.Surface.side(of: axis), roof = ceiling ?? .infinity
        let beside = scan.numbers(axis, along: (from, to), across: (s.low - 0.15, s.high + 0.15)) { _ in true }
        let sides = beside.filter { surfaces[$0].contains(face) && points[$0].z > bottom + 0.03 && points[$0].z < roof - 0.02 }
        guard sides.count >= 15 else { return nil } // nothing rises from it: the top of furniture

        // A beam has a face that rises from an edge with nothing coming down below it; a shelf against a wall has the wall
        // above and below its edge. Measured in steps along the length, so that columns below do not count as a wall.
        var isBeam = false, meetsCeiling = ceiling == nil
        let none = SeenSteps(from: from, steps: SeenSteps.number(in: to - from))
        for edge in [s.low, s.high] {
            var rising = none, below = none, top = none
            for i in beside where abs(axis.across(points[i]) - edge) < 0.12 {
                let z = points[i].z, a = axis.along(points[i])
                if surfaces[i].contains(face) {
                    if z > bottom + 0.03 && z < roof - 0.02 { rising.mark(a) }
                    if z > floor + 0.3 && z < bottom - 0.05 { below.mark(a) }
                }
                if z > roof - 0.12 && z < roof - 0.03 { top.mark(a) } // any point: corners are not flat
            }
            if rising.share >= 0.3 && below.share < 0.5 { isBeam = true }
            if top.share >= 0.3 { meetsCeiling = true }
        }
        guard isBeam, meetsCeiling else { return nil } // stops short of the ceiling: a duct or box that hangs below it

        let top: Double
        if let ceiling {
            top = ceiling
        } else {
            var heights = Percentiles(sides.map { points[$0].z })
            top = heights.percentile(99)
        }
        var remarks: [ElementDetector.Remark] = []
        let faces = FacePair(sides.map { axis.across(points[$0]) })
        var low: Double, high: Double
        if let first = faces.low, let second = faces.high {
            low = first
            high = second
        } else {
            var across = Percentiles(strip.map { axis.across(points[$0]) })
            low = across.percentile(2)
            high = across.percentile(98)
            if let only = faces.low { // it bounds the side it is on
                if abs(only - low) < abs(only - high) { low = only } else { high = only }
            }
            remarks.append(.oneSideSeen)
        }
        let width = high - low, limits = DetectorSettings.beamWidth
        guard width >= limits.lowerBound else { return nil }
        if width > limits.upperBound { remarks.append(.wideDrop) }

        var seen = none
        for i in strip { seen.mark(axis.along(points[i])) }
        use(strip)
        use(sides)
        let center = axis.point(along: (from + to) / 2, across: (low + high) / 2, z: (bottom + top) / 2)
        var beam = Element(kind: width > limits.upperBound ? .slab : .beam, isRound: false, center: center, xAxis: axis.direction,
                           length: to - from, height: top - bottom, thickness: width, facesSeen: faces.seen, seenShare: nil,
                           pointCount: strip.count + sides.count, remarks: remarks)
        beam.setSeenShare(seen.share)
        return beam
    }
}
