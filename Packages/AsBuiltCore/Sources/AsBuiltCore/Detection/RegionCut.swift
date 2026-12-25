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

    /// Share of an element's length that lies inside, 0...1.
    public func share(of e: BoxElement) -> Double {
        guard e.isValid else { return 0 }
        let steps = 20
        let inside = (0..<steps).filter { contains(e.axisStart + e.axis * (e.length * (Double($0) + 0.5) / Double(steps))) }
        return Double(inside.count) / Double(steps)
    }
}

extension BoxElement {
    /// Elements that lie at least half inside. One that crosses the edge keeps its measured size and says so.
    public static func inside(_ elements: [BoxElement], _ region: ScanRegion?) -> [BoxElement] {
        guard let region, !region.isUnlimited else { return elements }
        return elements.compactMap { e in
            let share = region.share(of: e)
            guard share >= 0.5 else { return nil }
            var out = e
            if share < 1 { out.confidence = [e.confidence, "goes on beyond the scan area"].compactMap { $0 }.joined(separator: "; ") }
            return out
        }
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
