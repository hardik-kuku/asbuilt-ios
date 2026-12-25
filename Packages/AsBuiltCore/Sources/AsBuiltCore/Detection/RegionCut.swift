import Foundation

/// Applies a scan area to what goes into files. The scan itself is never changed. The region is Z up; clouds and meshes
/// are in the capture frame, Y up.
extension PointCloud {
    public func inside(_ region: ScanRegion?) -> PointCloud {
        guard let region, !region.isUnlimited else { return self }
        var out = PointCloud()
        for i in 0..<count where region.contains(point(i).zUp) {
            out.positions.append(contentsOf: positions[(3 * i)..<(3 * i + 3)])
            out.colors.append(contentsOf: colors[(3 * i)..<(3 * i + 3)])
        }
        return out
    }
}

extension ScanRegion {
    /// Straight cuts that together make the region, as a point and the direction that leads out of it (Y up).
    /// Nil when the region is not that simple: an outline with inward corners, or a distance from the walked path.
    fileprivate var cuts: [(point: Vec3, out: Vec3)]? {
        guard path.isEmpty || reach == nil else { return nil }
        var list: [(point: Vec3, out: Vec3)] = []
        if outline.count >= 3 {
            let sign = PlanPolygon.signedArea(outline) >= 0 ? 1.0 : -1.0
            for i in outline.indices {
                let a = outline[i], b = outline[(i + 1) % outline.count], c = outline[(i + 2) % outline.count]
                let turn = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
                guard turn * sign >= -1e-9 else { return nil }
                list.append((point: Vec3(a.x, a.y, 0).yUp, out: (Vec3(b.y - a.y, a.x - b.x, 0) * sign).normalized.yUp))
            }
        }
        if let lowest { list.append((point: Vec3(0, lowest, 0), out: Vec3(0, -1, 0))) }
        if let highest { list.append((point: Vec3(0, highest, 0), out: Vec3(0, 1, 0))) }
        return list
    }

    /// Share of an element that lies inside, 0...1, and whether it belongs to the region: at least half of it lies inside,
    /// or it covers at least half of the region in each of its own directions. A floor or a long wall that goes on into the
    /// next room is therefore kept, the end of a neighbour's wall is not.
    fileprivate func part(of e: BoxElement) -> (share: Double, belongs: Bool) {
        guard e.isValid else { return (0, false) }
        let sizes: [Double] = [e.length, max(0, e.thickness), e.height], ways: [Vec3] = [e.axis, e.planNormal.normalized, e.up]
        // The middle of every cell of a grid through the element, cells of about 25 cm.
        let steps: [Int] = sizes.map { (size: Double) -> Int in
            let cells: Double = min(20, (size / 0.25).rounded(.up))
            return max(1, Int(cells))
        }
        func middle(_ k: Int, _ i: Int) -> Double {
            let share: Double = (Double(i) + 0.5) / Double(steps[k])
            return sizes[k] * (share - 0.5)
        }
        func place(_ at: [Double]) -> Vec3 {
            let a: Vec3 = ways[0] * at[0], b: Vec3 = ways[1] * at[1], c: Vec3 = ways[2] * at[2]
            return e.center + a + b + c
        }
        var found: [[Double]] = []
        for i in 0..<steps[0] {
            for j in 0..<steps[1] {
                for k in 0..<steps[2] {
                    let at: [Double] = [middle(0, i), middle(1, j), middle(2, k)]
                    if contains(place(at)) { found.append(at) }
                }
            }
        }
        guard !found.isEmpty else { return (0, false) }
        let share = Double(found.count) / Double(steps[0] * steps[1] * steps[2])
        if share >= 0.5 { return (share, true) }
        // Seen from the middle of the part inside: how far does the region go on, and how much of that is the element?
        var mean: [Double] = [0, 0, 0]
        for at in found { for k in 0..<3 { mean[k] += at[k] / Double(found.count) } }
        func distance(_ at: [Double]) -> Double {
            var sum = 0.0
            for k in 0..<3 {
                let d: Double = at[k] - mean[k]
                sum += d * d
            }
            return sum
        }
        guard let from = found.min(by: { distance($0) < distance($1) }) else { return (share, false) }
        let start: Vec3 = place(from)
        let belongs = (0..<3).allSatisfy { (k: Int) -> Bool in
            let size: Double = sizes[k]
            guard size > 0 else { return true }
            let ahead: Double = way(from: start, ways[k], atMost: size), back: Double = way(from: start, ways[k] * -1, atMost: size)
            let front: Double = min(ahead, size / 2 - from[k]), rear: Double = min(back, size / 2 + from[k])
            return front + rear >= 0.5 * min(size, ahead + back) - 1e-6
        }
        return (share, belongs)
    }

    /// How far one can go from a point inside before leaving the region.
    private func way(from p: Vec3, _ direction: Vec3, atMost limit: Double) -> Double {
        let step = limit / 40
        guard let out = (1...40).first(where: { (n: Int) -> Bool in !contains(p + direction * (step * Double(n))) }) else { return limit }
        var inside = step * Double(out - 1), outside = step * Double(out)
        for _ in 0..<12 {
            let m = (inside + outside) / 2
            if contains(p + direction * m) { inside = m } else { outside = m }
        }
        return inside
    }
}

extension BoxElement {
    /// Elements that belong to the region, see `ScanRegion.part(of:)`. One that goes on beyond it keeps its measured size
    /// and says so.
    public static func inside(_ elements: [BoxElement], _ region: ScanRegion?) -> [BoxElement] {
        guard let region, !region.isUnlimited else { return elements }
        return elements.compactMap { e in
            let part = region.part(of: e)
            guard part.belongs else { return nil }
            var out = e
            if part.share < 1 { out.confidence = [e.confidence, "goes on beyond the scan area"].compactMap { $0 }.joined(separator: "; ") }
            return out
        }
    }

    /// Elements that `inside` leaves out although a part of them lies in the region. A person has to know about them.
    public static func crossing(_ elements: [BoxElement], _ region: ScanRegion?) -> [BoxElement] {
        guard let region, !region.isUnlimited else { return [] }
        return elements.filter { let part = region.part(of: $0); return part.share > 0 && !part.belongs }
    }
}

extension Mesh {
    /// The part inside the region. Triangles that cross a straight edge are cut there; at any other region whole triangles
    /// are kept or left out by their middle.
    public func inside(_ region: ScanRegion?) -> Mesh {
        guard let region, !region.isUnlimited else { return self }
        let cuts = region.cuts
        let hasClasses = faceClasses.count == triangleCount
        var out = Mesh()
        var kept = [Int32](repeating: -1, count: vertexCount)
        func add(_ p: Vec3) -> UInt32 {
            out.positions += [Float(p.x), Float(p.y), Float(p.z)]
            return UInt32(out.vertexCount - 1)
        }
        func old(_ v: Int) -> UInt32 {
            if kept[v] < 0 { kept[v] = Int32(add(vertex(v))) }
            return UInt32(kept[v])
        }
        for t in 0..<triangleCount {
            guard let (a, b, c) = triangle(t) else { continue }
            let corners = [vertex(a), vertex(b), vertex(c)]
            var shape = corners, isCut = false
            if let cuts {
                for cut in cuts {
                    let d = shape.map { ($0 - cut.point).dot(cut.out) }
                    if d.allSatisfy({ $0 <= 0 }) { continue }
                    isCut = true
                    var next: [Vec3] = []
                    for i in shape.indices {
                        let j = (i + 1) % shape.count
                        if d[i] <= 0 { next.append(shape[i]) }
                        if (d[i] < 0 && d[j] > 0) || (d[i] > 0 && d[j] < 0) { next.append(shape[i] + (shape[j] - shape[i]) * (d[i] / (d[i] - d[j]))) }
                    }
                    shape = next
                    if shape.count < 3 { break }
                }
            } else if !region.contains(((corners[0] + corners[1] + corners[2]) / 3).zUp) { continue }
            guard shape.count >= 3 else { continue }
            let numbers = isCut ? shape.map(add) : [old(a), old(b), old(c)]
            for k in 1..<(numbers.count - 1) {
                out.indices += [numbers[0], numbers[k], numbers[k + 1]]
                if hasClasses { out.faceClasses.append(faceClasses[t]) }
            }
        }
        return out
    }
}
