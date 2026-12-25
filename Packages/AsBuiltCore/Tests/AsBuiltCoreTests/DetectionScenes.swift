import Foundation
@testable import AsBuiltCore

// Simulated scans with known answers for the element detector, in metres, Z up. Shapes, noise, answers and matching rules
// are those of its Python reference (`synth_scenes.py` and `run_tests.py`, modelled on the first site tests). Only the random
// numbers differ: a seed gives another scan here than there. No drift, no doubled surfaces, little clutter: a simulation
// proves nothing about a real phone.

/// A scan of boxes and round columns. Only the listed faces are seen, points inside another solid are left out, then
/// patches are dropped, noise is added and everything is turned, so that no wall is parallel to the axes of the file.
struct DetectionScene {
    /// Something that really stands in the scene.
    struct Answer {
        /// Nil for the next house, which is no part of the building.
        let kind: BoxElement.Kind?
        var isRound = false
        /// Nil where the reference does not ask for the size. Of a round column, length and thickness are the diameter.
        var length: Double?
        var height: Double?
        var thickness: Double?
        /// Position in the scan.
        var center = Vec3.zero
        /// Direction of the longer side in plan. Nil for a round column.
        var axis: Vec3?

        static func wall(_ length: Double, _ height: Double, thickness: Double? = nil) -> Answer {
            Answer(kind: .wall, length: length, height: height, thickness: thickness)
        }
        static func beam(_ length: Double, width: Double, depth: Double) -> Answer {
            Answer(kind: .beam, length: length, height: depth, thickness: width)
        }
        static func column(_ length: Double, _ thickness: Double, _ height: Double) -> Answer {
            Answer(kind: .column, length: length, height: height, thickness: thickness)
        }
        static func round(_ diameter: Double, _ height: Double) -> Answer {
            Answer(kind: .column, isRound: true, length: diameter, height: height, thickness: diameter)
        }
        static let object = Answer(kind: .object), wideDrop = Answer(kind: .slab), duct = Answer(kind: .duct)
        static let nextHouse = Answer(kind: nil)
    }

    /// An upright box or round column, parallel to the axes of the scene before it is turned.
    struct Solid {
        let low: Vec3, high: Vec3
        /// Scanned faces: x, y, z on the low side and X, Y, Z on the high side. A round column is seen all around.
        let faces: String
        let isRound: Bool
        let answer: Answer?

        static func box(_ x0: Double, _ y0: Double, _ z0: Double, _ x1: Double, _ y1: Double, _ z1: Double,
                        _ faces: String, _ answer: Answer? = nil) -> Solid {
            Solid(low: Vec3(x0, y0, z0), high: Vec3(x1, y1, z1), faces: faces, isRound: false, answer: answer)
        }

        static func round(_ x: Double, _ y: Double, radius r: Double, height: Double) -> Solid {
            Solid(low: Vec3(x - r, y - r, 0), high: Vec3(x + r, y + r, height), faces: "", isRound: true,
                  answer: .round(2 * r, height))
        }

        var center: Vec3 { (low + high) / 2 }
        var size: Vec3 { high - low }

        /// Points on a face that touches another solid are not inside it.
        func contains(_ p: Vec3) -> Bool {
            let m = 0.005
            guard p.z > low.z + m && p.z < high.z - m else { return false }
            if isRound { return hypot(p.x - center.x, p.y - center.y) < size.x / 2 - m }
            guard p.x > low.x + m && p.x < high.x - m else { return false }
            return p.y > low.y + m && p.y < high.y - m
        }

        func sample(_ random: inout SimRandom) -> [Vec3] {
            var out: [Vec3] = []
            if isRound {
                let r = size.x / 2
                for _ in 0..<Int(DetectionScene.density * 2 * .pi * r * size.z) {
                    let t = 2 * Double.pi * random.uniform()
                    out.append(Vec3(center.x + r * cos(t), center.y + r * sin(t), low.z + size.z * random.uniform()))
                }
            }
            for face in faces {
                let isX = face == "x" || face == "X", isY = face == "y" || face == "Y"
                let area = isX ? size.y * size.z : size.x * (isY ? size.z : size.y)
                let side = face.isUppercase ? high : low
                for _ in 0..<max(1, Int(DetectionScene.density * area)) {
                    let u = random.uniform(), v = random.uniform()
                    if isX {
                        out.append(Vec3(side.x, low.y + size.y * u, low.z + size.z * v))
                    } else if isY {
                        out.append(Vec3(low.x + size.x * u, side.y, low.z + size.z * v))
                    } else {
                        out.append(Vec3(low.x + size.x * u, low.y + size.y * v, side.z))
                    }
                }
            }
            return out
        }
    }

    /// Scan quality in the reference's sweep.
    enum Level: String, CaseIterable {
        case clean = "clean (10 mm)", middle = "middle (15 mm, 10 % missing)", hard = "hard (20 mm, 25 % missing)"

        var noise: Double { self == .clean ? 0.010 : self == .middle ? 0.015 : 0.020 }
        var holes: Double { self == .clean ? 0 : self == .middle ? 0.10 : 0.25 }
    }

    /// Points per square metre, about 3 cm apart.
    static let density = 1100.0

    let solids: [Solid]
    let noise: Double
    /// How far everything is turned, in degrees.
    let angle: Double
    private(set) var points: [Vec3]
    private(set) var answers: [Answer]
    /// Where the phone was carried. Only the site has one.
    private(set) var path: [Vec3]

    /// The area limit of the reference: 4 m around the walked path.
    var nearPath: ScanRegion { ScanRegion(path: path, reach: 4) }

    private init(_ solids: [Solid], noise: Double, angle: Double, shift: Vec3, seed: Int, holes: Double, path walk: [Vec3] = []) {
        var random = SimRandom(seed: seed)
        var seen: [Vec3] = []
        for (i, solid) in solids.enumerated() {
            let others = solids.indices.filter { $0 != i }.map { solids[$0] }
            for p in solid.sample(&random) where !others.contains(where: { $0.contains(p) }) { seen.append(p) }
        }
        if holes > 0 { seen = DetectionScene.withPatchesMissing(seen, share: holes, &random) }

        let c = cos(angle * .pi / 180), s = sin(angle * .pi / 180)
        func placed(_ p: Vec3) -> Vec3 { Vec3(c * p.x - s * p.y, s * p.x + c * p.y, p.z) + shift }
        for i in seen.indices {
            let error = Vec3(random.normal(), random.normal(), random.normal())
            seen[i] = placed(seen[i] + error * noise)
        }
        answers = solids.compactMap { solid in
            guard var answer = solid.answer else { return nil }
            answer.center = placed(solid.center)
            if !solid.isRound { answer.axis = solid.size.x >= solid.size.y ? Vec3(c, s, 0) : Vec3(-s, c, 0) }
            return answer
        }
        self.solids = solids
        self.noise = noise
        self.angle = angle
        points = seen
        path = walk.map { placed($0) }
    }

    /// Drops balls of 0.25 to 0.6 m until this share of the points is gone, like patches the phone never looked at.
    private static func withPatchesMissing(_ points: [Vec3], share: Double, _ random: inout SimRandom) -> [Vec3] {
        let wanted = Int(share * Double(points.count))
        var isSeen = [Bool](repeating: true, count: points.count)
        var missing = 0
        while missing < wanted {
            let c = points[Int(random.uniform() * Double(points.count))]
            let r = 0.25 + 0.35 * random.uniform()
            for (i, p) in points.enumerated() where isSeen[i] && (p - c).dot(p - c) <= r * r {
                isSeen[i] = false
                missing += 1
            }
        }
        return zip(points, isSeen).filter { $0.1 }.map { $0.0 }
    }

    // MARK: The scenes

    /// 8 x 6 m office, 3.0 m high: two crossing beams, a square and a round column, a pilaster, a 2.0 m shelf
    /// (not a column), a table and a partition seen from both sides.
    static func office(noise: Double = 0.008, angle: Double = 17, seed: Int = 1, holes: Double = 0) -> DetectionScene {
        let w = 8.0, d = 6.0, h = 3.0
        let room: [Solid] = [
            .box(-1, -1, -0.3, w + 1, d + 1, 0, "Z"),
            .box(-1, -1, h, w + 1, d + 1, h + 0.3, "z"),
            .box(-0.25, 0, 0, 0, d, h, "X", .wall(d, h)),
            .box(w, 0, 0, w + 0.25, d, h, "x", .wall(d, h)),
            .box(0, -0.25, 0, w, 0, h, "Y", .wall(w, h)),
            .box(0, d, 0, w, d + 0.25, h, "y", .wall(w, h))
        ]
        let frame: [Solid] = [
            .box(-0.01, 2.85, h - 0.45, w + 0.01, 3.15, h, "yYz", .beam(w, width: 0.30, depth: 0.45)),
            .box(5.375, -0.01, h - 0.40, 5.625, d + 0.01, h, "xXz", .beam(d, width: 0.25, depth: 0.40)),
            .box(2.3, 2.8, 0, 2.7, 3.2, h - 0.45, "xXyY", .column(0.40, 0.40, h - 0.45)),
            .round(3.8, 1.5, radius: 0.175, height: h),
            .box(1.2, 5.8, 0, 1.5, 6.0, h, "xXy", .column(0.30, 0.20, h))
        ]
        let rest: [Solid] = [
            .box(6.5, 4.0, 0, 6.62, 6.0, h, "xXy", .wall(2.0, h, thickness: 0.12)),
            .box(0.4, 0.3, 0, 2.4, 0.7, 2.0, "xXyYZ", .object),
            .box(3.0, 4.0, 0.72, 4.6, 4.8, 0.75, "zZxXyY", .object)
        ]
        return DetectionScene(room + frame + rest, noise: noise, angle: angle, shift: Vec3(10, -4, 0), seed: seed, holes: holes)
    }

    /// Open concrete frame on site: 2 x 3 columns (0.30 x 0.45) with beams (0.25 x 0.50) under a slab at 3.3 m, one block
    /// wall seen from both sides, and beyond the open side the wall of the next house.
    static func site(noise: Double = 0.012, angle: Double = -28, seed: Int = 2, neighbour: Bool = true,
                     holes: Double = 0) -> DetectionScene {
        let h = 3.3, under = h - 0.5
        let xs = [0.0, 4.0, 8.0], ys = [0.0, 4.5]
        var solids: [Solid] = [.box(-2, -2, -0.3, 14, 11, 0, "Z"), .box(-1, -1, h, 9.5, 5.5, h + 0.2, "z")]
        for x in xs {
            for y in ys {
                solids.append(.box(x - 0.15, y - 0.225, 0, x + 0.15, y + 0.225, under, "xXyY", .column(0.30, 0.45, under)))
            }
        }
        for y in ys {
            solids.append(.box(-0.15, y - 0.125, under, 8.15, y + 0.125, h, "yYz", .beam(8.3, width: 0.25, depth: 0.5)))
        }
        for x in xs {
            solids.append(.box(x - 0.125, -0.225, under, x + 0.125, 4.725, h, "xXz", .beam(4.95, width: 0.25, depth: 0.5)))
        }
        solids.append(.box(1.885, 0.6, 0, 2.115, 3.9, h, "xXyY", .wall(3.3, h, thickness: 0.23)))
        if neighbour { solids.append(.box(-1.5, -2.6, 0, 10.5, -2.3, 6.0, "Y", .nextHouse)) }
        let path = (0..<19).map { Vec3(-0.5 + 0.5 * Double($0), 2.25, 1.4) }
        return DetectionScene(solids, noise: noise, angle: angle, shift: Vec3(3, 7, 0), seed: seed, holes: holes, path: path)
    }

    /// 10 x 7 m café, 3.2 m high: a bulkhead 1.5 m wide (not a beam), a beam, a round column, a counter, shelves, tables,
    /// a menu board, a pendant lamp and a duct near the ceiling.
    static func cafe(noise: Double = 0.009, angle: Double = 8, seed: Int = 3, holes: Double = 0) -> DetectionScene {
        let w = 10.0, d = 7.0, h = 3.2
        let room: [Solid] = [
            .box(-1, -1, -0.3, w + 1, d + 1, 0, "Z"),
            .box(-1, -1, h, w + 1, d + 1, h + 0.3, "z"),
            .box(-0.2, 0, 0, 0, d, h, "X", .wall(d, h)),
            .box(w, 0, 0, w + 0.2, d, h, "x", .wall(d, h)),
            .box(0, -0.2, 0, w, 0, h, "Y", .wall(w, h)),
            .box(0, d, 0, w, d + 0.2, h, "y", .wall(w, h - 0.4)) // ends at the bulkhead
        ]
        let frame: [Solid] = [
            .box(-0.01, 5.5, h - 0.4, w + 0.01, d + 0.01, h, "yz", .wideDrop),
            .box(4.85, -0.01, h - 0.35, 5.15, 5.5, h, "xXz", .beam(5.5, width: 0.30, depth: 0.35)),
            .round(5.0, 3.0, radius: 0.2, height: h - 0.35)
        ]
        let rest: [Solid] = [
            .box(1.0, 4.4, 0, 5.0, 5.0, 1.1, "xXyYZ", .object), // counter
            .box(7.0, 6.6, 0, 9.5, 7.0, 2.2, "xXyZ", .object), // shelves
            .box(7.5, 1.0, 0.72, 8.3, 1.8, 0.75, "zZxXyY", .object),
            .box(2.0, 1.2, 0.72, 2.8, 2.0, 0.75, "zZxXyY", .object),
            .box(9.96, 2.0, 1.4, 10.0, 3.2, 2.2, "x", .object), // menu board
            .box(2.9, 3.4, 2.4, 3.1, 3.6, 2.6, "xXyYzZ", .object), // lamp
            .box(6.0, 1.0, 2.85, 9.8, 1.3, 3.05, "xXyYz", .duct)
        ]
        return DetectionScene(room + frame + rest, noise: noise, angle: angle, shift: .zero, seed: seed, holes: holes)
    }
}

/// What became of one known element, or something that was found although it is not there. Rules and tolerances of the reference.
struct DetectionMatch: CustomStringConvertible {
    enum Verdict: String {
        case good, flagged, wrongSize = "wrong size", missed, extra = "not in the scene"
    }

    /// The part of a found element that is compared. Apart from the detector's own type, so the rules can be tried without it.
    struct Shape {
        var kind: BoxElement.Kind
        var isRound = false
        var center: Vec3
        var axis: Vec3
        var length: Double, height: Double, thickness: Double
        /// A remark says that the top was not scanned.
        var isTopOpen = false

        var normal: Vec3 { Vec3(-axis.y, axis.x, 0) }
    }

    /// Allowed error of a width, depth, thickness or diameter. The noise of iPhone LiDAR is about 1 cm.
    static let sizeTolerance = 0.03
    static let heightTolerance = 0.06
    /// How far from its true place an element may be found. Beams and walls: across their length only, their ends may be cut.
    static let reach = 0.30

    let kind: BoxElement.Kind
    let isRound: Bool
    let verdict: Verdict
    var text = ""

    /// The right size, or too low with a remark that says so.
    var isRight: Bool { verdict == .good || verdict == .flagged }
    var description: String { "\(isRound ? "round " : "")\(kind.rawValue) \(verdict.rawValue)\(text.isEmpty ? "" : ": " + text)" }

    static func compare(_ elements: [ElementDetector.Element], with answers: [DetectionScene.Answer],
                        kinds: [BoxElement.Kind]) -> [DetectionMatch] {
        let shapes = elements.map { e in
            let isTopOpen = e.remarks.contains { if case .topNotSeen = $0 { return true } else { return false } }
            return Shape(kind: e.kind, isRound: e.isRound, center: e.center, axis: e.xAxis, length: e.length, height: e.height,
                         thickness: e.thickness, isTopOpen: isTopOpen)
        }
        return kinds.flatMap { compare(shapes, with: answers, kind: $0) }
    }

    static func compare(_ shapes: [Shape], with answers: [DetectionScene.Answer], kind: BoxElement.Kind) -> [DetectionMatch] {
        let found = shapes.filter { $0.kind == kind }
        var isUsed = [Bool](repeating: false, count: found.count)
        var out: [DetectionMatch] = []
        for answer in answers where answer.kind == kind {
            guard let best = closest(to: answer, in: found, isUsed) else {
                out.append(DetectionMatch(kind: kind, isRound: answer.isRound, verdict: .missed))
                continue
            }
            isUsed[best] = true
            var spans = 1
            if kind == .beam {
                // A beam that meets a deeper one is reported span by span: the pieces in line with it belong to it.
                for (i, piece) in found.enumerated() where !isUsed[i] && abs(abs(piece.axis.dot(found[best].axis)) - 1) <= 0.01 {
                    let d = piece.center - answer.center
                    if abs(d.dot(found[best].normal)) < 0.05 && abs(d.dot(found[best].axis)) < (answer.length ?? 0) / 2 {
                        isUsed[i] = true
                        spans += 1
                    }
                }
            }
            out.append(judge(found[best], answer, kind: kind, spans: spans))
        }
        for (i, shape) in found.enumerated() where !isUsed[i] {
            let sizes = [shape.length, shape.height, shape.thickness].map { String(format: "%.2f", $0) }.joined(separator: " x ")
            let place = String(format: "%.2f, %.2f, %.2f", shape.center.x, shape.center.y, shape.center.z)
            out.append(DetectionMatch(kind: kind, isRound: shape.isRound, verdict: .extra, text: "\(sizes) m at \(place)"))
        }
        return out
    }

    private static func closest(to answer: DetectionScene.Answer, in found: [Shape], _ isUsed: [Bool]) -> Int? {
        var best: Int?
        var bestDistance = Double.infinity
        for (i, shape) in found.enumerated() where !isUsed[i] {
            let d = answer.center - shape.center
            var distance = hypot(d.x, d.y)
            if shape.kind == .wall || shape.kind == .beam {
                if let axis = answer.axis, abs(axis.dot(shape.axis)) < 0.98 { continue }
                if abs(d.dot(shape.axis)) > 0.6 * max(answer.length ?? 1, 1) { continue }
                distance = abs(d.dot(shape.normal))
            }
            if distance < bestDistance {
                bestDistance = distance
                best = i
            }
        }
        return bestDistance <= reach ? best : nil
    }

    private static func judge(_ shape: Shape, _ answer: DetectionScene.Answer, kind: BoxElement.Kind,
                              spans: Int) -> DetectionMatch {
        let length = answer.length ?? 0, thickness = answer.thickness ?? 0
        var errors: [(name: String, value: Double)] = []
        if kind == .column && answer.isRound {
            errors.append(("diameter", shape.length - length))
            if !shape.isRound { errors.append(("shape", .infinity)) }
        } else if kind == .column {
            // It does not matter which side of a column is called its length.
            let straight = abs(shape.length - length) + abs(shape.thickness - thickness)
            let swapped = abs(shape.length - thickness) + abs(shape.thickness - length)
            let isSwapped = straight > swapped
            errors.append(("width", (isSwapped ? shape.thickness : shape.length) - length))
            errors.append(("depth", (isSwapped ? shape.length : shape.thickness) - thickness))
        } else if kind == .beam {
            errors.append(("width", shape.thickness - thickness))
        } else if answer.thickness != nil {
            errors.append(("thickness", shape.thickness - thickness))
        }
        // The height of a beam is its depth, which has to be right to 3 cm like its width.
        errors.append((kind == .beam ? "depth" : "height", shape.height - (answer.height ?? 0)))

        let wrong = errors.filter { !(abs($0.value) <= ($0.name == "height" ? heightTolerance : sizeTolerance)) }
        let isTooLow = wrong.count == 1 && wrong[0].name == "height" && wrong[0].value < 0
        let verdict: Verdict = wrong.isEmpty ? .good : isTooLow && shape.isTopOpen ? .flagged : .wrongSize
        var text: [String] = errors.map { error in
            error.name == "shape" ? "not round" : error.name + String(format: " %+.0f mm", error.value * 1000)
        }
        if spans > 1 { text.append("\(spans) spans") }
        return DetectionMatch(kind: kind, isRound: answer.isRound, verdict: verdict, text: text.joined(separator: ", "))
    }
}
