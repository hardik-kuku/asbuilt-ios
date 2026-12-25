import Foundation

/// A small copy of one depth frame: the nearest depth in each block of pixels, and where the phone was.
/// Enough to ask later "did the phone look right through this spot?".
public struct DepthGlance: Sendable {
    /// Depth pixels per block side.
    static let block = 4

    let width: Int
    let height: Int
    /// Distance along the viewing direction in millimetres; 0 = unknown.
    let depth: [UInt16]
    let view: DepthView

    /// - Parameters:
    ///   - depth: metres along the viewing direction, row by row.
    ///   - confidence: 0 low, 1 medium, 2 high (ARKit). Low-confidence pixels may still hide something,
    ///     so they count as "something is there", but a block needs half of its pixels at medium or better.
    ///   - fx, fy, cx, cy: camera intrinsics in depth pixels (first pixel centre at 0.5).
    ///   - camera, right, up, forward: phone position and axes in the capture frame.
    public init(depth: [Float], confidence: [UInt8], width: Int, height: Int,
                fx: Double, fy: Double, cx: Double, cy: Double,
                camera: Vec3, right: Vec3, up: Vec3, forward: Vec3) {
        let b = DepthGlance.block
        let w = width / b, h = height / b
        var blocks = [UInt16](repeating: 0, count: w * h)
        if depth.count >= width * height && confidence.count >= width * height {
            for v in 0..<h {
                for u in 0..<w {
                    var nearest = Float.infinity
                    var usable = 0
                    for y in (v * b)..<(v * b + b) {
                        for x in (u * b)..<(u * b + b) {
                            let d = depth[y * width + x]
                            guard d.isFinite, d > 0 else { continue }
                            nearest = min(nearest, d)
                            if confidence[y * width + x] >= 1 { usable += 1 }
                        }
                    }
                    if 2 * usable >= b * b { blocks[v * w + u] = UInt16(max(1, min(65_535, nearest * 1000))) }
                }
            }
        }
        self.init(blocks: blocks, width: w, height: h,
                  view: DepthView(camera: camera, forward: forward, right: right, up: up,
                                  fx: fx / Double(b), fy: fy / Double(b), cx: cx / Double(b), cy: cy / Double(b)))
    }

    /// `blocks` in millimetres; `view` intrinsics in blocks.
    init(blocks: [UInt16], width: Int, height: Int, view: DepthView) {
        self.depth = blocks
        self.width = width
        self.height = height
        self.view = view
    }

    /// Phone position when the frame was taken.
    public var camera: Vec3 { view.camera }
}

/// Phone position, axes and intrinsics of one remembered depth frame.
struct DepthView: Sendable {
    var camera: Vec3
    var forward: Vec3
    var right: Vec3
    var up: Vec3
    let fx: Double, fy: Double, cx: Double, cy: Double
    /// Where its blocks start in `DepthMemory`.
    var first = 0

    func moved(by m: Motion) -> DepthView {
        var v = self
        v.camera = m.point(camera)
        v.forward = m.direction(forward)
        v.right = m.direction(right)
        v.up = m.direction(up)
        return v
    }

    /// Could this frame have seen anything inside a ball?
    func mayReach(_ center: Vec3, radius: Double, sight: Double) -> Bool {
        let d = center - camera
        return d.length <= sight + radius && d.dot(forward) >= -radius
    }
}

/// The remembered depth frames of a scan, in one block of memory. All frames have the same size.
struct DepthMemory {
    /// Depth sensors do not see farther than this (metres).
    let sight: Double
    private var width = 0
    private var height = 0
    private var depth: [UInt16] = []

    init(sight: Double) { self.sight = sight }

    /// Keeps a frame and returns its view, or nil when its size does not fit the others.
    mutating func store(_ g: DepthGlance) -> DepthView? {
        if depth.isEmpty {
            width = g.width
            height = g.height
        }
        guard g.width == width, g.height == height, g.depth.count == width * height, width > 2, height > 2 else { return nil }
        var v = g.view
        v.first = depth.count
        depth.append(contentsOf: g.depth)
        return v
    }

    private enum Look { case notInView, onSurface, through, hidden }

    /// What one frame says about a surface at `p` facing `n`.
    private func look(_ v: DepthView, _ p: Vec3, _ n: Vec3) -> Look {
        let q = p - v.camera
        let z = q.dot(v.forward)
        if z < 0.35 || z > sight { return .notInView }
        if -q.dot(n) < 0.35 * q.length { return .notInView } // seen edge-on or from behind
        let u = Int((q.dot(v.right) / z * v.fx + v.cx).rounded(.down))
        let w = Int((-q.dot(v.up) / z * v.fy + v.cy).rounded(.down))
        if u < 1 || w < 1 || u >= width - 1 || w >= height - 1 { return .notInView }
        let tolerance = 0.07 + 0.015 * z
        var allBehind = true
        var onSurface = false
        for row in (w - 1)...(w + 1) {
            for column in (u - 1)...(u + 1) {
                let raw = depth[v.first + row * width + column]
                if raw == 0 { allBehind = false; continue }
                let d = Double(raw) / 1000
                if d < z + tolerance { allBehind = false }
                if abs(d - z) < tolerance { onSurface = true }
            }
        }
        return allBehind ? .through : (onSurface ? .onSurface : .hidden)
    }

    /// True when frames that should have seen a surface at `p` facing `n` looked through it instead.
    func lookedThrough(_ views: [DepthView], _ p: Vec3, _ n: Vec3) -> Bool {
        var through = 0, supporting = 0
        for (i, v) in views.enumerated() {
            let left = views.count - i
            if through + left < 3 || through + left <= 2 * supporting { return false }
            switch look(v, p, n) {
            case .through: through += 1
            case .onSurface: supporting += 1
            case .notInView, .hidden: break
            }
        }
        return through >= 3 && through > 2 * supporting
    }
}
