import Foundation
import XCTest
@testable import AsBuiltCore

/// A tap must return the surface the user sees, from close up and from far away.
final class PointPickerTests: XCTestCase {
    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func next(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
    }

    /// Two parallel surfaces seen from the origin along -z: the first at `near`, the second behind it.
    private func scene(near: Double, behind: Double, step: Double, tilt: Double, missing: Double, noise: Double, strays: Int,
                       _ r: inout Random) -> (cloud: PointCloud, point: (Vec3) -> Double, direction: Vec3) {
        var cloud = PointCloud()
        let u = Vec3(cos(tilt), 0, sin(tilt)), v = Vec3(0, 1, 0), normal = Vec3(-sin(tilt), 0, cos(tilt))
        let shift = Vec3(r.next(0, step), r.next(0, step), 0)
        let half = Int(0.35 / step)
        for (layer, z) in [near, near + behind].enumerated() {
            for a in -half...half {
                for b in -half...half where r.next() >= missing {
                    let jitter = step * 0.2
                    let along: Vec3 = u * (Double(a) * step + shift.x + r.next(-jitter, jitter))
                    let up: Vec3 = v * (Double(b) * step + shift.y + r.next(-jitter, jitter))
                    let p: Vec3 = along + up + normal * r.next(-noise, noise) + Vec3(0, 0, -z)
                    cloud.append(p, r: UInt8(layer), g: 0, b: 0)
                }
            }
        }
        for _ in 0..<strays { cloud.append(Vec3(r.next(-0.1, 0.1), r.next(-0.1, 0.1), -r.next(0.15, 0.6) * near), r: 9, g: 0, b: 0) }
        let direction = Vec3(r.next(-0.03, 0.03), r.next(-0.03, 0.03), -1).normalized
        // Signed distance from the first surface.
        return (cloud, { (p: Vec3) -> Double in normal.dot(p - Vec3(0, 0, -near)) }, direction)
    }

    func testTapNeverGoesThroughTheFirstSurface() throws {
        var r = Random(state: 20261226)
        var wrong: [String] = [], worst = 0.0, count = 0
        for near in [0.3, 0.6, 1.0, 1.5, 2.2, 4.0, 8.0, 13.0] {
            for step in [0.005, 0.01, 0.02, 0.04] {
                for tilt in [0.0, 30, 60] {
                    for missing in [0.0, 0.2] {
                        for behind in [0.1, 0.8] {
                            for _ in 0..<2 {
                                let noise = min(step, 0.01) * 0.3
                                let s = scene(near: near, behind: behind / cos(tilt * .pi / 180), step: step, tilt: tilt * .pi / 180,
                                              missing: missing, noise: noise, strays: 2, &r)
                                count += 1
                                let name = "near \(near) step \(step) tilt \(tilt) missing \(missing) behind \(behind)"
                                guard let p = PointPicker.pick(in: s.cloud, origin: .zero, direction: s.direction) else { wrong.append(name + ": nothing"); continue }
                                let error = abs(s.point(p))
                                if error > max(0.006, step / 2) { wrong.append(name + ": \(error)") } else { worst = max(worst, error) }
                            }
                        }
                    }
                }
            }
        }
        print("taps \(count), wrong \(wrong.count), largest error of the others \(worst)")
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) of \(count): " + wrong.prefix(60).joined(separator: " | "))
    }

    func testTapBesideAnEdgeSeesTheWallBehind() throws {
        var cloud = PointCloud()
        for a in 0...80 {
            for b in -40...40 {
                if a <= 40 { cloud.append(Vec3(Double(a - 40) * 0.01, Double(b) * 0.01, -0.8), r: 0, g: 0, b: 0) }
                cloud.append(Vec3(Double(a - 40) * 0.01, Double(b) * 0.01, -2), r: 0, g: 0, b: 0)
            }
        }
        for (x, z) in [(-0.05, -0.8), (-0.004, -0.8), (0.03, -2.0), (0.1, -2.0)] {
            let to = Vec3(x, 0.003, -0.8)
            let p = try XCTUnwrap(PointPicker.pick(in: cloud, origin: .zero, direction: to))
            XCTAssertEqual(p.z, z, accuracy: 0.002, "tap at x \(x)")
        }
    }

    func testTapNearASurfaceStillFindsIt() throws {
        var cloud = PointCloud()
        for a in 0...40 { for b in 0...40 { cloud.append(Vec3(Double(a) * 0.01, Double(b) * 0.01, -2), r: 0, g: 0, b: 0) } }
        let p = try XCTUnwrap(PointPicker.pick(in: cloud, origin: .zero, direction: Vec3(-0.02, 0.2, -2)))
        XCTAssertEqual(p.z, -2, accuracy: 0.002)
        XCTAssertNil(PointPicker.pick(in: cloud, origin: .zero, direction: Vec3(-1, 0.2, -2)))
        XCTAssertNil(PointPicker.pick(in: PointCloud(), origin: .zero, direction: Vec3(0, 0, -1)))
    }
}
