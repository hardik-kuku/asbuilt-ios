import Foundation

/// A best-fit plane through a patch of scan points.
public struct Plane: Hashable, Codable, Sendable {
    public var centroid: Vec3
    /// Unit normal.
    public var normal: Vec3
    /// RMS distance of the fitted points from the plane (metres) = local scan noise.
    public var rms: Double
    /// Number of points used.
    public var count: Int

    public init(centroid: Vec3, normal: Vec3, rms: Double, count: Int) {
        self.centroid = centroid
        self.normal = normal
        self.rms = rms
        self.count = count
    }

    public func signedDistance(to p: Vec3) -> Double {
        normal.dot(p - centroid)
    }
}

public enum PlaneFitter {
    /// Least-squares plane (PCA): normal = direction of least spread.
    public static func fit(_ points: [Vec3]) -> Plane? {
        guard points.count >= 3 else { return nil }
        let n = Double(points.count)
        var c = Vec3.zero
        for p in points { c = c + p }
        c = c / n
        var xx = 0.0, xy = 0.0, xz = 0.0, yy = 0.0, yz = 0.0, zz = 0.0
        for p in points {
            let d = p - c
            xx += d.x * d.x
            xy += d.x * d.y
            xz += d.x * d.z
            yy += d.y * d.y
            yz += d.y * d.z
            zz += d.z * d.z
        }
        let cov = [[xx / n, xy / n, xz / n],
                   [xy / n, yy / n, yz / n],
                   [xz / n, yz / n, zz / n]]
        let eig = symmetricEigen3(cov)
        // A plane needs real spread in two directions (reject lines and single spots).
        guard eig.values[1] > 1e-10 else { return nil }
        return Plane(centroid: c,
                     normal: eig.vectors[0],
                     rms: max(eig.values[0], 0).squareRoot(),
                     count: points.count)
    }

    /// Fit, drop points farther than 2.5 x RMS (min 3 mm), refit. Removes stray points,
    /// skirting boards and door frames that fall inside the patch.
    public static func robustFit(_ points: [Vec3], iterations: Int = 3, minThreshold: Double = 0.003) -> Plane? {
        guard var plane = fit(points) else { return nil }
        var current = points
        for _ in 0..<iterations {
            let limit = max(2.5 * plane.rms, minThreshold)
            let kept = current.filter { abs(plane.signedDistance(to: $0)) <= limit }
            if kept.count == current.count || kept.count < 10 { break }
            guard let refit = fit(kept) else { break }
            plane = refit
            current = kept
        }
        return plane
    }
}
