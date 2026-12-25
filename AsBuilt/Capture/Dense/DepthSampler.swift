import ARKit
import AsBuiltCore
import simd

/// A copy of one LiDAR frame (depth, confidence, colour at depth resolution) so the ARFrame is released at once.
struct DepthSample: Sendable {
    /// Seconds, on the clock of the camera frames.
    var time: TimeInterval
    var width: Int, height: Int
    var depth: [Float32]
    var confidence: [UInt8]
    var rgb: [UInt8]
    var fx: Float, fy: Float, cx: Float, cy: Float, sx: Float, sy: Float
    var transform: simd_float4x4
}

enum DepthSampler {
    static func capture(_ frame: ARFrame) -> DepthSample? {
        // RoomPlan runs the session with its own settings, so take whichever depth it delivers.
        guard let sd = frame.sceneDepth ?? frame.smoothedSceneDepth, let cm = sd.confidenceMap else { return nil }
        let dm = sd.depthMap, img = frame.capturedImage
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm)
        guard CVPixelBufferGetPlaneCount(img) >= 2, w > 0, h > 0 else { return nil }
        CVPixelBufferLockBaseAddress(dm, .readOnly); CVPixelBufferLockBaseAddress(cm, .readOnly); CVPixelBufferLockBaseAddress(img, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dm, .readOnly); CVPixelBufferUnlockBaseAddress(cm, .readOnly); CVPixelBufferUnlockBaseAddress(img, .readOnly) }
        guard let dB = CVPixelBufferGetBaseAddress(dm), let cB = CVPixelBufferGetBaseAddress(cm),
              let yB = CVPixelBufferGetBaseAddressOfPlane(img, 0), let uvB = CVPixelBufferGetBaseAddressOfPlane(img, 1) else { return nil }
        let dBpr = CVPixelBufferGetBytesPerRow(dm), cBpr = CVPixelBufferGetBytesPerRow(cm)
        let yBpr = CVPixelBufferGetBytesPerRowOfPlane(img, 0), uvBpr = CVPixelBufferGetBytesPerRowOfPlane(img, 1)
        let iw = CVPixelBufferGetWidthOfPlane(img, 0), ih = CVPixelBufferGetHeightOfPlane(img, 0)
        let sx = Float(iw) / Float(w), sy = Float(ih) / Float(h)
        var depth = [Float32](repeating: 0, count: w * h), conf = [UInt8](repeating: 0, count: w * h)
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        let y8 = yB.assumingMemoryBound(to: UInt8.self), uv8 = uvB.assumingMemoryBound(to: UInt8.self)
        for v in 0..<h {
            let dRow = (dB + v * dBpr).assumingMemoryBound(to: Float32.self)
            let cRow = (cB + v * cBpr).assumingMemoryBound(to: UInt8.self)
            let py = min(ih - 1, Int((Float(v) + 0.5) * sy))
            for u in 0..<w {
                let i = v * w + u
                depth[i] = dRow[u]; conf[i] = cRow[u]
                let px = min(iw - 1, Int((Float(u) + 0.5) * sx))
                let Y = Float(y8[py * yBpr + px])
                let o = (py / 2) * uvBpr + (px / 2) * 2
                let cb = Float(uv8[o]) - 128, cr = Float(uv8[o + 1]) - 128
                rgb[3 * i] = clamp8(Y + 1.402 * cr)
                rgb[3 * i + 1] = clamp8(Y - 0.344136 * cb - 0.714136 * cr)
                rgb[3 * i + 2] = clamp8(Y + 1.772 * cb)
            }
        }
        let K = frame.camera.intrinsics
        return DepthSample(time: frame.timestamp, width: w, height: h, depth: depth, confidence: conf, rgb: rgb,
                           fx: K[0][0], fy: K[1][1], cx: K[2][0], cy: K[2][1], sx: sx, sy: sy,
                           transform: frame.camera.transform)
    }

    /// High-confidence pixels only, unprojected to world space (ARKit, Y up, metres). `step` 2 uses every second row and column.
    static func points(_ s: DepthSample, maxDepth: Float, minDepth: Float = 0.2, every step: Int = 1) -> (xyz: [Float], rgb: [UInt8]) {
        var xyz = [Float](), rgb = [UInt8]()
        let most = s.width * s.height * 3 / (step * step)
        xyz.reserveCapacity(most); rgb.reserveCapacity(most)
        let high = UInt8(ARConfidenceLevel.high.rawValue)
        for v in stride(from: 0, to: s.height, by: step) {
            for u in stride(from: 0, to: s.width, by: step) {
                let i = v * s.width + u
                let d = s.depth[i]
                guard s.confidence[i] >= high, d >= minDepth, d <= maxDepth, d.isFinite else { continue }
                let cam = SIMD4<Float>(((Float(u) + 0.5) * s.sx - s.cx) / s.fx * d,
                                       -((Float(v) + 0.5) * s.sy - s.cy) / s.fy * d, -d, 1)
                let w = s.transform * cam
                xyz.append(w.x); xyz.append(w.y); xyz.append(w.z)
                rgb.append(s.rgb[3 * i]); rgb.append(s.rgb[3 * i + 1]); rgb.append(s.rgb[3 * i + 2])
            }
        }
        return (xyz, rgb)
    }

    /// A small copy of the frame, kept to ask later whether the phone looked right through a surface.
    static func glance(_ s: DepthSample) -> DepthGlance {
        func v(_ c: SIMD4<Float>) -> Vec3 { Vec3(Double(c.x), Double(c.y), Double(c.z)) }
        let t = s.transform
        return DepthGlance(depth: s.depth, confidence: s.confidence, width: s.width, height: s.height,
                           fx: Double(s.fx / s.sx), fy: Double(s.fy / s.sy), cx: Double(s.cx / s.sx), cy: Double(s.cy / s.sy),
                           camera: v(t.columns.3), right: v(t.columns.0), up: v(t.columns.1), forward: v(-t.columns.2))
    }

    private static func clamp8(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v))) }
}
