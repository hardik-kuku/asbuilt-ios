import Foundation
@testable import AsBuiltCore

// A virtual phone that walks through invented rooms. The true position of every point is known,
// so doubled surfaces can be counted. Same rooms, walks and noise as 06 Field Check/repeat-pass-sim.
// A simulation proves nothing about a real phone.

/// Xorshift generator with fixed seeds, so every run sees the same noise.
struct SimRandom {
    private var state: UInt64
    private var spare: Double?

    init(seed: Int) {
        state = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15 &+ 0x123_4567
        for _ in 0..<4 { _ = next() }
    }

    private mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    /// 0 ..< 1
    mutating func uniform() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }

    /// Normal distribution, standard deviation 1.
    mutating func normal() -> Double {
        if let s = spare { spare = nil; return s }
        while true {
            let u = 2 * uniform() - 1, v = 2 * uniform() - 1
            let r = u * u + v * v
            if r >= 1 || r == 0 { continue }
            let f = (-2 * log(r) / r).squareRoot()
            spare = v * f
            return u * f
        }
    }
}

/// A box (possibly turned or sloping) or a cylinder.
struct SimSolid {
    enum Shape { case box, cylinder }
    let name: String
    let shape: Shape
    let center: Vec3
    let ax: Vec3, ay: Vec3, az: Vec3
    /// Half sizes. A cylinder stands along `ay`; x is its radius.
    let half: Vec3

    static func box(_ name: String, _ x0: Double, _ y0: Double, _ z0: Double, _ x1: Double, _ y1: Double, _ z1: Double) -> SimSolid {
        SimSolid(name: name, shape: .box, center: Vec3((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2),
                 ax: Vec3(1, 0, 0), ay: Vec3(0, 1, 0), az: Vec3(0, 0, 1),
                 half: Vec3((x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2))
    }

    /// Turned about the vertical axis, then sloped about its own x axis.
    static func turned(_ name: String, _ c: Vec3, half: Vec3, yaw: Double, slope: Double) -> SimSolid {
        let x = Vec3(cos(yaw), 0, -sin(yaw)), z = Vec3(sin(yaw), 0, cos(yaw)), y = Vec3(0, 1, 0)
        return SimSolid(name: name, shape: .box, center: c, ax: x, ay: y * cos(slope) + z * sin(slope),
                        az: z * cos(slope) - y * sin(slope), half: half)
    }

    static func cylinder(_ name: String, _ a: Vec3, _ b: Vec3, radius: Double) -> SimSolid {
        let y = (b - a).normalized
        let o = abs(y.y) < 0.9 ? Vec3(0, 1, 0) : Vec3(1, 0, 0)
        let x = y.cross(o).normalized
        return SimSolid(name: name, shape: .cylinder, center: (a + b) * 0.5, ax: x, ay: y, az: x.cross(y),
                        half: Vec3(radius, (b - a).length / 2, radius))
    }

    private func local(_ v: Vec3) -> Vec3 { Vec3(v.dot(ax), v.dot(ay), v.dot(az)) }

    /// First hit of a ray closer than `limit`: distance and surface direction.
    func hit(_ origin: Vec3, _ direction: Vec3, limit: Double) -> (t: Double, normal: Vec3)? {
        let o = local(origin - center), d = local(direction)
        if shape == .cylinder { return hitCylinder(o, d, limit) }
        var enter = -Double.infinity, leave = limit
        var face = 0
        /// Cuts the ray with the two faces of one axis. False when nothing of it is left.
        func cut(_ axis: Int, _ from: Double, _ along: Double, _ size: Double) -> Bool {
            if abs(along) < 1e-12 { return abs(from) <= size }
            let a = (-size - from) / along, b = (size - from) / along
            if min(a, b) > enter { enter = min(a, b); face = axis }
            leave = min(leave, max(a, b))
            return enter <= leave
        }
        guard cut(0, o.x, d.x, half.x), cut(1, o.y, d.y, half.y), cut(2, o.z, d.z, half.z),
              enter > 1e-6, enter < limit else { return nil }
        switch face {
        case 0: return (enter, ax * (d.x > 0 ? -1 : 1))
        case 1: return (enter, ay * (d.y > 0 ? -1 : 1))
        default: return (enter, az * (d.z > 0 ? -1 : 1))
        }
    }

    private func hitCylinder(_ o: Vec3, _ d: Vec3, _ limit: Double) -> (t: Double, normal: Vec3)? {
        var best = limit
        var normal: Vec3?
        let a = d.x * d.x + d.z * d.z, b = o.x * d.x + o.z * d.z, c = o.x * o.x + o.z * o.z - half.x * half.x
        if a > 1e-12, b * b - a * c > 0 {
            let t = (-b - (b * b - a * c).squareRoot()) / a
            if t > 1e-6 && t < best && abs(o.y + t * d.y) <= half.y {
                best = t
                normal = (ax * (o.x + t * d.x) + az * (o.z + t * d.z)) / half.x
            }
        }
        if abs(d.y) > 1e-12 {
            for side in [-1.0, 1.0] {
                let t = (side * half.y - o.y) / d.y
                let x = o.x + t * d.x, z = o.z + t * d.z
                if t > 1e-6 && t < best && x * x + z * z <= half.x * half.x {
                    best = t
                    normal = ay * side
                }
            }
        }
        guard let normal else { return nil }
        return (t: best, normal: normal)
    }

    /// Distance of a point to the surface.
    func distance(_ p: Vec3) -> Double {
        let q = local(p - center)
        let a: Double, b = abs(q.y) - half.y, c: Double
        if shape == .cylinder {
            a = (q.x * q.x + q.z * q.z).squareRoot() - half.x
            c = -.infinity
        } else {
            a = abs(q.x) - half.x
            c = abs(q.z) - half.z
        }
        if a <= 0 && b <= 0 && c <= 0 { return min(-a, min(-b, -c)) }
        return Vec3(max(a, 0), max(b, 0), max(c, 0)).length
    }

    /// Direction of the face closest to a point.
    func normal(at p: Vec3) -> Vec3 {
        let q = local(p - center)
        if shape == .cylinder {
            let r = (q.x * q.x + q.z * q.z).squareRoot()
            if abs(r - half.x) < abs(abs(q.y) - half.y) || r < 1e-9 { return (ax * q.x + az * q.z).normalized }
            return ay * (q.y > 0 ? 1 : -1)
        }
        let a = abs(abs(q.x) - half.x), b = abs(abs(q.y) - half.y), c = abs(abs(q.z) - half.z)
        if a <= b && a <= c { return ax * (q.x > 0 ? 1 : -1) }
        return b <= c ? ay * (q.y > 0 ? 1 : -1) : az * (q.z > 0 ? 1 : -1)
    }
}

struct SimScene {
    var solids: [SimSolid]

    /// Empty room with inner faces at 0, `w`, `l` and `h`.
    static func room(_ w: Double, _ l: Double, _ h: Double) -> SimScene {
        let t = 0.12
        return SimScene(solids: [
            .box("floor", -t, -0.2, -t, w + t, 0, l + t), .box("ceiling", -t, h, -t, w + t, h + 0.2, l + t),
            .box("wall", -t, 0, -t, 0, h, l + t), .box("wall", w, 0, -t, w + t, h, l + t),
            .box("wall", 0, 0, -t, w, h, 0), .box("wall", 0, 0, l, w, h, l + t)
        ])
    }

    /// 5 x 6 m office with one beam and some furniture.
    static func office(_ extra: SimSolid...) -> SimScene {
        room(5, 6, 2.9).with(
            .box("beam", 2.35, 2.5, 0, 2.65, 2.9, 6), .box("cabinet", 0, 0, 0.6, 0.45, 1.8, 1.5),
            .box("table", 3.2, 0.70, 3.6, 4.6, 0.74, 4.4), .box("leg", 3.25, 0, 3.65, 3.30, 0.70, 3.70),
            .box("leg", 4.5, 0, 4.3, 4.55, 0.70, 4.35), .box("sofa", 0, 0, 3.4, 0.85, 0.45, 5.2),
            .box("sofaback", 0, 0.45, 3.4, 0.22, 0.85, 5.2)).with(extra)
    }

    /// Two rooms with a 10 cm wall and a door between them.
    static func twoRooms() -> SimScene {
        room(8, 4.5, 2.7).with(
            .box("wall", 3.95, 0, 0, 4.05, 2.7, 1.8), .box("wall", 3.95, 0, 2.7, 4.05, 2.7, 4.5),
            .box("wall", 3.95, 2.1, 1.8, 4.05, 2.7, 2.7), .box("bed", 6.4, 0, 1.2, 8, 0.5, 3.0),
            .box("cabA", 0, 0, 3.2, 0.6, 2.0, 4.5), .box("cabB", 5, 0, 4.0, 6.5, 2.0, 4.5))
    }

    func with(_ more: SimSolid...) -> SimScene { with(more) }
    func with(_ more: [SimSolid]) -> SimScene { SimScene(solids: solids + more) }

    func nearest(_ p: Vec3) -> SimSolid {
        var best = solids[0]
        var bestD = Double.infinity
        for s in solids {
            let d = s.distance(p)
            if d < bestD - 1e-9 { bestD = d; best = s }
        }
        return best
    }
}

struct SimPose {
    let camera: Vec3, forward: Vec3, right: Vec3, up: Vec3

    init(camera: Vec3, yaw: Double, pitch: Double) {
        self.camera = camera
        forward = Vec3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        right = forward.cross(Vec3(0, 1, 0)).normalized
        up = right.cross(forward)
    }
}

/// A hand-held walk, six frames per second.
enum SimWalk {
    static let rate = 6.0
    enum Look { case left, right, ahead, at(Vec3) }

    /// `points`: x, z pairs. An open path is walked back and forth.
    static func path(_ points: [(Double, Double)], closed: Bool = false, seconds: Double, speed: Double,
                     look: Look, phase: Double) -> [SimPose] {
        let p = points.map { Vec3($0.0, 0, $0.1) }
        let legs = closed ? p.count : p.count - 1
        let lengths = (0..<legs).map { (p[($0 + 1) % p.count] - p[$0]).length }
        let total = lengths.reduce(0, +)
        var poses: [SimPose] = []
        var yaw = 0.0, pitch = 0.0
        for k in 0..<Int(seconds * rate) {
            let t = Double(k) / rate
            var s = t * speed
            if closed { s = s.truncatingRemainder(dividingBy: total) } else {
                s = s.truncatingRemainder(dividingBy: 2 * total)
                if s >= total { s = 2 * total - s }
            }
            var leg = 0
            while leg < legs - 1 && s > lengths[leg] { s -= lengths[leg]; leg += 1 }
            let direction = (p[(leg + 1) % p.count] - p[leg]).normalized
            var camera = p[leg] + direction * s
            camera.y = 1.45 + 0.12 * sin(2 * .pi * t / 7 + phase)
            let heading = atan2(direction.x, direction.z)
            var wantedYaw: Double
            var wantedPitch = (4 + 44 * sin(2 * .pi * t / 6.5 + phase)) * .pi / 180
            switch look {
            case .left: wantedYaw = heading + .pi / 2 + 0.6 * sin(2 * .pi * t / 9 + phase)
            case .right: wantedYaw = heading - .pi / 2 + 0.6 * sin(2 * .pi * t / 9 + phase)
            case .ahead: wantedYaw = heading + 1.25 * sin(2 * .pi * t / 8 + phase)
            case .at(let target):
                let g = target - camera
                wantedYaw = atan2(g.x, g.z) + 0.45 * sin(2 * .pi * t / 7 + phase)
                wantedPitch = atan2(g.y, (g.x * g.x + g.z * g.z).squareRoot()) + 0.4 * sin(2 * .pi * t / 5 + phase)
            }
            if k == 0 { yaw = wantedYaw; pitch = wantedPitch }
            let most = 75 * Double.pi / 180 / rate
            var turn = (wantedYaw - yaw).truncatingRemainder(dividingBy: 2 * .pi)
            if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
            yaw += max(-most, min(most, turn))
            pitch += max(-most, min(most, wantedPitch - pitch))
            poses.append(SimPose(camera: camera, yaw: yaw, pitch: pitch))
        }
        return poses
    }

    /// Around a room, `inset` from the walls.
    static func orbit(_ w: Double, _ l: Double, inset i: Double, seconds: Double, speed: Double = 0.42,
                      look: Look, phase: Double, reversed: Bool = false) -> [SimPose] {
        let corners = [(i, i), (w - i, i), (w - i, l - i), (i, l - i)]
        return path(reversed ? corners.reversed() : corners, closed: true, seconds: seconds, speed: speed, look: look, phase: phase)
    }
}

/// How far the phone's reported position is off, over time.
struct SimDrift {
    var shift = Vec3.zero
    var degrees = 0.0

    static func fixed(_ x: Double, _ z: Double, degrees: Double = 0) -> (Double) -> SimDrift {
        { _ in SimDrift(shift: Vec3(x, 0, z), degrees: degrees) }
    }
    static func growing(_ x: Double, _ z: Double, degrees: Double = 0, over seconds: Double) -> (Double) -> SimDrift {
        { t in let a = min(1, t / seconds); return SimDrift(shift: Vec3(x * a, 0, z * a), degrees: degrees * a) }
    }
    static func jump(_ x: Double, _ z: Double, at time: Double) -> (Double) -> SimDrift {
        { t in t < time ? SimDrift() : SimDrift(shift: Vec3(x, 0, z)) }
    }
}

/// One simulated depth frame, as the app would report it.
struct SimFrame {
    var isAfterJump = false
    var time = 0.0
    /// Reported positions and how far each is from the truth.
    var points: [Float] = []
    var errors: [Float] = []
    var glance: DepthGlance
}

enum SimSensor {
    private static let width = 96, height = 128, focal = 100.0 // every second pixel of a 192 x 256 depth image

    /// LiDAR noise: 3 mm + 2.5 mm/m smooth error per frame, 2 mm + 1 mm/m per pixel, 0.3 % range error per frame,
    /// mixed pixels at edges, nothing at grazing angles. Pose: jitter, slow wander and `drift`.
    static func record(_ scene: SimScene, _ walk: [SimPose], range: Double, drift: ((Double) -> SimDrift)?, pivot: Vec3,
                       seed: Int, noise: Double = 1, start: Double = 0) -> [SimFrame] {
        var random = SimRandom(seed: seed)
        let phases = (0..<12).map { _ in random.uniform() * 6.28318 }
        let slow = 25 + 20 * random.uniform(), fast = 10 + 9 * random.uniform()
        let wander = noise > 1 ? 0.012 : 0.008
        let gx = 7, gy = 9
        let traced = parallelMap(walk.count) { trace(scene, walk[$0], frame: $0, range: range) }
        var frames: [SimFrame] = []
        for (k, pose) in walk.enumerated() {
            let t = Double(k) / SimWalk.rate
            let (depth, facing) = traced[k]
            let smooth = (0..<(gx * gy)).map { _ in random.normal() }
            let scale = 1 + 0.003 * random.normal()
            let d = drift?(t) ?? SimDrift()
            func wave(_ i: Int, _ period: Double) -> Double { sin(6.28318 * t / period + phases[i]) }
            let swayX: Double = 0.7 * wave(0, slow) + 0.3 * wave(1, fast)
            let swayZ: Double = 0.7 * wave(2, slow) + 0.3 * wave(3, fast)
            let sway = Vec3(swayX, 0.5 * wave(4, slow), swayZ) * wander
            let swayYaw = wander / 0.008 * 0.12 * Double.pi / 180 * wave(5, slow)
            let yaw = d.degrees * Double.pi / 180 + swayYaw + 0.0007 * random.normal()
            let jitter = Vec3(0.002 * random.normal(), 0.002 * random.normal(), 0.002 * random.normal())
            let motion = Motion(yaw: yaw, shift: d.shift + sway + jitter, pivot: pivot)
            let camera = motion.point(pose.camera)
            let forward = motion.direction(pose.forward), right = motion.direction(pose.right), up = motion.direction(pose.up)

            var frame = SimFrame(glance: glance(depth, scale, camera, right, up, forward, &random))
            frame.time = start + t
            if let drift, k > 0 { frame.isAfterJump = (d.shift - drift(t - 1 / SimWalk.rate).shift).length > 0.03 }
            for v in 0..<height {
                for u in 0..<width {
                    let q = v * width + u
                    var z = depth[q]
                    if z <= 0 || facing[q] < 0.22 { continue }
                    // Edges: the largest depth step to a neighbour decides.
                    var step = 0.0, other = 0.0
                    func compare(_ n: Int) {
                        if abs(depth[n] - depth[q]) > step { step = abs(depth[n] - depth[q]); other = depth[n] }
                    }
                    if u + 1 < width { compare(q + 1) }
                    if v + 1 < height { compare(q + width) }
                    if u > 0 { compare(q - 1) }
                    if v > 0 { compare(q - width) }
                    if step > 0.06 + 0.03 * z {
                        if random.uniform() < 0.8 || other <= 0 { continue }
                        z += random.uniform() * (other - z)
                    }
                    let fx = Double(u) / Double(width - 1) * Double(gx - 1), fy = Double(v) / Double(height - 1) * Double(gy - 1)
                    let ix = min(gx - 2, Int(fx)), iy = min(gy - 2, Int(fy))
                    let a = fx - Double(ix), b = fy - Double(iy)
                    let corner = iy * gx + ix
                    let top = smooth[corner] * (1 - a) + smooth[corner + 1] * a
                    let bottom = smooth[corner + gx] * (1 - a) + smooth[corner + gx + 1] * a
                    let low = top * (1 - b) + bottom * b
                    var measured = z * scale + noise * (0.003 + 0.0025 * z) * low * 1.4
                    measured += noise * (0.002 + 0.001 * z) * random.normal()
                    if noise > 1 { measured += 0.006 * z }
                    if measured < 0.2 || measured > range { continue }
                    let (x, y) = ray(u, v, frame: k)
                    let truth = pose.camera + (pose.forward + pose.right * x + pose.up * y) * measured
                    let reported = camera + (forward + right * x + up * y) * measured
                    let e = reported - truth
                    frame.points.append(Float(reported.x))
                    frame.points.append(Float(reported.y))
                    frame.points.append(Float(reported.z))
                    frame.errors.append(Float(e.x))
                    frame.errors.append(Float(e.y))
                    frame.errors.append(Float(e.z))
                }
            }
            frames.append(frame)
        }
        return frames
    }

    /// Direction of a pixel. The sampled pixels alternate from frame to frame.
    private static func ray(_ u: Int, _ v: Int, frame k: Int) -> (Double, Double) {
        let x = (Double(u) + 0.25 + 0.5 * Double(k & 1) - Double(width) / 2) / focal
        let y = -(Double(v) + 0.25 + 0.5 * Double((k >> 1) & 1) - Double(height) / 2) / focal
        return (x, y)
    }

    private static func trace(_ scene: SimScene, _ pose: SimPose, frame k: Int, range: Double) -> (depth: [Double], facing: [Double]) {
        var depth = [Double](repeating: 0, count: width * height)
        var facing = depth
        for v in 0..<height {
            for u in 0..<width {
                let (x, y) = ray(u, v, frame: k)
                let d = pose.forward + pose.right * x + pose.up * y
                var best = range * 1.6
                var normal: Vec3?
                for s in scene.solids {
                    if let h = s.hit(pose.camera, d, limit: best) { best = h.t; normal = h.normal }
                }
                guard let normal else { continue }
                depth[v * width + u] = best
                facing[v * width + u] = abs(normal.dot(d)) / d.length
            }
        }
        return (depth, facing)
    }

    /// Nearest depth per block of 2 x 2 traced pixels.
    private static func glance(_ depth: [Double], _ scale: Double, _ camera: Vec3, _ right: Vec3, _ up: Vec3, _ forward: Vec3,
                               _ random: inout SimRandom) -> DepthGlance {
        let w = width / 2, h = height / 2
        var blocks = [UInt16](repeating: 0, count: w * h)
        for v in 0..<h {
            for u in 0..<w {
                var nearest = Double.infinity
                for q in [2 * v * width + 2 * u, 2 * v * width + 2 * u + 1, (2 * v + 1) * width + 2 * u, (2 * v + 1) * width + 2 * u + 1] {
                    nearest = min(nearest, depth[q] > 0 ? depth[q] * scale + 0.004 * random.normal() : 0)
                }
                blocks[v * w + u] = UInt16(max(0, min(65_535, nearest * 1000)))
            }
        }
        return DepthGlance(blocks: blocks, width: w, height: h,
                           view: DepthView(camera: camera, forward: forward, right: right, up: up,
                                           fx: focal / 2, fy: focal / 2, cx: Double(w) / 2, cy: Double(h) / 2))
    }
}
