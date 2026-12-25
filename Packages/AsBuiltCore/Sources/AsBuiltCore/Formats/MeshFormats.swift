import Foundation

/// Wavefront OBJ (Y up, metres). Faces grouped by surface class when known
/// (wall / floor / ceiling / door / window ...). Blender, SketchUp, 3ds Max, Rhino, Revit (via import).
public enum OBJ {
    public static func mesh(_ mesh: Mesh, name: String = "scan") -> Data {
        var t = DecimalText(capacity: mesh.vertexCount * 32 + mesh.triangleCount * 28 + 128)
        t.text("# Enhcept AsBuilt - units: metres, Y up\n")
        t.text("o \(name)\n")
        for i in 0..<mesh.vertexCount {
            t.text("v ")
            t.fixed(Double(mesh.positions[3 * i]), decimals: 5); t.space()
            t.fixed(Double(mesh.positions[3 * i + 1]), decimals: 5); t.space()
            t.fixed(Double(mesh.positions[3 * i + 2]), decimals: 5); t.newline()
        }
        func face(_ f: Int) {
            t.text("f ")
            t.int(Int(mesh.indices[3 * f]) + 1); t.space()
            t.int(Int(mesh.indices[3 * f + 1]) + 1); t.space()
            t.int(Int(mesh.indices[3 * f + 2]) + 1); t.newline()
        }
        if mesh.faceClasses.count == mesh.triangleCount, mesh.triangleCount > 0 {
            var groups: [String: [Int]] = [:]
            for f in 0..<mesh.triangleCount {
                let name = MeshClass(rawValue: mesh.faceClasses[f])?.name ?? "other"
                groups[name, default: []].append(f)
            }
            for name in groups.keys.sorted() {
                t.text("g \(name)\n")
                for f in groups[name] ?? [] { face(f) }
            }
        } else {
            for f in 0..<mesh.triangleCount { face(f) }
        }
        return t.data
    }
}

/// Binary STL (Z up, millimetres) - 3D printing, CNC, Fusion 360, SolidWorks.
/// STL has no unit field, and print and CAD programs read its numbers as millimetres.
public enum STL {
    public static func binary(_ mesh: Mesh, zUp: Bool = true) -> Data {
        let n = mesh.triangleCount
        var w = ByteWriter(capacity: 84 + n * 50)
        w.fixedASCII("Enhcept AsBuilt binary STL, millimetres", length: 80)
        w.u32(UInt32(clamping: n))
        for t in 0..<n {
            var a = Vec3.zero, b = Vec3.zero, c = Vec3.zero
            if let (ia, ib, ic) = mesh.triangle(t) {
                a = mesh.vertex(ia)
                b = mesh.vertex(ib)
                c = mesh.vertex(ic)
            }
            if zUp {
                a = a.zUp
                b = b.zUp
                c = c.zUp
            }
            let normal = (b - a).cross(c - a).normalized
            for v in [normal, a * 1000, b * 1000, c * 1000] {
                w.f32(Float(v.x))
                w.f32(Float(v.y))
                w.f32(Float(v.z))
            }
            w.u16(0)
        }
        return w.data
    }
}

/// glTF 2.0 binary (.glb), Y up, metres. Web, Blender, three.js, AECO Viewer, Windows 3D Viewer.
public enum GLB {
    public static func mesh(_ mesh: Mesh) throws -> Data {
        guard !mesh.isEmpty else { throw FormatError.empty("mesh") }
        return try build(positions: mesh.positions, colorsRGBA: nil, indices: mesh.indices, mode: 4)
    }

    public static func points(_ cloud: PointCloud, maxPoints: Int = 5_000_000) throws -> Data {
        guard !cloud.isEmpty else { throw FormatError.empty("point cloud") }
        let c = cloud.subsampled(maxPoints: maxPoints)
        // glTF wants linear vertex colours; photo colours are sRGB. 16 bits, or dark areas would lose their steps.
        let linear = (0...255).map { (v: Int) -> UInt16 in
            let s = Double(v) / 255
            return UInt16(((s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)) * 65535).rounded())
        }
        var rgba = [UInt16]()
        rgba.reserveCapacity(c.count * 4)
        for i in 0..<c.count {
            for k in 0..<3 { rgba.append(linear[Int(c.colors[3 * i + k])]) }
            rgba.append(65535)
        }
        return try build(positions: c.positions, colorsRGBA: rgba, indices: nil, mode: 0)
    }

    static func build(positions: [Float], colorsRGBA: [UInt16]?, indices: [UInt32]?, mode: Int) throws -> Data {
        let vertexCount = positions.count / 3
        guard vertexCount > 0 else { throw FormatError.empty("geometry") }

        var bin = ByteWriter(capacity: positions.count * 4 + (colorsRGBA?.count ?? 0) * 2 + (indices?.count ?? 0) * 4)
        var minP: [Double] = [Double.infinity, Double.infinity, Double.infinity]
        var maxP: [Double] = [-Double.infinity, -Double.infinity, -Double.infinity]
        for i in 0..<(vertexCount * 3) {
            let v = Double(positions[i])
            let k = i % 3
            if v < minP[k] { minP[k] = v }
            if v > maxP[k] { maxP[k] = v }
            bin.f32(positions[i])
        }

        var bufferViews: [[String: Any]] = [
            ["buffer": 0, "byteOffset": 0, "byteLength": vertexCount * 12, "target": 34962]
        ]
        var accessors: [[String: Any]] = [
            ["bufferView": 0, "componentType": 5126, "count": vertexCount, "type": "VEC3", "min": minP, "max": maxP]
        ]
        var attributes: [String: Any] = ["POSITION": 0]

        if let colors = colorsRGBA, colors.count == vertexCount * 4 {
            let offset = bin.count
            for v in colors { bin.u16(v) }
            bufferViews.append(["buffer": 0, "byteOffset": offset, "byteLength": colors.count * 2, "target": 34962])
            accessors.append(["bufferView": bufferViews.count - 1, "componentType": 5123, "normalized": true,
                              "count": vertexCount, "type": "VEC4"])
            attributes["COLOR_0"] = accessors.count - 1
        }

        var primitive: [String: Any] = ["attributes": attributes, "mode": mode]
        if let indices, !indices.isEmpty {
            bin.pad(toMultipleOf: 4)
            let offset = bin.count
            for i in indices { bin.u32(i) }
            bufferViews.append(["buffer": 0, "byteOffset": offset, "byteLength": indices.count * 4, "target": 34963])
            accessors.append(["bufferView": bufferViews.count - 1, "componentType": 5125,
                              "count": indices.count, "type": "SCALAR"])
            primitive["indices"] = accessors.count - 1
        }
        bin.pad(toMultipleOf: 4)

        let json: [String: Any] = [
            "asset": ["version": "2.0", "generator": "Enhcept AsBuilt"],
            "scene": 0,
            "scenes": [["nodes": [0]]],
            "nodes": [["mesh": 0, "name": "scan"]],
            "meshes": [["primitives": [primitive]]],
            "buffers": [["byteLength": bin.count]],
            "bufferViews": bufferViews,
            "accessors": accessors
        ]
        var jsonBytes = [UInt8](try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]))
        while jsonBytes.count % 4 != 0 { jsonBytes.append(0x20) }

        var out = ByteWriter(capacity: 28 + jsonBytes.count + bin.count)
        out.u32(0x4654_6C67) // "glTF"
        out.u32(2)
        out.u32(UInt32(12 + 8 + jsonBytes.count + 8 + bin.count))
        out.u32(UInt32(jsonBytes.count))
        out.u32(0x4E4F_534A) // "JSON"
        out.append(jsonBytes)
        out.u32(UInt32(bin.count))
        out.u32(0x004E_4942) // "BIN"
        out.append(bin.bytes)
        return out.data
    }
}
