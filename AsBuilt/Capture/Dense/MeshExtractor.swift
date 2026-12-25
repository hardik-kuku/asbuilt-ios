import ARKit
import AsBuiltCore

/// ARKit scene-reconstruction mesh anchors → one world-space Mesh (Y up) with face classes.
enum MeshExtractor {
    static func mesh(from anchors: [ARAnchor]) -> Mesh {
        var pos = [Float](), idx = [UInt32](), cls = [UInt8]()
        for case let a as ARMeshAnchor in anchors {
            let g = a.geometry, t = a.transform
            let base = UInt32(pos.count / 3)
            let v = g.vertices, vp = v.buffer.contents()
            pos.reserveCapacity(pos.count + v.count * 3)
            for i in 0..<v.count {
                let o = v.offset + v.stride * i
                let p = SIMD4<Float>(vp.load(fromByteOffset: o, as: Float.self),
                                     vp.load(fromByteOffset: o + 4, as: Float.self),
                                     vp.load(fromByteOffset: o + 8, as: Float.self), 1)
                let w = t * p
                pos.append(w.x); pos.append(w.y); pos.append(w.z)
            }
            let f = g.faces, fp = f.buffer.contents()
            let n = f.count * f.indexCountPerPrimitive
            for i in 0..<n {
                let ix = f.bytesPerIndex == 4 ? fp.load(fromByteOffset: i * 4, as: UInt32.self)
                                              : UInt32(fp.load(fromByteOffset: i * 2, as: UInt16.self))
                idx.append(base + ix)
            }
            if let c = g.classification {
                let cp = c.buffer.contents()
                for i in 0..<f.count { cls.append(cp.load(fromByteOffset: c.offset + c.stride * i, as: UInt8.self)) }
            } else {
                cls.append(contentsOf: [UInt8](repeating: 0, count: f.count))
            }
        }
        return Mesh(positions: pos, indices: idx, faceClasses: cls)
    }
}
