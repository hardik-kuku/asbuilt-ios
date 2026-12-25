import Foundation

/// Coloured point cloud. Positions are metres in the capture frame (ARKit: Y up).
/// Stored flat (xyzxyz..., rgbrgb...) so millions of points stay compact.
public struct PointCloud: Sendable {
    public var positions: [Float]
    public var colors: [UInt8]

    public init(positions: [Float] = [], colors: [UInt8] = []) {
        self.positions = positions
        if colors.count == positions.count {
            self.colors = colors
        } else {
            self.colors = [UInt8](repeating: 200, count: positions.count)
        }
    }

    public var count: Int { positions.count / 3 }
    public var isEmpty: Bool { positions.count < 3 }

    @inline(__always)
    public func point(_ i: Int) -> Vec3 {
        Vec3(Double(positions[3 * i]), Double(positions[3 * i + 1]), Double(positions[3 * i + 2]))
    }

    public mutating func append(_ p: Vec3, r: UInt8, g: UInt8, b: UInt8) {
        positions.append(Float(p.x))
        positions.append(Float(p.y))
        positions.append(Float(p.z))
        colors.append(r)
        colors.append(g)
        colors.append(b)
    }

    public func bounds() -> (min: Vec3, max: Vec3)? {
        guard !isEmpty else { return nil }
        var lo = point(0)
        var hi = lo
        for i in 1..<count {
            let p = point(i)
            lo = Vec3(Swift.min(lo.x, p.x), Swift.min(lo.y, p.y), Swift.min(lo.z, p.z))
            hi = Vec3(Swift.max(hi.x, p.x), Swift.max(hi.y, p.y), Swift.max(hi.z, p.z))
        }
        return (lo, hi)
    }

    /// Evenly thinned copy with at most `maxPoints` points (for display).
    public func subsampled(maxPoints: Int) -> PointCloud {
        guard maxPoints > 0, count > maxPoints else { return self }
        var out = PointCloud()
        out.positions.reserveCapacity(maxPoints * 3)
        out.colors.reserveCapacity(maxPoints * 3)
        let step = Double(count) / Double(maxPoints)
        var f = 0.0
        while true {
            let k = Int(f)
            if k >= count { break }
            out.positions.append(positions[3 * k])
            out.positions.append(positions[3 * k + 1])
            out.positions.append(positions[3 * k + 2])
            out.colors.append(colors[3 * k])
            out.colors.append(colors[3 * k + 1])
            out.colors.append(colors[3 * k + 2])
            f += step
        }
        return out
    }

    /// All points within `radius` of `center` (thinned to `limit`).
    public func neighbors(of center: Vec3, radius: Double, limit: Int = 5000) -> [Vec3] {
        let r2 = radius * radius
        let cx = center.x, cy = center.y, cz = center.z
        var out: [Vec3] = []
        positions.withUnsafeBufferPointer { p in
            let n = p.count / 3
            for i in 0..<n {
                let x = Double(p[3 * i]), y = Double(p[3 * i + 1]), z = Double(p[3 * i + 2])
                let dx = x - cx, dy = y - cy, dz = z - cz
                if dx * dx + dy * dy + dz * dz <= r2 {
                    out.append(Vec3(x, y, z))
                }
            }
        }
        guard out.count > limit, limit > 0 else { return out }
        let step = Double(out.count) / Double(limit)
        var thinned: [Vec3] = []
        thinned.reserveCapacity(limit)
        var f = 0.0
        while Int(f) < out.count {
            thinned.append(out[Int(f)])
            f += step
        }
        return thinned
    }

    /// Mean of the points within `radius` of `center`, or nil when there are none.
    public func localCentroid(of center: Vec3, radius: Double) -> Vec3? {
        let pts = neighbors(of: center, radius: radius)
        guard !pts.isEmpty else { return nil }
        var sum = Vec3.zero
        for p in pts { sum = sum + p }
        return sum / Double(pts.count)
    }
}

/// Picks the first surface hit by a viewing ray (from a tap on the 3D view).
public enum PointPicker {
    /// The ray counts as a hit when it passes a point closer than the points of that surface lie apart. A fixed width would let
    /// it slip between the points of a near surface and return the wall behind it.
    /// - Parameters:
    ///   - angularTolerance: radians of the cone around the ray that always counts as a hit.
    ///   - depthWindow: points within this depth of the hit belong to the same surface.
    ///   - minSupport: a hit must have this many points close to it (filters stray points).
    ///   - isVisible: points for which this returns false (hidden layers, above a section cut) are ignored.
    public static func pick(in cloud: PointCloud,
                            origin: Vec3,
                            direction: Vec3,
                            angularTolerance: Double = 0.005,
                            minTolerance: Double = 0.003,
                            depthWindow: Double = 0.03,
                            minSupport: Int = 3,
                            isVisible: ((Float, Float, Float) -> Bool)? = nil) -> Vec3? {
        let d = direction.normalized
        guard d.length > 0.5 else { return nil }
        for widen in [1.0, 3.0, 8.0] {
            var hits = tube(cloud, origin, d, minRadius: tubeRadius, angle: 2 * widen * angularTolerance, isVisible)
            guard hits.count >= minSupport else { continue }
            var typical = typicalSpacing(hits)
            if typical > tubeRadius / 4 { // a coarse scan: look wider, so that the neighbours are inside
                hits = tube(cloud, origin, d, minRadius: 2.5 * tubeRadius, angle: 2 * widen * angularTolerance, isVisible)
                typical = typicalSpacing(hits)
            }
            for k in hits.indices {
                let hit = hits[k]
                let sure: Double = max(minTolerance, hit.t * angularTolerance) * widen
                guard hit.off <= max(sure, 2.5 * typical * widen) else { continue }
                let gap = spacing(at: k, hits)
                // A point far from all others is a stray, not a surface.
                guard gap <= max(2 * typical, 2 * minTolerance), hit.off <= max(sure, 0.9 * gap * widen) else { continue }
                let p = surface(at: k, hits, origin, d, radius: max(2.5 * gap, sure), link: max(1.6 * min(gap, typical), minTolerance), depth: depthWindow,
                                minSupport: minSupport)
                if let p { return p }
            }
        }
        return nil
    }

    /// Wide enough to see the neighbours of a point in a usual scan.
    private static let tubeRadius = 0.06
    private static let mostHits = 3000

    private struct Hit {
        var t: Double
        /// Distance from the ray.
        var off: Double
        var p: Vec3
    }

    /// The points around the ray, nearest to the viewer first.
    private static func tube(_ cloud: PointCloud, _ origin: Vec3, _ d: Vec3, minRadius: Double, angle: Double,
                             _ isVisible: ((Float, Float, Float) -> Bool)?) -> [Hit] {
        var hits: [Hit] = []
        cloud.positions.withUnsafeBufferPointer { p in
            for i in 0..<(p.count / 3) {
                let wx = Double(p[3 * i]) - origin.x
                let wy = Double(p[3 * i + 1]) - origin.y
                let wz = Double(p[3 * i + 2]) - origin.z
                let t = wx * d.x + wy * d.y + wz * d.z
                if t <= 0 { continue }
                let off2 = wx * wx + wy * wy + wz * wz - t * t
                let radius = max(minRadius, t * angle)
                if off2 <= radius * radius, isVisible?(p[3 * i], p[3 * i + 1], p[3 * i + 2]) ?? true {
                    hits.append(Hit(t: t, off: max(off2, 0).squareRoot(), p: cloud.point(i)))
                }
            }
        }
        if hits.count > mostHits { // a very dense scan: the points next to the ray are enough
            hits.sort { $0.off < $1.off }
            hits.removeLast(hits.count - mostHits)
        }
        hits.sort { $0.t < $1.t }
        return hits
    }

    private static func typicalSpacing(_ hits: [Hit]) -> Double {
        var sample: [Double] = []
        for k in stride(from: 0, to: hits.count, by: max(1, hits.count / 60)) { sample.append(spacing(at: k, hits)) }
        sample.sort()
        return sample[sample.count / 2]
    }

    /// Distance to the fourth nearest point: the grid step inside a surface.
    private static func spacing(at k: Int, _ hits: [Hit]) -> Double {
        var near = (Double.infinity, Double.infinity, Double.infinity, Double.infinity)
        let p = hits[k].p, t = hits[k].t
        func look(_ j: Int) {
            let v = hits[j].p - p
            let q: Double = v.dot(v)
            if q < near.0 { near = (q, near.0, near.1, near.2) }
            else if q < near.1 { near = (near.0, q, near.1, near.2) }
            else if q < near.2 { near = (near.0, near.1, q, near.2) }
            else if q < near.3 { near.3 = q }
        }
        // The hits are sorted by depth: stop when the depth alone is too far.
        var j = k - 1
        while j >= 0, (t - hits[j].t) * (t - hits[j].t) < near.3 { look(j); j -= 1 }
        j = k + 1
        while j < hits.count, (hits[j].t - t) * (hits[j].t - t) < near.3 { look(j); j += 1 }
        return near.3.squareRoot()
    }

    /// Where the ray meets the surface around a hit. Only points joined to the hit by short steps count, so that another
    /// surface close behind is not mixed in.
    private static func surface(at k: Int, _ hits: [Hit], _ origin: Vec3, _ d: Vec3, radius: Double, link: Double, depth: Double,
                                minSupport: Int) -> Vec3? {
        let hit = hits[k]
        var open: [Hit] = [hit], rest: [Hit] = []
        for (j, h) in hits.enumerated() where j != k && h.off <= radius && abs(h.t - hit.t) <= max(depth, 4 * radius) { rest.append(h) }
        var patch: [Vec3] = [], nearest = hit, close = Vec3.zero, n = 0
        while let h = open.popLast() {
            patch.append(h.p)
            if h.off < nearest.off { nearest = h }
            var left: [Hit] = []
            for other in rest {
                if (other.p - h.p).length <= link { open.append(other) } else { left.append(other) }
            }
            rest = left
        }
        guard patch.count >= minSupport else { return nil }
        if patch.count >= 6, let plane = PlaneFitter.robustFit(patch) {
            let slope: Double = plane.normal.dot(d)
            if abs(slope) > 0.15, plane.count * 2 > patch.count {
                let t: Double = plane.normal.dot(plane.centroid - origin) / slope
                // Next to an edge the plane can run on beyond its points: stay at the point then.
                if abs(t - nearest.t) <= radius / abs(slope), nearest.off <= radius / 2 { return origin + d * t }
            }
        }
        for p in patch where (p - nearest.p).length <= radius / 2 { close = close + p; n += 1 }
        return n > 0 ? close / Double(n) : nearest.p
    }
}
