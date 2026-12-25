import Foundation

/// World-space record of which surfaces have been observed, and how well.
///
/// Space is divided into cubic cells (default 10 cm). A cell exists only once a depth
/// sample has landed in it, so unobserved space is *unknown*, never counted as missing or
/// complete. Each cell records how many frames saw it, from how many distinct viewing
/// directions, and the closest observation distance. The thresholds are software settings
/// to be validated in the field; they are not an accuracy statement.
///
/// Not thread-safe: use from one serial queue.
public final class SurfaceCoverage {
    public struct Settings: Sendable {
        public var cellSize = 0.10
        /// Frames needed before a cell can be anything but weak.
        public var minFrames = 3
        /// A second view counts as a new direction when it differs from the first by this angle.
        public var minAngleDegrees = 25.0
        /// An observation closer than this counts as within good range (metres).
        public var goodRange = 2.5
        public init() {}
    }

    public enum Status: Int, Codable, Sendable, Comparable {
        /// Seen in too few frames: may be noise or a glancing view.
        case weak
        /// Seen enough, but from one direction only or only from far away.
        case limited
        /// Several frames, several directions, within range.
        case good

        public static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Reason: String, Codable, Sendable {
        case fewObservations, oneDirection, tooFar
    }

    public struct Cell: Codable, Sendable, Equatable {
        public let center: Vec3
        public let status: Status
        public let frames: Int
        /// 1, or 2 when views at least `minAngleDegrees` apart exist.
        public let directions: Int
        public let closest: Double
    }

    public struct Summary: Codable, Sendable, Equatable {
        public var good = 0, limited = 0, weak = 0
        /// Observed cells (not a room total: unobserved space is unknown).
        public var observed: Int { good + limited + weak }
    }

    public struct Target: Codable, Sendable, Equatable {
        public let center: Vec3
        public let status: Status
        public let reason: Reason
        /// Weak/limited cells in the cluster around the target.
        public let clusterSize: Int
    }

    private struct Record {
        var frames: UInt32 = 0
        var firstX: Float = 0, firstY: Float = 0, firstZ: Float = 0
        var hasFirst = false
        var diverse = false
        var closest: Float = .infinity
        var lastFrame: UInt32 = .max
    }

    public let settings: Settings
    private var cells: [Int64: Record] = [:]
    private var frame: UInt32 = 0

    private let minCos: Double

    public init(settings: Settings = Settings()) {
        self.settings = settings
        minCos = cos(settings.minAngleDegrees * Double.pi / 180)
    }

    public var count: Int { cells.count }

    /// Adds one depth frame: `camera` position and world-space surface points (any subsample).
    public func addFrame(camera: Vec3, points: [Vec3]) {
        frame &+= 1
        for p in points where p.x.isFinite && p.y.isFinite && p.z.isFinite {
            let k = PointHash.key(p, cell: settings.cellSize)
            var r = cells[k] ?? Record()
            let ray = p - camera
            let d = ray.length
            guard d > 0 else { continue }
            if r.lastFrame != frame {
                // One viewing direction per cell per frame, from the first point that hit it.
                r.frames &+= 1
                r.lastFrame = frame
                let u = ray / d
                if !r.hasFirst {
                    r.firstX = Float(u.x); r.firstY = Float(u.y); r.firstZ = Float(u.z)
                    r.hasFirst = true
                } else if !r.diverse,
                          u.dot(Vec3(Double(r.firstX), Double(r.firstY), Double(r.firstZ))) <= minCos {
                    r.diverse = true
                }
            }
            r.closest = min(r.closest, Float(d))
            cells[k] = r
        }
    }

    private func status(_ r: Record) -> (Status, Reason?) {
        if Int(r.frames) < settings.minFrames { return (.weak, .fewObservations) }
        if !r.diverse { return (.limited, .oneDirection) }
        if Double(r.closest) > settings.goodRange { return (.limited, .tooFar) }
        return (.good, nil)
    }

    private func center(_ k: Int64) -> Vec3 {
        let mask: Int64 = (1 << 21) - 1, bias: Int64 = 1 << 20
        let ix = ((k >> 42) & mask) - bias, iy = ((k >> 21) & mask) - bias, iz = (k & mask) - bias
        let s = settings.cellSize
        return Vec3((Double(ix) + 0.5) * s, (Double(iy) + 0.5) * s, (Double(iz) + 0.5) * s)
    }

    public func summary() -> Summary {
        var s = Summary()
        for r in cells.values {
            switch status(r).0 {
            case .good: s.good += 1
            case .limited: s.limited += 1
            case .weak: s.weak += 1
            }
        }
        return s
    }

    /// Observed cells, at most `limit` (evenly thinned) for drawing.
    public func snapshot(limit: Int = 6000) -> [Cell] {
        let step = max(1, cells.count / max(1, limit))
        var out: [Cell] = []
        out.reserveCapacity(min(cells.count, limit + 1))
        for (i, (k, r)) in cells.enumerated() where i % step == 0 {
            out.append(Cell(center: center(k), status: status(r).0, frames: Int(r.frames),
                            directions: r.diverse ? 2 : 1, closest: Double(r.closest)))
        }
        return out
    }

    /// The nearest weak or limited surface within `maxDistance` of the camera that belongs to a
    /// cluster of at least `minCluster` such cells (isolated cells are usually noise).
    public func nextTarget(camera: Vec3, maxDistance: Double = 4, minCluster: Int = 4) -> Target? {
        var best: (Int64, Double, Status, Reason, Int)?
        for (k, r) in cells {
            let (st, reason) = status(r)
            guard st != .good, let reason else { continue }
            let c = center(k)
            let d = (c - camera).length
            guard d <= maxDistance, d < (best?.1 ?? .infinity) else { continue }
            let cluster = weakNeighbours(of: k)
            guard cluster >= minCluster else { continue }
            best = (k, d, st, reason, cluster)
        }
        guard let b = best else { return nil }
        return Target(center: center(b.0), status: b.2, reason: b.3, clusterSize: b.4)
    }

    private func weakNeighbours(of k: Int64) -> Int {
        let mask: Int64 = (1 << 21) - 1
        let ix = (k >> 42) & mask, iy = (k >> 21) & mask, iz = k & mask
        var n = 0
        for dx: Int64 in -1...1 {
            for dy: Int64 in -1...1 {
                for dz: Int64 in -1...1 {
                    let key = (((ix + dx) & mask) << 42) | (((iy + dy) & mask) << 21) | ((iz + dz) & mask)
                    if let r = cells[key], status(r).0 != .good { n += 1 }
                }
            }
        }
        return n
    }
}

/// Turns a coverage target into one plain instruction relative to the camera.
public enum CoverageGuide {
    /// `forward`, `right`, `up`: camera axes in world space (unit vectors).
    public static func instruction(for target: SurfaceCoverage.Target, camera: Vec3,
                                   forward: Vec3, right: Vec3, up: Vec3) -> String {
        let v = target.center - camera
        let distance = v.length
        guard distance > 0 else { return "Hold steady" }
        let x = v.dot(right), y = v.dot(up), z = v.dot(forward)
        let horizontal = atan2(x, z) * 180 / Double.pi
        let vertical = atan2(y, (x * x + z * z).squareRoot()) * 180 / Double.pi
        let what: String
        switch target.reason {
        case .fewObservations: what = "sweep slowly over it"
        case .oneDirection: what = "step sideways and view it from another angle"
        case .tooFar: what = String(format: "move closer (it is %.1f m away)", distance)
        }
        if abs(horizontal) > 120 { return "Weak area behind you: turn around and \(what)" }
        if abs(horizontal) <= 20 && abs(vertical) <= 20 { return "Weak area ahead: \(what)" }
        if abs(vertical) > abs(horizontal) {
            return vertical > 0 ? "Weak area above: tilt up and \(what)" : "Weak area below: tilt down and \(what)"
        }
        return horizontal > 0 ? "Weak area to your right: turn right and \(what)"
                              : "Weak area to your left: turn left and \(what)"
    }
}
