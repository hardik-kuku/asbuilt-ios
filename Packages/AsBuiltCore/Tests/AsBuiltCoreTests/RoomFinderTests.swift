import Foundation
import XCTest
@testable import AsBuiltCore

final class RoomFinderTests: XCTestCase {
    /// Walls around an outline (counter-clockwise, the faces of the room), thickness outside, ends moved a little.
    private func walls(_ outline: [(Double, Double)], thickness: Double = 0.1, assumed: Bool = true, height: Double = 2.8, turn: Double = 0,
                       jitter: Double = 0, seed: UInt64 = 1) -> [BoxElement] {
        var r = SplitMix64(seed: seed)
        func t(_ p: (Double, Double)) -> Vec3 { Vec3(p.0 * cos(turn) - p.1 * sin(turn), p.0 * sin(turn) + p.1 * cos(turn), 0) }
        var out = outline.indices.map { (i: Int) -> BoxElement in
            var a = t(outline[i]), b = t(outline[(i + 1) % outline.count])
            let u = (b - a).normalized
            a = a + u * (jitter * (2 * r.nextUnit() - 1))
            b = b + u * (jitter * (2 * r.nextUnit() - 1))
            let outward = Vec3(u.y, -u.x, 0), flip = r.nextUnit() < 0.5
            let c = (a + b) / 2 + outward * (thickness / 2)
            let axis = flip ? -u : u
            return BoxElement(kind: .wall, name: "W\(i)", center: Vec3(c.x, c.y, height / 2), xAxis: axis, length: (b - a).length, height: height,
                              thickness: thickness, confidence: assumed ? "Wall thickness assumed (0.1 m)" : nil, scannedSide: flip ? -1 : 1)
        }
        for i in stride(from: out.count - 1, to: 0, by: -1) { out.swapAt(i, Int(r.nextUnit() * Double(i))) }
        return out
    }

    private func check(_ e: [BoxElement], _ areas: [Double], _ accuracy: Double = 1e-6, _ line: UInt = #line) {
        let got = RoomFinder.rooms(in: e).map(\.area)
        XCTAssertEqual(got.count, areas.count, "\(got)", line: line)
        for (a, b) in zip(got, areas.sorted(by: >)) { XCTAssertEqual(a, b, accuracy: accuracy, line: line) }
    }

    func testRectangleLAndU() {
        let l: [(Double, Double)] = [(0, 0), (6, 0), (6, 2), (4, 2), (4, 4), (0, 4)]
        let u: [(Double, Double)] = [(0, 0), (6, 0), (6, 5), (4, 5), (4, 2), (2, 2), (2, 5), (0, 5)]
        for (k, turn) in [0.0, 0.3, 1.1, 2.6].enumerated() {
            check(walls([(0, 0), (5, 0), (5, 4), (0, 4)], turn: turn, seed: UInt64(k)), [20])
            check(walls(l, turn: turn, jitter: 0.1, seed: UInt64(k)), [20])
            check(walls(u, turn: turn, jitter: 0.1, seed: UInt64(k)), [24])
        }
        let room = RoomFinder.rooms(in: walls([(0, 0), (5, 0), (5, 4), (0, 4)]))[0]
        XCTAssertEqual(room.perimeter, 18, accuracy: 1e-6)
        XCTAssertEqual(room.height ?? 0, 2.8, accuracy: 1e-9)
        XCTAssertEqual(room.name, "Room 1")
    }

    /// The scanned face was measured. The assumed thickness behind it must not change the area.
    func testAreaDoesNotDependOnTheAssumedThickness() {
        for t in [0.05, 0.1, 0.2, 0.4] { check(walls([(0, 0), (5, 0), (5, 4), (0, 4)], thickness: t), [20]) }
    }

    func testPartitionMakesTwoRoomsAndAnOpenEndNone() {
        let outer = walls([(0, 0), (8, 0), (8, 4), (0, 4)])
        func partition(_ y0: Double, _ y1: Double) -> BoxElement {
            BoxElement(kind: .wall, name: "P", center: Vec3(3.06, (y0 + y1) / 2, 1.4), xAxis: Vec3(0, 1, 0), length: y1 - y0, height: 2.8, thickness: 0.12)
        }
        check(outer + [partition(0.02, 3.95)], [12, 4.88 * 4])
        check(outer + [partition(0, 2.5)], [32])
        check(outer + [partition(1, 2.5)], [32])
    }

    func testMissingOrOpenSideGivesNoRoom() {
        let w = walls([(0, 0), (5, 0), (5, 4), (0, 4)])
        for i in w.indices { check(w.enumerated().filter { $0.offset != i }.map(\.element), []) }
        var gap = w
        gap[0].length -= 1.6 // 0.8 m open at both ends
        check(gap, [])
        var out = w
        out[1].review = .leftOut
        check(out, [])
    }

    func testWallInTwoPiecesAndUnevenTops() {
        var w = walls([(0, 0), (5, 0), (5, 4), (0, 4)], turn: 0.4, seed: 5)
        let e = w.removeFirst()
        var a = e, b = e
        a.length = e.length / 2 - 0.1
        b.length = e.length / 2 - 0.1
        a.center = e.center - e.xAxis * (e.length / 4 + 0.05)
        b.center = e.center + e.xAxis * (e.length / 4 + 0.05)
        check(w + [a, b], [20], 1e-6)
        w.append(e)
        w[0].height += 0.4
        XCTAssertNil(RoomFinder.rooms(in: w).first?.ceiling, "no single ceiling height")
    }

    /// Random plans: a rectangle cut into cells by full partitions, turned, with loose wall ends.
    func testRandomPlans() {
        for seed in 0..<150 {
            var r = SplitMix64(seed: UInt64(1000 + seed))
            let w = 4 + 8 * r.nextUnit(), d = 3 + 5 * r.nextUnit(), turn = 6 * r.nextUnit(), t = 0.08 + 0.2 * r.nextUnit()
            var e = walls([(0, 0), (w, 0), (w, d), (0, d)], thickness: t, turn: turn, jitter: 0.1, seed: UInt64(seed))
            let cut = 1.2 + (w - 2.6) * r.nextUnit(), pt = 0.1
            func turned(_ x: Double, _ y: Double) -> Vec3 { Vec3(x * cos(turn) - y * sin(turn), x * sin(turn) + y * cos(turn), 1.4) }
            e.append(BoxElement(kind: .wall, name: "P", center: turned(cut, d / 2), xAxis: Vec3(-sin(turn), cos(turn), 0), length: d - 0.2 * r.nextUnit(),
                                height: 2.8, thickness: pt))
            check(e, [(cut - pt / 2) * d, (w - cut - pt / 2) * d], 1e-6)
        }
    }

    func testStrangeInputDoesNotCrash() {
        XCTAssertTrue(RoomFinder.rooms(in: []).isEmpty)
        var w = walls([(0, 0), (5, 0), (5, 4), (0, 4)])
        w[0].center.x = .nan
        XCTAssertTrue(RoomFinder.rooms(in: w).isEmpty)
        let same = walls([(0, 0), (5, 0), (5, 4), (0, 4)], seed: 3)
        check(same + same, [20])
        var r = SplitMix64(seed: 9)
        let chaos = (0..<300).map { (k: Int) -> BoxElement in
            let a = 6.3 * r.nextUnit()
            return BoxElement(kind: .wall, name: "\(k)", center: Vec3(30 * r.nextUnit(), 30 * r.nextUnit(), 1), xAxis: Vec3(cos(a), sin(a), 0),
                              length: 10 * r.nextUnit(), height: 2, thickness: 0.1)
        }
        _ = RoomFinder.rooms(in: chaos)
    }
}
