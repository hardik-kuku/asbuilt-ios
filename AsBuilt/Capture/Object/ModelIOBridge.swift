import Foundation
import ModelIO
import SceneKit
import SceneKit.ModelIO
import AsBuiltCore

/// USDZ (photogrammetry result) → Mesh → mesh.bin + fused.ply (surface sampled every 1 mm).
enum ModelIOBridge {
    static func mesh(fromUSDZ url: URL) throws -> Mesh {
        let asset = MDLAsset.canImportFileExtension("usdz") ? MDLAsset(url: url) : MDLAsset(scnScene: try SCNScene(url: url))
        var pos = [Float](), idx = [UInt32]()
        func visit(_ obj: MDLObject) {
            if let m = obj as? MDLMesh,
               let attr = m.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) {
                let t = MDLTransform.globalTransform(with: obj, atTime: 0)
                let base = UInt32(pos.count / 3)
                for i in 0..<m.vertexCount {
                    let p = (attr.dataStart + i * attr.stride).assumingMemoryBound(to: Float.self)
                    let w = t * SIMD4<Float>(p[0], p[1], p[2], 1)
                    pos.append(w.x); pos.append(w.y); pos.append(w.z)
                }
                for case let sm as MDLSubmesh in m.submeshes ?? [] where sm.geometryType == .triangles {
                    let map = sm.indexBuffer(asIndexType: .uInt32).map()
                    let p = map.bytes.assumingMemoryBound(to: UInt32.self)
                    for i in 0..<sm.indexCount { idx.append(base + p[i]) }
                }
            }
            for c in obj.children.objects { visit(c) }
        }
        for i in 0..<asset.count { visit(asset.object(at: i)) }
        guard !idx.isEmpty else { throw FormatError.empty("model mesh") }
        return Mesh(positions: pos, indices: idx)
    }

    /// Returns the number of points and what the mesh is fit for.
    static func convert(usdz: URL, dir: URL) throws -> (points: Int, check: MeshCheck) {
        let mesh = try mesh(fromUSDZ: usdz)
        try MeshIO.encode(mesh).write(to: dir.appendingPathComponent("mesh.bin"))
        let cloud = mesh.sampleSurface(spacing: 0.001)
        try PLY.pointCloud(cloud).write(to: dir.appendingPathComponent("fused.ply"))
        return (points: cloud.count, check: MeshCheck.check(mesh))
    }
}
