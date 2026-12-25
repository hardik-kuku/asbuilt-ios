import Foundation

/// A 3D vector in metres. All analysis maths is done in Double precision.
public struct Vec3: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static let zero = Vec3(0, 0, 0)

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }

    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }

    public func cross(_ b: Vec3) -> Vec3 {
        Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x)
    }

    public var length: Double { (x * x + y * y + z * z).squareRoot() }

    public var normalized: Vec3 {
        let l = length
        return l > 0 ? self / l : self
    }

    /// ARKit / glTF / OBJ frame (Y up) -> CAD, BIM and survey frame (Z up).
    public var zUp: Vec3 { Vec3(x, -z, y) }

    /// Z up -> Y up (inverse of `zUp`).
    public var yUp: Vec3 { Vec3(x, z, -y) }
}

/// Angle between two directions in degrees (0...180).
public func angleDegrees(_ a: Vec3, _ b: Vec3) -> Double {
    let la = a.length, lb = b.length
    guard la > 0, lb > 0 else { return 0 }
    let c = max(-1, min(1, a.dot(b) / (la * lb)))
    return acos(c) * 180 / Double.pi
}

/// Eigen-decomposition of a symmetric 3x3 matrix (classical Jacobi rotations).
/// Returns eigenvalues in ascending order with their unit eigenvectors.
public func symmetricEigen3(_ input: [[Double]]) -> (values: [Double], vectors: [Vec3]) {
    var a = input
    var v: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
    for _ in 0..<64 {
        var p = 0, q = 1
        var largest = abs(a[0][1])
        if abs(a[0][2]) > largest { largest = abs(a[0][2]); p = 0; q = 2 }
        if abs(a[1][2]) > largest { largest = abs(a[1][2]); p = 1; q = 2 }
        let scale = abs(a[0][0]) + abs(a[1][1]) + abs(a[2][2])
        if largest == 0 || largest <= 1e-15 * scale { break }

        let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
        let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
        let c = 1 / (t * t + 1).squareRoot()
        let s = t * c

        for k in 0..<3 {
            let akp = a[k][p], akq = a[k][q]
            a[k][p] = c * akp - s * akq
            a[k][q] = s * akp + c * akq
        }
        for k in 0..<3 {
            let apk = a[p][k], aqk = a[q][k]
            a[p][k] = c * apk - s * aqk
            a[q][k] = s * apk + c * aqk
        }
        for k in 0..<3 {
            let vkp = v[k][p], vkq = v[k][q]
            v[k][p] = c * vkp - s * vkq
            v[k][q] = s * vkp + c * vkq
        }
    }
    let order = [0, 1, 2].sorted { a[$0][$0] < a[$1][$1] }
    let values = order.map { a[$0][$0] }
    let vectors = order.map { Vec3(v[0][$0], v[1][$0], v[2][$0]).normalized }
    return (values, vectors)
}
