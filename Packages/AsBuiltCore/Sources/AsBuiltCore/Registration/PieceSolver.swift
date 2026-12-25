import Dispatch
import Foundation

/// Runs `body` for 0..<count on all cores and returns the results in order.
func parallelMap<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
    guard count > 1 else { return (0..<count).map(body) }
    return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
        let base = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: count) { i in
            (base + i).initialize(to: body(i))
        }
        initialized = count
    }
}

/// Surface that is moved as one rigid thing by the solver.
struct Body {
    /// Balanced selection that is pulled onto other surfaces.
    var samples: [SurfaceSample]
    /// 4 cm samples that other bodies are pulled onto.
    var coarse: [SurfaceSample]
    /// Main wall direction.
    var axis: Vec3
    /// Pieces with the same run number were recorded with unbroken tracking.
    var run = 0
    /// Phone position where this body's tracking continues from the one before it.
    var joint = Vec3.zero
}

/// Moves all pieces of a pass at once until they agree: with the accepted map, with each other,
/// and with the phone's own tracking from one piece to the next.
struct PieceSolver {
    /// Neighbours closer than this in time are not compared: they always agree and prove nothing.
    static let lag = 2

    let bodies: [Body]
    /// 4 cm samples of the accepted map near the bodies.
    let map: SurfaceCloud?

    /// May piece `j` serve as an independent reference for piece `k`?
    func isApart(_ j: Int, _ k: Int) -> Bool {
        bodies[j].run != bodies[k].run || abs(j - k) > PieceSolver.lag
    }

    func others(_ k: Int) -> [Bool] { bodies.indices.map { isApart($0, k) } }

    /// All bodies at the given positions, as one searchable cloud.
    func cloud(at x: [Motion]) -> SurfaceCloud {
        var samples: [SurfaceSample] = []
        var owners: [Int32] = []
        for (k, b) in bodies.enumerated() {
            samples.append(contentsOf: b.coarse.map { $0.moved(by: x[k]) })
            owners.append(contentsOf: repeatElement(Int32(k), count: b.coarse.count))
        }
        return SurfaceCloud(samples, owners: owners)
    }

    // MARK: Joint alignment

    /// Point-to-plane alignment with shrinking reach. Unknowns per piece: turn about the vertical axis and shift.
    /// Each piece is lightly held where it started, never at "no shift", so a good first guess is not lost
    /// along directions the surfaces do not fix (for example along a plain corridor).
    ///
    /// `fixed`: bodies that stay where they are. The others then have to meet them without a step, so they are compared
    /// with them even when they are neighbours in time. Only for a solution that is already close.
    func solve(_ x: inout [Motion], iterations: Int = 18, leavingOut skip: Set<Int64> = [], fixed: [Bool] = []) {
        let home = x
        let references: [[Bool]] = bodies.indices.map { k in
            guard !fixed.isEmpty else { return others(k) }
            return bodies.indices.map { fixed[k] ? !fixed[$0] : (fixed[$0] || isApart($0, k)) }
        }
        for step in 0..<iterations {
            let isClose = !fixed.isEmpty || step >= 2 * iterations / 3
            let reach = isClose ? 0.07 : (step < iterations / 3 ? 0.16 : 0.11)
            let now = x
            let moving = cloud(at: now)
            let pulls = parallelMap(bodies.count) {
                pull(on: $0, at: now, others: moving, allowed: references[$0], reach: reach, leavingOut: skip)
            }
            var equations = Equations(count: bodies.count)
            for (k, p) in pulls.enumerated() {
                equations.add(p.own, k, k)
                equations.add(p.ownRight, k)
                for j in bodies.indices where p.touched[j] {
                    equations.add(p.theirs[j], j, j)
                    equations.add(p.theirRight[j], j)
                    equations.add(p.cross[j], k, j)
                }
            }
            addTracking(to: &equations, at: now)
            for k in bodies.indices {
                let isFixed = fixed.isEmpty ? k == 0 && map == nil : fixed[k]
                let weight = isFixed ? 1e5 : 0.3
                let away: SIMD4<Double> = SIMD4(now[k].yaw - home[k].yaw, now[k].shift.x - home[k].shift.x,
                                                now[k].shift.y - home[k].shift.y, now[k].shift.z - home[k].shift.z)
                equations.hold(k, weight: weight, away: away)
            }
            guard let delta = equations.solve() else { return }
            var largest = 0.0
            for k in bodies.indices {
                let shift = Vec3(delta[4 * k + 1], delta[4 * k + 2], delta[4 * k + 3])
                x[k] = now[k].adding(yaw: delta[4 * k], shift: shift)
                largest = max(largest, shift.length, abs(delta[4 * k]))
            }
            if isClose && largest < 2e-4 { return }
        }
    }

    /// What the samples of one piece add to the equations.
    private struct Pull {
        var own = Block()
        var ownRight = SIMD4<Double>()
        var touched: [Bool]
        var theirs: [Block]
        var theirRight: [SIMD4<Double>]
        var cross: [Block]

        init(count: Int) {
            touched = [Bool](repeating: false, count: count)
            theirs = [Block](repeating: Block(), count: count)
            theirRight = [SIMD4<Double>](repeating: SIMD4<Double>(), count: count)
            cross = [Block](repeating: Block(), count: count)
        }
    }

    private func pull(on k: Int, at x: [Motion], others moving: SurfaceCloud, allowed: [Bool], reach: Double,
                      leavingOut skip: Set<Int64>) -> Pull {
        let body = bodies[k]
        let motion = x[k]
        var out = Pull(count: bodies.count)
        for q in body.samples {
            if !skip.isEmpty && skip.contains(PieceSolver.objectCell(q.position)) { continue }
            let p = motion.point(q.position), n = motion.direction(q.normal)
            if let map, let i = map.nearest(to: p, facing: n, within: reach),
               let t = tie(p, map.samples[i], reach: reach, axis: body.axis) {
                let a = PieceSolver.lever(p - motion.center, t.normal)
                out.own.add(a, a, t.weight)
                out.ownRight -= a * (t.weight * t.error)
            }
            if let i = moving.nearest(to: p, facing: n, within: reach, allowed: allowed),
               let t = tie(p, moving.samples[i], reach: reach, axis: body.axis) {
                let j = moving.owner(of: i)
                let a = PieceSolver.lever(p - motion.center, t.normal)
                let b = -PieceSolver.lever(p - x[j].center, t.normal)
                out.own.add(a, a, t.weight)
                out.ownRight -= a * (t.weight * t.error)
                out.touched[j] = true
                out.theirs[j].add(b, b, t.weight)
                out.theirRight[j] -= b * (t.weight * t.error)
                out.cross[j].add(a, b, t.weight)
            }
        }
        return out
    }

    /// Distance of `p` across the target surface, its weight (large distances count less) and the direction it fixes.
    private func tie(_ p: Vec3, _ target: SurfaceSample, reach: Double, axis: Vec3)
        -> (error: Double, weight: Double, normal: Vec3)? {
        let error = (p - target.position).dot(target.normal)
        let g = error / reach
        let w = 1 - g * g
        guard w > 0 else { return nil }
        return (error, w * w, PieceSolver.cleaned(target.normal, axis: axis))
    }

    /// How the distance changes with the turn and the shift of a body whose centre is `arm` away.
    private static func lever(_ arm: Vec3, _ n: Vec3) -> SIMD4<Double> {
        SIMD4(arm.z * n.x - arm.x * n.z, n.x, n.y, n.z)
    }

    /// Drops the small sideways parts of a direction that come from noise: a wall must not claim to know the position along itself.
    private static func cleaned(_ n: Vec3, axis: Vec3) -> Vec3 {
        let side = Vec3(-axis.z, 0, axis.x)
        var a = n.dot(axis), b = n.dot(side), c = n.y
        if abs(a) < 0.25 { a = 0 }
        if abs(b) < 0.25 { b = 0 }
        if abs(c) < 0.25 { c = 0 }
        return (axis * a + side * b + Vec3(0, c, 0)).normalized
    }

    /// Unbroken tracking ties each piece to the one before it, at the phone position where they meet.
    private func addTracking(to equations: inout Equations, at x: [Motion]) {
        for k in bodies.indices.dropFirst() where bodies[k].run == bodies[k - 1].run {
            let here = x[k].point(bodies[k].joint), before = x[k - 1].point(bodies[k].joint)
            let gap = here - before
            let a = here - x[k].center, b = before - x[k - 1].center
            equations.tie(k, SIMD4(a.z, 1, 0, 0), k - 1, SIMD4(-b.z, -1, 0, 0), error: gap.x, weight: 40)
            equations.tie(k, SIMD4(0, 0, 1, 0), k - 1, SIMD4(0, 0, -1, 0), error: gap.y, weight: 40)
            equations.tie(k, SIMD4(-a.x, 0, 0, 1), k - 1, SIMD4(b.x, 0, 0, -1), error: gap.z, weight: 40)
            let turn = x[k].yaw - x[k - 1].yaw
            equations.tie(k, SIMD4(1, 0, 0, 0), k - 1, SIMD4(-1, 0, 0, 0), error: turn, weight: 150)
        }
    }

    // MARK: Quality of a solution

    /// Typical distance across the surface between matching samples: the noise of this scan (0 when too little matches).
    func noise(at x: [Motion]) -> Double {
        let moving = cloud(at: x)
        var distances: [Double] = []
        for (k, body) in bodies.enumerated() {
            let allowed = others(k)
            for q in body.samples {
                let p = x[k].point(q.position), n = x[k].direction(q.normal)
                if let map, let i = map.nearest(to: p, facing: n, within: 0.07) {
                    distances.append(abs(PieceSolver.across(p, map.samples[i])))
                } else if let i = moving.nearest(to: p, facing: n, within: 0.07, allowed: allowed) {
                    distances.append(abs(PieceSolver.across(p, moving.samples[i])))
                }
            }
        }
        guard distances.count >= 200 else { return 0 }
        distances.sort()
        return 1.4826 * distances[distances.count / 2]
    }

    /// Matching samples minus near misses, without the slower visibility test: ranks guesses of the wide search.
    func quickScore(at x: [Motion]) -> Double {
        let moving = cloud(at: x)
        let scores = parallelMap(bodies.count) { (k: Int) -> Double in
            let allowed = others(k)
            let samples = bodies[k].samples
            var score = 0.0
            for i in stride(from: 0, to: samples.count, by: 2) {
                let p = x[k].point(samples[i].position), n = x[k].direction(samples[i].normal)
                var distance = Double.infinity
                if let map, let t = map.nearest(to: p, facing: n, within: 0.16) {
                    distance = abs(PieceSolver.across(p, map.samples[t]))
                }
                if distance > 0.035, let t = moving.nearest(to: p, facing: n, within: 0.16, allowed: allowed) {
                    distance = min(distance, abs(PieceSolver.across(p, moving.samples[t])))
                }
                if distance < 0.035 { score += 1 } else if distance.isFinite { score -= 1 }
            }
            return score
        }
        return scores.reduce(0, +)
    }

    @inline(__always)
    private static func across(_ p: Vec3, _ s: SurfaceSample) -> Double { (p - s.position).dot(s.normal) }

    /// 20 cm cells used to leave moved objects out of the alignment.
    static func objectCell(_ p: Vec3) -> Int64 { PointHash.key(p, cell: 0.2) }
}

/// A 4 x 4 block of the equations, stored by column.
private struct Block {
    private var c0 = SIMD4<Double>(), c1 = SIMD4<Double>(), c2 = SIMD4<Double>(), c3 = SIMD4<Double>()

    /// Adds w · a · bᵀ.
    @inline(__always)
    mutating func add(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ w: Double) {
        c0 += a * (w * b.x)
        c1 += a * (w * b.y)
        c2 += a * (w * b.z)
        c3 += a * (w * b.w)
    }

    func column(_ i: Int) -> SIMD4<Double> { i == 0 ? c0 : (i == 1 ? c1 : (i == 2 ? c2 : c3)) }
}

/// Symmetric equations with four unknowns per body. Only the lower half of the matrix is kept.
private struct Equations {
    private let size: Int
    private var matrix: [Double]
    private var right: [Double]

    init(count: Int) {
        size = 4 * count
        matrix = [Double](repeating: 0, count: size * size)
        right = [Double](repeating: 0, count: size)
    }

    mutating func add(_ block: Block, _ row: Int, _ column: Int) {
        for v in 0..<4 {
            let values = block.column(v)
            for u in 0..<4 {
                let i = 4 * row + u, j = 4 * column + v
                if row >= column { matrix[i * size + j] += values[u] } else { matrix[j * size + i] += values[u] }
            }
        }
    }

    mutating func add(_ values: SIMD4<Double>, _ row: Int) {
        for u in 0..<4 { right[4 * row + u] += values[u] }
    }

    /// Asks two bodies to remove a difference between them. `mine` and `theirs`: how it changes with their unknowns.
    mutating func tie(_ k: Int, _ mine: SIMD4<Double>, _ j: Int, _ theirs: SIMD4<Double>, error: Double, weight: Double) {
        var block = Block()
        block.add(mine, mine, weight)
        add(block, k, k)
        block = Block()
        block.add(theirs, theirs, weight)
        add(block, j, j)
        block = Block()
        block.add(mine, theirs, weight)
        add(block, k, j)
        add(mine * (-weight * error), k)
        add(theirs * (-weight * error), j)
    }

    /// Pulls a body back towards its starting position.
    mutating func hold(_ k: Int, weight: Double, away: SIMD4<Double>) {
        for u in 0..<4 {
            let row: Int = 4 * k + u
            matrix[row * size + row] += weight
            right[row] -= weight * away[u]
        }
    }

    /// Cholesky solution, or nil when the equations are not solvable.
    func solve() -> [Double]? {
        var l = matrix
        var x = right
        let n = size
        for i in 0..<n {
            for j in 0...i {
                var s = l[i * n + j]
                for k in 0..<j { s -= l[i * n + k] * l[j * n + k] }
                if i == j {
                    guard s > 1e-12 else { return nil }
                    l[i * n + i] = s.squareRoot()
                } else {
                    l[i * n + j] = s / l[j * n + j]
                }
            }
        }
        for i in 0..<n {
            var s = x[i]
            for k in 0..<i { s -= l[i * n + k] * x[k] }
            x[i] = s / l[i * n + i]
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            var s = x[i]
            for k in (i + 1)..<n { s -= l[k * n + i] * x[k] }
            x[i] = s / l[i * n + i]
        }
        return x
    }
}
