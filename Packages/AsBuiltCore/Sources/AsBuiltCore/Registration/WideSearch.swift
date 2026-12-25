import Foundation

/// Finds rough positions for a body that may be far off (up to 60 cm sideways, 12 cm up or down, 5 degrees turned).
/// It lays the samples over the target in 6 cm steps and counts how many land on surfaces that face the same way.
enum WideSearch {
    private static let step = 0.06
    private static let sideSteps = 10
    private static let upSteps = 2
    private static let turns = 5 // degrees either way
    /// Largest search volume in cells (2 bytes each). Bigger areas are searched piece by piece only.
    private static let volumeLimit = 40_000_000

    /// Best distinct positions, best first.
    static func find(_ samples: [SurfaceSample], in target: [SurfaceSample], around box: Bounds, pivot: Vec3, keep: Int) -> [Motion] {
        guard !samples.isEmpty, !target.isEmpty, !box.isEmpty else { return [] }
        let margin = step * Double(sideSteps) + 0.3
        let origin = box.low - Vec3(margin, margin, margin)
        let nx = Int((box.size.x + 2 * margin) / step) + 2
        let ny = Int((box.size.y + 2 * margin) / step) + 2
        let nz = Int((box.size.z + 2 * margin) / step) + 2
        guard nx * ny * nz <= volumeLimit else { return [] }

        // Mark where target surfaces are and which way they face. Neighbouring directions count too.
        var marks = [UInt16](repeating: 0, count: nx * ny * nz)
        for s in target {
            let n = s.normal
            let d = direction(n)
            var bits = UInt16(1) << d
            if d < 12 {
                bits |= UInt16(1) << ((d + 1) % 12)
                bits |= UInt16(1) << ((d + 11) % 12)
            }
            for k in -1...1 {
                let p = (s.position + n * (0.05 * Double(k)) - origin) / step
                let ix = Int(p.x.rounded(.down)), iy = Int(p.y.rounded(.down)), iz = Int(p.z.rounded(.down))
                if ix >= 0 && iy >= 0 && iz >= 0 && ix < nx && iy < ny && iz < nz { marks[(ix * ny + iy) * nz + iz] |= bits }
            }
        }

        let marked = marks

        // Floors and ceilings are large and say nothing about sideways shifts: they get less weight.
        let flat = samples.filter { abs($0.ny) > 0.7 }.count
        let walls = samples.count - flat
        let flatWeight = flat > 0 ? min(1, 0.35 * Double(max(walls, 1)) / Double(flat)) : 0

        let found = parallelMap(2 * turns + 1) { (i: Int) -> [Candidate] in
            let turn = Motion(yaw: Double(i - turns) * Double.pi / 180, pivot: pivot)
            var cells: [(x: Int, y: Int, z: Int, bit: UInt16, weight: Double)] = []
            cells.reserveCapacity(samples.count)
            for s in samples {
                let p = (turn.point(s.position) - origin) / step
                let bit = UInt16(1) << direction(turn.direction(s.normal))
                let weight = abs(s.ny) > 0.7 ? flatWeight : 1.0
                cells.append((x: Int(p.x.rounded(.down)), y: Int(p.y.rounded(.down)), z: Int(p.z.rounded(.down)),
                              bit: bit, weight: weight))
            }
            var out: [Candidate] = []
            for a in -sideSteps...sideSteps {
                for b in -upSteps...upSteps {
                    for c in -sideSteps...sideSteps {
                        var score = 0.0
                        for s in cells {
                            let ix = s.x + a, iy = s.y + b, iz = s.z + c
                            if ix < 0 || iy < 0 || iz < 0 || ix >= nx || iy >= ny || iz >= nz { continue }
                            if marked[(ix * ny + iy) * nz + iz] & s.bit != 0 { score += s.weight }
                        }
                        let shift = Vec3(Double(a), Double(b), Double(c)) * step
                        // A small preference for short moves settles near ties.
                        score *= 1 - 0.05 * shift.length / (step * Double(sideSteps))
                        out.append(Candidate(score: score, motion: Motion(yaw: turn.yaw, shift: shift, pivot: pivot)))
                    }
                }
            }
            return out
        }

        var best: [Motion] = []
        for c in found.joined().sorted(by: { $0.score > $1.score }) {
            let isNew = best.allSatisfy { ($0.shift - c.motion.shift).length >= 0.15 || abs($0.yaw - c.motion.yaw) >= 0.05 }
            if isNew { best.append(c.motion) }
            if best.count >= keep { break }
        }
        return best
    }

    private struct Candidate {
        let score: Double
        let motion: Motion
    }

    /// Twelve directions around, 12 for up, 13 for down.
    private static func direction(_ n: Vec3) -> Int {
        if abs(n.y) > 0.8 { return n.y > 0 ? 12 : 13 }
        let turn = (atan2(n.x, n.z) + Double.pi) / (2 * Double.pi)
        return Int(turn * 12) % 12
    }
}
