import Foundation

public enum MeasureMethod: String, Codable, Sendable {
    /// Two parallel surfaces (wall to wall, floor to ceiling): what a laser meter measures.
    case planeToPlane = "plane-to-plane"
    /// A point to a surface.
    case pointToPlane = "point-to-plane"
    /// Two points (corners, door jambs, edges).
    case pointToPoint = "point-to-point"
}

/// A tapped location in the scan plus the plane fitted around it.
public struct PickResult: Hashable, Codable, Sendable {
    public var point: Vec3
    public var plane: Plane?
    /// Scan points found around the pick.
    public var support: Int

    public init(point: Vec3, plane: Plane?, support: Int) {
        self.point = point
        self.plane = plane
        self.support = support
    }
}

public struct ScanDistance: Hashable, Codable, Sendable {
    public var value: Double
    public var method: MeasureMethod
    /// Angle between the two fitted planes (plane-to-plane only).
    public var angleDeg: Double?

    public init(value: Double, method: MeasureMethod, angleDeg: Double? = nil) {
        self.value = value
        self.method = method
        self.angleDeg = angleDeg
    }
}

/// Measures distances in a scan the same way they are measured on site,
/// so they can be compared with the digital laser meter.
public enum Measurer {
    /// Default patch radius for building scans (metres).
    public static let buildingPatchRadius = 0.075
    /// Patch radius for small objects / products (metres).
    public static let objectPatchRadius = 0.01

    public static let maxParallelAngleDeg = 10.0
    public static let minPlanePoints = 25
    public static let maxPlaneRMS = 0.015

    public static func pick(at point: Vec3, in cloud: PointCloud, radius: Double) -> PickResult {
        let patch = cloud.neighbors(of: point, radius: radius)
        let plane = PlaneFitter.robustFit(patch)
        return PickResult(point: point, plane: plane, support: patch.count)
    }

    public static func isUsable(_ plane: Plane?) -> Bool {
        guard let plane else { return false }
        return plane.count >= minPlanePoints && plane.rms <= maxPlaneRMS
    }

    /// Distance between two picks. With `allowPlanes` the planes around the picks are
    /// used when they are good and parallel (like a laser meter held square to a wall).
    public static func distance(_ a: PickResult, _ b: PickResult, allowPlanes: Bool = true) -> ScanDistance {
        let aOK = allowPlanes && isUsable(a.plane)
        let bOK = allowPlanes && isUsable(b.plane)
        if aOK, bOK, let pa = a.plane, let pb = b.plane {
            let angle = angleDegrees(pa.normal, pb.normal)
            let parallelAngle = min(angle, 180 - angle)
            if parallelAngle <= maxParallelAngleDeg {
                let d1 = abs(pa.signedDistance(to: pb.centroid))
                let d2 = abs(pb.signedDistance(to: pa.centroid))
                return ScanDistance(value: (d1 + d2) / 2, method: .planeToPlane, angleDeg: parallelAngle)
            }
            return ScanDistance(value: (b.point - a.point).length, method: .pointToPoint)
        }
        if bOK, !aOK, let pb = b.plane {
            return ScanDistance(value: abs(pb.signedDistance(to: a.point)), method: .pointToPlane)
        }
        if aOK, !bOK, let pa = a.plane {
            return ScanDistance(value: abs(pa.signedDistance(to: b.point)), method: .pointToPlane)
        }
        return ScanDistance(value: (b.point - a.point).length, method: .pointToPoint)
    }

    /// Repeats a measurement on another cloud (e.g. one single scan pass) at the same
    /// locations with the same method. Returns nil when that cloud has no data there.
    public static func remeasure(_ a: Vec3, _ b: Vec3, in cloud: PointCloud,
                                 method: MeasureMethod, radius: Double) -> Double? {
        switch method {
        case .pointToPoint:
            let r = max(0.005, radius / 4)
            guard let ca = cloud.localCentroid(of: a, radius: r),
                  let cb = cloud.localCentroid(of: b, radius: r) else { return nil }
            return (cb - ca).length
        case .planeToPlane, .pointToPlane:
            let pa = pick(at: a, in: cloud, radius: radius)
            let pb = pick(at: b, in: cloud, radius: radius)
            let d = distance(pa, pb, allowPlanes: true)
            guard d.method == method else { return nil }
            return d.value
        }
    }
}
