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
    /// - Parameters:
    ///   - angularTolerance: radians of the cone around the ray that counts as a hit.
    ///   - depthWindow: hits within this depth behind the first hit are averaged.
    ///   - minSupport: a hit must have this many points close behind it (filters stray points).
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
            var hits: [(t: Double, i: Int)] = []
            cloud.positions.withUnsafeBufferPointer { p in
                let n = p.count / 3
                for i in 0..<n {
                    let wx = Double(p[3 * i]) - origin.x
                    let wy = Double(p[3 * i + 1]) - origin.y
                    let wz = Double(p[3 * i + 2]) - origin.z
                    let t = wx * d.x + wy * d.y + wz * d.z
                    if t <= 0 { continue }
                    let perp2 = wx * wx + wy * wy + wz * wz - t * t
                    let tol = max(minTolerance, t * angularTolerance) * widen
                    if perp2 <= tol * tol, isVisible?(p[3 * i], p[3 * i + 1], p[3 * i + 2]) ?? true {
                        hits.append((t, i))
                    }
                }
            }
            if hits.isEmpty { continue }
            hits.sort { $0.t < $1.t }
            for k in hits.indices {
                let t0 = hits[k].t
                var j = k
                var sum = Vec3.zero
                var n = 0
                while j < hits.count && hits[j].t <= t0 + depthWindow {
                    sum = sum + cloud.point(hits[j].i)
                    n += 1
                    j += 1
                }
                if n >= minSupport {
                    return sum / Double(n)
                }
            }
        }
        return nil
    }
}
