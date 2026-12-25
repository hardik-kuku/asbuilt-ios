import Foundation
@testable import AsBuiltCore

/// One simulated scan of one or more passes.
struct SimCase {
    struct Pass {
        let scene: SimScene
        let walk: [SimPose]
        let drift: ((Double) -> SimDrift)?

        init(_ scene: SimScene, _ walk: [SimPose], _ drift: ((Double) -> SimDrift)? = nil) {
            self.scene = scene
            self.walk = walk
            self.drift = drift
        }
    }

    let name: String
    /// Centre of the drift's turn.
    let pivot: Vec3
    /// Solid whose share in the model is reported.
    var watch = "beam"
    let passes: [Pass]
}

/// What became of a simulated scan. Areas in m².
struct SimScore: CustomStringConvertible {
    let name: String
    var states: [PassAlignment.State] = []
    var merged = 0.0
    /// Real surface that is in the model twice, more than 3 cm (5 cm) apart.
    var doubled = 0.0, doubledFar = 0.0
    var held = 0.0
    /// Held although it was recorded in the right place.
    var goodHeld = 0.0
    /// The same after the user accepted every correction. Fitting pieces stay where they were recorded, as in the app.
    var aligned = 0.0, alignedDoubled = 0.0, alignedDoubledFar = 0.0
    /// Largest error left after a certain correction, across the surfaces (metres).
    var worstCorrection = 0.0
    /// The watched solid as seen in the last pass, and the part of it that went into the model.
    var watched = 0.0, watchedInModel = 0.0
    /// Things that stood somewhere else in an earlier pass but were merged.
    var movedMerged = 0.0

    var isFlagged: Bool { doubled > 0.25 || goodHeld > 2 || alignedDoubled > 1 }
    func count(_ s: PassAlignment.State) -> Int { states.filter { $0 == s }.count }

    var description: String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        let fits = count(.start) + count(.confirmed)
        return [
            isFlagged ? "!!" : "  ", "\(name):", "fits \(fits) linked \(count(.linked))",
            "shifted \(count(.shifted)) uncertain \(count(.uncertain))",
            "| merged \(f(merged)) doubled \(f(doubled)) (\(f(doubledFar)))",
            "| held \(f(held)) good \(f(goodHeld))",
            "| aligned \(f(aligned)) doubled \(f(alignedDoubled)) (\(f(alignedDoubledFar))) worst \(f(worstCorrection * 100)) cm",
            "| watched \(f(watchedInModel))/\(f(watched)) moved \(f(movedMerged))"
        ].joined(separator: " ")
    }
}

enum SimRun {
    /// Area that one 2 cm sample stands for.
    private static let area = 0.0004

    /// Everything the app would have kept of a scan.
    struct Kept {
        var results: [PassAligner.Result] = []
        /// Points of each piece of each pass, 1 cm voxels. Empty unless asked for.
        var clouds: [[WeightedCloud]] = []
    }

    static func score(_ c: SimCase, range: Double = 3, noise: Double = 1, seed: Int = 0, searchesWidely: Bool = true) -> SimScore {
        var kept = Kept()
        return score(c, range: range, noise: noise, seed: seed, searchesWidely: searchesWidely, kept: &kept, keepsClouds: false)
    }

    static func score(_ c: SimCase, range: Double = 3, noise: Double = 1, seed: Int = 0, searchesWidely: Bool = true,
                      kept: inout Kept, keepsClouds: Bool) -> SimScore {
        let aligner = PassAligner(range: range)
        aligner.searchesWidely = searchesWidely
        let caseSeed = c.name.unicodeScalars.reduce(17) { ($0 * 31 + Int($1.value)) & 0xffff } % 9000 + seed * 10_007
        var score = SimScore(name: c.name)
        var model = CopyCounter(), corrected = CopyCounter()

        for (number, pass) in c.passes.enumerated() {
            let frames = SimSensor.record(pass.scene, pass.walk, range: range, drift: pass.drift, pivot: c.pivot,
                                          seed: caseSeed * 100 + number, noise: noise, start: Double(number) * 1000)
            var truths: [TruthGrid] = [], clouds: [WeightedCloud] = []
            var builder = PieceBuilder(), truth = TruthGrid(), grid = VoxelGrid(voxelSize: 0.01)
            func closePiece() {
                guard builder.frames > 0 else { return }
                aligner.add(builder.finish())
                truths.append(truth)
                if keepsClouds { clouds.append(grid.compact()) }
                builder = PieceBuilder()
                truth = TruthGrid()
                grid = VoxelGrid(voxelSize: 0.01)
            }
            for f in frames {
                if f.isAfterJump {
                    closePiece()
                    aligner.trackingBroke()
                } else if builder.isFull(at: f.time) {
                    closePiece()
                }
                builder.add(points: f.points, glance: f.glance, time: f.time)
                truth.add(f.points, f.errors)
                if keepsClouds { grid.add(points: f.points, colors: [UInt8](repeating: 100, count: f.points.count)) }
            }
            closePiece()
            let result = aligner.closePass()
            kept.results.append(result)
            kept.clouds.append(clouds)

            for (k, piece) in result.alignment.pieces.enumerated() {
                score.states.append(piece.state)
                let motion = piece.correction.map { Motion($0) } ?? Motion(pivot: .zero)
                var squares = 0.0, samples = 0.0
                for s in truths[k].samples {
                    let real = s.position - s.error
                    let solid = pass.scene.nearest(real)
                    let normal = solid.normal(at: real)
                    let isChanged = result.changedPlace(of: s.position, piece: k) != nil
                    let isHeld = piece.state.isHeld || isChanged
                    if solid.name == c.watch && number == c.passes.count - 1 {
                        score.watched += area
                        if !isHeld { score.watchedInModel += area }
                    }
                    if isHeld {
                        score.held += area
                        if s.error.length < 0.025 && solid.name != "moved" { score.goodHeld += area }
                    } else {
                        score.merged += area
                        model.add(real, normal, s.error.dot(normal))
                        if solid.name == "moved" && number > 0 { score.movedMerged += area }
                    }
                    if piece.state != .uncertain && !isChanged {
                        let left = (motion.point(s.position) - real).dot(normal)
                        corrected.add(real, normal, left)
                        score.aligned += area
                        squares += left * left
                        samples += 1
                    }
                }
                if piece.state == .shifted && samples > 0 {
                    score.worstCorrection = max(score.worstCorrection, (squares / samples).squareRoot())
                }
            }
        }
        score.doubled = model.area(apart: 0.03)
        score.doubledFar = model.area(apart: 0.05)
        score.alignedDoubled = corrected.area(apart: 0.03)
        score.alignedDoubledFar = corrected.area(apart: 0.05)
        return score
    }

    /// Averages points and their known errors per 2 cm cell.
    private struct TruthGrid {
        private var index = KeyIndex(capacity: 1 << 14)
        private var sums: [(p: Vec3, e: Vec3, n: Double)] = []

        mutating func add(_ points: [Float], _ errors: [Float]) {
            for i in 0..<(points.count / 3) {
                let p = Vec3(Double(points[3 * i]), Double(points[3 * i + 1]), Double(points[3 * i + 2]))
                let e = Vec3(Double(errors[3 * i]), Double(errors[3 * i + 1]), Double(errors[3 * i + 2]))
                let c = index.insert(PointHash.key(p, cell: 0.02))
                if c == sums.count { sums.append((p, e, 1)) } else {
                    sums[c] = (sums[c].p + p, sums[c].e + e, sums[c].n + 1)
                }
            }
        }

        var samples: [(position: Vec3, error: Vec3)] {
            sums.filter { $0.n >= 3 }.map { (position: $0.p / $0.n, error: $0.e / $0.n) }
        }
    }

    /// Real 5 cm patches, and how far apart their copies lie across the surface.
    private struct CopyCounter {
        private var index = KeyIndex(capacity: 1 << 14)
        private var low: [Double] = []
        private var high: [Double] = []

        mutating func add(_ real: Vec3, _ n: Vec3, _ offset: Double) {
            let side: Int64
            if abs(n.y) > 0.7 { side = n.y > 0 ? 0 : 1 } else if abs(n.x) > abs(n.z) { side = n.x > 0 ? 2 : 3 } else { side = n.z > 0 ? 4 : 5 }
            let x = Int64((real.x / 0.05).rounded(.down)), y = Int64((real.y / 0.05).rounded(.down))
            let z = Int64((real.z / 0.05).rounded(.down))
            let i = index.insert(PointHash.key(x, y, z * 8 + side))
            if i == low.count {
                low.append(offset)
                high.append(offset)
            } else {
                low[i] = min(low[i], offset)
                high[i] = max(high[i], offset)
            }
        }

        func area(apart gap: Double) -> Double { Double(zip(low, high).filter { $1 - $0 > gap }.count) * 0.0025 }
    }
}

// MARK: The cases

extension SimCase {
    private static let seconds = 50.0
    private static let middle = Vec3(2.5, 0, 3)

    private static func label(_ cm: Double) -> String { cm == 0 ? "no drift" : "pass 2 off \(Int(cm)) cm" }
    private static func off(_ cm: Double, _ x: Double, _ z: Double) -> ((Double) -> SimDrift)? {
        cm == 0 ? nil : SimDrift.fixed(x * cm / 100, z * cm / 100)
    }

    /// Office walk that looks at the walls, clockwise and the other way round.
    private static let around = SimWalk.orbit(5, 6, inset: 1.25, seconds: seconds, look: .left, phase: 0.3)
    private static let back = SimWalk.orbit(5, 6, inset: 1.1, seconds: seconds, look: .left, phase: 1.9, reversed: true)
    private static let across = SimWalk.orbit(5, 6, inset: 1.2, seconds: seconds, look: .right, phase: 0.7)

    static func oneBeam(_ cm: Double) -> SimCase {
        let s = SimScene.office()
        return SimCase(name: "one beam, \(label(cm))", pivot: middle, passes: [Pass(s, around), Pass(s, back, off(cm, 0.9, 0.43))])
    }

    static func turned() -> SimCase {
        let s = SimScene.office()
        return SimCase(name: "pass 2 turned 2 deg and off 10 cm", pivot: middle,
                       passes: [Pass(s, around), Pass(s, back, SimDrift.fixed(0.08, 0.06, degrees: 2))])
    }

    static func growingDrift() -> SimCase {
        let s = SimScene.office()
        return SimCase(name: "drift growing to 13 cm and 1 deg in pass 2", pivot: middle,
                       passes: [Pass(s, around), Pass(s, back, SimDrift.growing(0.12, 0.05, degrees: 1, over: seconds))])
    }

    static func trackingLost(_ cm: Double) -> SimCase {
        let s = SimScene.office()
        return SimCase(name: "tracking lost midway, then off \(Int(cm)) cm", pivot: middle,
                       passes: [Pass(s, around), Pass(s, back, SimDrift.jump(0.008 * cm, 0.006 * cm, at: seconds / 2))])
    }

    static func threePasses() -> SimCase {
        let s = SimScene.office()
        return SimCase(name: "three passes, only the second off 20 cm", pivot: middle,
                       passes: [Pass(s, around), Pass(s, back, SimDrift.fixed(0.16, 0.12)), Pass(s, across)])
    }

    /// Two real beams with a 10 cm gap. Pass 1 stays on one side of them.
    static func twoBeams(_ cm: Double) -> SimCase {
        let s = SimScene.room(6, 5, 2.9).with(
            .box("beamA", 2.4, 2.5, 0, 2.7, 2.9, 5), .box("beamB", 2.8, 2.5, 0, 3.1, 2.9, 5),
            .box("shelf", 0, 0, 1.5, 0.4, 1.6, 3), .box("desk", 4.6, 0, 3.4, 6, 0.74, 4.2))
        return SimCase(name: "two beams 10 cm apart, \(label(cm))", pivot: Vec3(3, 0, 2.5), watch: "beamB",
                       passes: [Pass(s, besideBeam), Pass(s, underBeams, off(cm, 0.95, 0.3))])
    }

    private static let besideBeam = SimWalk.path([(1.3, 1), (1.3, 4)], seconds: seconds * 0.8, speed: 0.35,
                                                 look: .at(Vec3(0.8, 2.2, 2.5)), phase: 0.2)
    private static let underBeams = SimWalk.orbit(6, 5, inset: 1.2, seconds: seconds, look: .right, phase: 1.1, reversed: true)

    /// The duct is first seen in pass 2.
    static func beamAndDuct(_ cm: Double) -> SimCase {
        let s = SimScene.room(6, 5, 2.9).with(
            .box("beam", 2.4, 2.5, 0, 2.7, 2.9, 5), .box("duct", 2.82, 2.45, 0, 3.22, 2.75, 5),
            .cylinder("pipe", Vec3(3.6, 2.7, 0), Vec3(3.6, 2.7, 5), radius: 0.03),
            .cylinder("pipe", Vec3(3.75, 2.7, 0), Vec3(3.75, 2.7, 5), radius: 0.025),
            .box("shelf", 0, 0, 1.5, 0.4, 1.6, 3))
        return SimCase(name: "beam beside duct + pipes, \(label(cm))", pivot: Vec3(3, 0, 2.5), watch: "duct",
                       passes: [Pass(s, besideBeam), Pass(s, underBeams, off(cm, 0.95, 0.3))])
    }

    /// Pass 1 sees the front of the column, pass 2 the other sides.
    static func column(_ cm: Double) -> SimCase {
        let s = SimScene.room(5, 5, 2.9).with(.box("column", 2.3, 0, 2.3, 2.7, 2.9, 2.7), .box("cab", 0, 0, 3.6, 0.5, 1, 4.6))
        let front = SimWalk.path([(1, 1), (4, 1)], seconds: seconds * 0.7, speed: 0.35, look: .at(Vec3(2.5, 1.4, 2.5)), phase: 0.5)
        let behind = SimWalk.path([(4, 1.2), (4.1, 4), (1, 4.1), (1, 1.2)], seconds: seconds, speed: 0.35,
                                  look: .at(Vec3(2.5, 1.4, 2.5)), phase: 0.9)
        return SimCase(name: "column front then back, \(label(cm))", pivot: Vec3(2.5, 0, 2.5), watch: "column",
                       passes: [Pass(s, front), Pass(s, behind, off(cm, 0.6, 0.8))])
    }

    /// The second column is hidden behind the first one in pass 1.
    static func twoColumns(_ cm: Double) -> SimCase {
        let s = SimScene.room(5, 5, 2.9).with(.box("colA", 1.9, 0, 2.3, 2.2, 2.9, 2.6), .box("colB", 2.32, 0, 2.3, 2.62, 2.9, 2.6))
        let side = SimWalk.path([(0.8, 1.4), (0.8, 3.6)], seconds: seconds * 0.6, speed: 0.35, look: .at(Vec3(2, 1.4, 2.45)), phase: 0.5)
        let all = SimWalk.orbit(5, 5, inset: 0.95, seconds: seconds, look: .right, phase: 0.4)
        return SimCase(name: "two columns 12 cm apart, \(label(cm))", pivot: Vec3(2.5, 0, 2.5), watch: "colB",
                       passes: [Pass(s, side), Pass(s, all, off(cm, 0.8, 0.6))])
    }

    /// Room A, then through the door into room B: the shared 10 cm wall is seen from both sides.
    static func twoRooms(_ cm: Double) -> SimCase {
        let s = SimScene.twoRooms()
        let first = SimWalk.orbit(3.95, 4.5, inset: 1.1, seconds: seconds * 0.8, look: .left, phase: 0.3)
        let second = SimWalk.path([(2, 2.2), (4, 2.25), (5.2, 1.2), (6.9, 3.4), (5.2, 3.2), (5.2, 1.2)], seconds: seconds,
                                  speed: 0.35, look: .ahead, phase: 0.3)
        return SimCase(name: "two rooms, shared 10 cm wall, \(label(cm))", pivot: Vec3(4, 0, 2.2), watch: "cabB",
                       passes: [Pass(s, first), Pass(s, second, off(cm, 0.7, 0.7))])
    }

    static func separateZone() -> SimCase {
        let s = SimScene.twoRooms()
        let first = SimWalk.path([(1.2, 1), (1.2, 3.4)], seconds: seconds * 0.6, speed: 0.35, look: .at(Vec3(0, 1.3, 2.2)), phase: 0.2)
        let second = SimWalk.path([(6, 1), (6, 3)], seconds: seconds * 0.6, speed: 0.35, look: .at(Vec3(8, 1.3, 2.2)), phase: 0.2)
        return SimCase(name: "separate zone, nothing shared", pivot: Vec3(4, 0, 2.2), watch: "bed", passes: [Pass(s, first), Pass(s, second)])
    }

    /// Column half hidden by a cabinet.
    static func hiddenColumn(_ cm: Double) -> SimCase {
        let s = SimScene.room(5, 5, 2.9).with(.box("column", 2.3, 0, 4.5, 2.7, 2.9, 4.9), .box("cabinet", 1.7, 0, 3.9, 3.2, 1.5, 4.35))
        let front = SimWalk.path([(1.2, 1.6), (3.8, 1.6)], seconds: seconds * 0.7, speed: 0.35, look: .at(Vec3(2.5, 1.6, 4.6)), phase: 0.5)
        let sides = SimWalk.path([(0.9, 3), (0.9, 4.4), (0.9, 3), (4.1, 3), (4.1, 4.4)], seconds: seconds, speed: 0.3,
                                 look: .at(Vec3(2.5, 1.2, 4.7)), phase: 0.9)
        return SimCase(name: "partly hidden column, \(label(cm))", pivot: Vec3(2.5, 0, 2.5), watch: "column",
                       passes: [Pass(s, front), Pass(s, sides, off(cm, 0.6, 0.8))])
    }

    /// Equal pilasters every 0.9 m.
    static func repeatingCorridor(_ cm: Double) -> SimCase {
        var s = SimScene.room(2, 12, 2.6)
        for i in 0..<12 {
            let z = 0.6 + 0.9 * Double(i)
            s = s.with(.box("pilaster", 0, 0, z, 0.12, 2.6, z + 0.2), .box("pilaster", 1.88, 0, z, 2, 2.6, z + 0.2))
        }
        let there = SimWalk.path([(1, 1), (1, 11)], seconds: seconds, speed: 0.42, look: .ahead, phase: 0.3)
        let andBack = SimWalk.path([(1, 11), (1, 1)], seconds: seconds, speed: 0.42, look: .ahead, phase: 1.3)
        return SimCase(name: "repeating corridor, \(label(cm)) along it", pivot: Vec3(1, 0, 6), watch: "pilaster",
                       passes: [Pass(s, there), Pass(s, andBack, off(cm, 0, 1))])
    }

    /// Nothing to hold on to along the corridor.
    static func plainCorridor(_ cm: Double) -> SimCase {
        let s = SimScene.room(2, 14, 2.6)
        let there = SimWalk.path([(1, 3), (1, 11)], seconds: seconds * 0.8, speed: 0.42, look: .ahead, phase: 0.3)
        let andBack = SimWalk.path([(1, 11), (1, 3)], seconds: seconds * 0.8, speed: 0.42, look: .ahead, phase: 1.3)
        return SimCase(name: "plain corridor, \(label(cm)) along it", pivot: Vec3(1, 0, 7), watch: "wall",
                       passes: [Pass(s, there), Pass(s, andBack, off(cm, 0, 1))])
    }

    /// One long pass around a core, back to the start.
    static func officeLoop(_ cm: Double) -> SimCase {
        let s = SimScene.room(11, 9, 2.9).with(
            .box("core", 3, 0, 3, 8, 2.9, 6), .box("beam", 0, 2.5, 1.4, 11, 2.9, 1.7), .box("col", 1.6, 0, 7.2, 2, 2.9, 7.6),
            .box("col", 9.2, 0, 7.2, 9.6, 2.9, 7.6), .box("desk", 9.8, 0, 3.4, 11, 0.74, 5), .box("shelf", 4, 0, 8.6, 6.5, 1.8, 9))
        let walk = SimWalk.orbit(11, 9, inset: 1.5, seconds: 84, look: .ahead, phase: 0.2)
        return SimCase(name: "office loop, one pass drifting \(Int(cm)) cm", pivot: Vec3(5.5, 0, 4.5),
                       passes: [Pass(s, walk, cm == 0 ? nil : SimDrift.growing(0.008 * cm, 0.006 * cm, over: 84))])
    }

    static func longLoop() -> SimCase {
        let s = SimScene.room(14, 11, 2.9).with(
            .box("core", 4, 0, 4, 10, 2.9, 7), .box("beam", 0, 2.5, 1.4, 14, 2.9, 1.7), .box("col", 1.6, 0, 9, 2, 2.9, 9.4),
            .box("col", 12, 0, 9, 12.4, 2.9, 9.4), .box("desk", 12.6, 0, 3.4, 14, 0.74, 6), .box("shelf", 4, 0, 10.6, 8.5, 1.8, 11))
        let walk = SimWalk.orbit(14, 11, inset: 1.6, seconds: 240, look: .ahead, phase: 0.2)
        return SimCase(name: "4-minute loop, drift growing to 12 cm", pivot: Vec3(7, 0, 5.5),
                       passes: [Pass(s, walk, SimDrift.growing(0.10, 0.07, degrees: 0.6, over: 240))])
    }

    static func curved(_ cm: Double) -> SimCase {
        let s = SimScene.room(6, 6, 2.9).with(.cylinder("round", Vec3(3, 0, 3), Vec3(3, 2.9, 3), radius: 0.3),
                                              .cylinder("curve", Vec3(-1.2, 0, -1.2), Vec3(-1.2, 2.9, -1.2), radius: 3.2))
        let one = SimWalk.path([(4.6, 1.2), (4.8, 4.6), (1.4, 4.8)], seconds: seconds * 0.8, speed: 0.35, look: .right, phase: 0.5)
        let two = SimWalk.path([(1.3, 4.8), (4.8, 4.8), (4.7, 1.2)], seconds: seconds, speed: 0.35, look: .at(Vec3(2.4, 1.4, 2.4)), phase: 0.9)
        return SimCase(name: "curved wall + round column, \(label(cm))", pivot: Vec3(3, 0, 3), watch: "round",
                       passes: [Pass(s, one), Pass(s, two, off(cm, 0.7, 0.7))])
    }

    static func angled(_ cm: Double) -> SimCase {
        let s = SimScene.room(6, 6, 3.2).with(
            .turned("angled", Vec3(3.2, 1.6, 4.6), half: Vec3(1.8, 1.6, 0.06), yaw: 0.6, slope: 0),
            .turned("sloped", Vec3(2.2, 2.55, 2.4), half: Vec3(0.12, 0.15, 2.2), yaw: 0.35, slope: 0.22))
        let one = SimWalk.path([(1.2, 1.2), (4.8, 1.2), (4.9, 3)], seconds: seconds * 0.8, speed: 0.35, look: .right, phase: 0.5)
        let two = SimWalk.path([(4.9, 2.6), (1.1, 3.6), (1.1, 1.2)], seconds: seconds, speed: 0.35, look: .ahead, phase: 0.9)
        return SimCase(name: "angled wall + sloping beam, \(label(cm))", pivot: Vec3(3, 0, 3), watch: "sloped",
                       passes: [Pass(s, one), Pass(s, two, off(cm, 0.7, 0.7))])
    }

    /// A box that stands `cm` further in pass 2.
    static func movedBox(_ cm: Double, drift: Double = 0) -> SimCase {
        let a = SimScene.office(.box("moved", 2.9, 0, 1.9, 3.4, 0.9, 2.4))
        let b = SimScene.office(.box("moved", 2.9, 0, 1.9 + cm / 100, 3.4, 0.9, 2.4 + cm / 100))
        return SimCase(name: "box moved \(Int(cm)) cm, \(label(drift))", pivot: middle, watch: drift == 0 ? "moved" : "beam",
                       passes: [Pass(a, back), Pass(b, back, off(drift, 0.8, 0.6))])
    }

    static func person(drift: Double = 0) -> SimCase {
        let b = SimScene.office(.cylinder("moved", Vec3(2.1, 0, 2.9), Vec3(2.1, 1.75, 2.9), radius: 0.22))
        return SimCase(name: "person in pass 2 only, \(label(drift))", pivot: middle, watch: drift == 0 ? "moved" : "beam",
                       passes: [Pass(SimScene.office(), across), Pass(b, back, off(drift, 0.8, 0.6))])
    }

    static func movedChairs(drift: Double = 0) -> SimCase {
        let a = SimScene.office(.box("moved", 2.9, 0, 1.9, 3.4, 0.9, 2.4), .box("moved", 1.2, 0, 4.6, 1.7, 0.9, 5.1),
                                .box("moved", 3.9, 0, 4.3, 4.4, 0.9, 4.8))
        let b = SimScene.office(.box("moved", 2.9, 0, 2.7, 3.4, 0.9, 3.2), .box("moved", 1.9, 0, 4.4, 2.4, 0.9, 4.9),
                                .box("moved", 3.7, 0, 3.6, 4.2, 0.9, 4.1))
        return SimCase(name: "three chairs moved, \(label(drift))", pivot: middle,
                       passes: [Pass(a, back), Pass(b, back, off(drift, 0.8, 0.6))])
    }

    /// Every case, as in 06 Field Check/repeat-pass-sim.
    static func everything() -> [SimCase] {
        let some: [Double] = [0, 6, 25]
        var out = [0, 4, 8, 16, 30, 80, 150].map(oneBeam)
        for make in [twoBeams, column, twoColumns, beamAndDuct, twoRooms, hiddenColumn, curved, angled] { out += some.map(make) }
        out.append(twoRooms(100))
        out += [0, 6, 25, 45].map(repeatingCorridor)
        out += [0, 25].map(plainCorridor)
        out += [10, 30, 80, 150].map(trackingLost)
        out += [0, 8, 16].map(officeLoop)
        out += [growingDrift(), turned(), threePasses(), separateZone(), longLoop()]
        out += [movedBox(80), movedBox(10), person()]
        for d in [8.0, 25.0] { out += [movedBox(80, drift: d), person(drift: d)] }
        for d in [0.0, 8.0, 25.0] { out.append(movedChairs(drift: d)) }
        return out
    }
}
