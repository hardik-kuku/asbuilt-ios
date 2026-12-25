import Foundation

/// PLY (binary little-endian). Used as the app's own point cloud file and as an export
/// (CloudCompare, MeshLab, Blender, Recap, AECO Viewer...).
public enum PLY {
    public static func pointCloud(_ cloud: PointCloud, zUp: Bool = false, comment: String = "Enhcept AsBuilt") -> Data {
        let n = cloud.count
        let header = "ply\n"
            + "format binary_little_endian 1.0\n"
            + "comment \(comment)\n"
            + "comment units metres, \(zUp ? "Z up" : "Y up (ARKit)")\n"
            + "element vertex \(n)\n"
            + "property float x\nproperty float y\nproperty float z\n"
            + "property uchar red\nproperty uchar green\nproperty uchar blue\n"
            + "end_header\n"
        var w = ByteWriter(capacity: header.utf8.count + n * 15)
        w.ascii(header)
        for i in 0..<n {
            var x = cloud.positions[3 * i], y = cloud.positions[3 * i + 1], z = cloud.positions[3 * i + 2]
            if zUp { (x, y, z) = (x, -z, y) }
            w.f32(x)
            w.f32(y)
            w.f32(z)
            w.u8(cloud.colors[3 * i])
            w.u8(cloud.colors[3 * i + 1])
            w.u8(cloud.colors[3 * i + 2])
        }
        return w.data
    }

    public static func mesh(_ mesh: Mesh, zUp: Bool = true, comment: String = "Enhcept AsBuilt") -> Data {
        let nv = mesh.vertexCount, nf = mesh.triangleCount
        let header = "ply\n"
            + "format binary_little_endian 1.0\n"
            + "comment \(comment)\n"
            + "comment units metres, \(zUp ? "Z up" : "Y up (ARKit)")\n"
            + "element vertex \(nv)\n"
            + "property float x\nproperty float y\nproperty float z\n"
            + "element face \(nf)\n"
            + "property list uchar int vertex_indices\n"
            + "end_header\n"
        var w = ByteWriter(capacity: header.utf8.count + nv * 12 + nf * 13)
        w.ascii(header)
        for i in 0..<nv {
            var x = mesh.positions[3 * i], y = mesh.positions[3 * i + 1], z = mesh.positions[3 * i + 2]
            if zUp { (x, y, z) = (x, -z, y) }
            w.f32(x)
            w.f32(y)
            w.f32(z)
        }
        for t in 0..<nf {
            w.u8(3)
            w.i32(Int32(truncatingIfNeeded: mesh.indices[3 * t]))
            w.i32(Int32(truncatingIfNeeded: mesh.indices[3 * t + 1]))
            w.i32(Int32(truncatingIfNeeded: mesh.indices[3 * t + 2]))
        }
        return w.data
    }

    private enum PType {
        case i8, u8, i16, u16, i32, u32, f32, f64

        init?(_ name: String) {
            switch name {
            case "char", "int8": self = .i8
            case "uchar", "uint8": self = .u8
            case "short", "int16": self = .i16
            case "ushort", "uint16": self = .u16
            case "int", "int32": self = .i32
            case "uint", "uint32": self = .u32
            case "float", "float32": self = .f32
            case "double", "float64": self = .f64
            default: return nil
            }
        }

        var size: Int {
            switch self {
            case .i8, .u8: return 1
            case .i16, .u16: return 2
            case .i32, .u32, .f32: return 4
            case .f64: return 8
            }
        }

        func read(_ b: UnsafeRawBufferPointer, _ o: Int) -> Double {
            switch self {
            case .i8: return Double(Int8(bitPattern: b[o]))
            case .u8: return Double(b[o])
            case .i16: return Double(Int16(littleEndian: b.loadUnaligned(fromByteOffset: o, as: Int16.self)))
            case .u16: return Double(UInt16(littleEndian: b.loadUnaligned(fromByteOffset: o, as: UInt16.self)))
            case .i32: return Double(Int32(littleEndian: b.loadUnaligned(fromByteOffset: o, as: Int32.self)))
            case .u32: return Double(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
            case .f32: return Double(Float(bitPattern: UInt32(littleEndian: b.loadUnaligned(fromByteOffset: o, as: UInt32.self))))
            case .f64: return Double(bitPattern: UInt64(littleEndian: b.loadUnaligned(fromByteOffset: o, as: UInt64.self)))
            }
        }
    }

    /// Reads the vertex block of a binary little-endian PLY (x, y, z and optional red/green/blue).
    /// Pass `maxPoints` for a display-only sampling of the file. Default decoding retains every vertex.
    public static func readPointCloud(_ data: Data, maxPoints: Int? = nil) throws -> PointCloud {
        try data.withUnsafeBytes { b in
            try decodePoints(b, maxPoints: maxPoints)
        }
    }

    private static func decodePoints(_ b: UnsafeRawBufferPointer, maxPoints: Int?) throws -> PointCloud {
        guard b.count > 10, b[0] == 0x70, b[1] == 0x6C, b[2] == 0x79 else { throw FormatError.notPLY }

        let marker = Array("end_header".utf8)
        var headerEnd = -1
        let limit = min(b.count - marker.count, 65_536)
        var i = 0
        while i <= limit {
            if b[i] == marker[0], Array(b[i..<(i + marker.count)]) == marker {
                headerEnd = i + marker.count
                break
            }
            i += 1
        }
        guard headerEnd > 0 else { throw FormatError.notPLY }
        if headerEnd < b.count, b[headerEnd] == 13 { headerEnd += 1 }
        if headerEnd < b.count, b[headerEnd] == 10 { headerEnd += 1 }

        let header = String(decoding: b[0..<headerEnd], as: UTF8.self)
        var format = ""
        var vertexCount = 0
        var props: [(name: String, type: PType)] = []
        var inVertex = false
        var sawVertex = false
        for line in header.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = line.split(separator: " ").map(String.init)
            guard let first = parts.first else { continue }
            switch first {
            case "format":
                format = parts.count > 1 ? parts[1] : ""
            case "element":
                if parts.count >= 3, parts[1] == "vertex" {
                    vertexCount = Int(parts[2]) ?? 0
                    inVertex = true
                    sawVertex = true
                } else {
                    if !sawVertex { throw FormatError.unsupported("vertex element must come first") }
                    inVertex = false
                }
            case "property":
                guard inVertex else { continue }
                if parts.count >= 2, parts[1] == "list" { throw FormatError.unsupported("list property in vertex element") }
                guard parts.count >= 3, let t = PType(parts[1]) else { throw FormatError.unsupported("property type") }
                props.append((parts[2], t))
            default:
                continue
            }
        }
        guard format == "binary_little_endian" else { throw FormatError.unsupported("PLY format \(format)") }

        var offsets: [Int] = []
        var stride = 0
        for p in props {
            offsets.append(stride)
            stride += p.type.size
        }
        guard stride > 0, vertexCount >= 0, vertexCount <= (b.count - headerEnd) / stride else { throw FormatError.truncated }
        guard let ix = props.firstIndex(where: { $0.name == "x" }),
              let iy = props.firstIndex(where: { $0.name == "y" }),
              let iz = props.firstIndex(where: { $0.name == "z" }) else {
            throw FormatError.unsupported("missing x/y/z")
        }
        let ir = props.firstIndex(where: { $0.name == "red" })
        let ig = props.firstIndex(where: { $0.name == "green" })
        let ib = props.firstIndex(where: { $0.name == "blue" })

        var pc = PointCloud()
        let sampleCount = min(vertexCount, maxPoints.map { max(0, $0) } ?? vertexCount)
        guard sampleCount > 0 else { return pc }
        pc.positions.reserveCapacity(sampleCount * 3)
        pc.colors.reserveCapacity(sampleCount * 3)
        func color(_ value: Double) -> UInt8 {
            value.isFinite ? UInt8(max(0, min(255, value))) : 200
        }
        for sample in 0..<sampleCount {
            let v = sampleCount == vertexCount ? sample : Int(Double(sample) * Double(vertexCount) / Double(sampleCount))
            let base = headerEnd + v * stride
            pc.positions.append(Float(props[ix].type.read(b, base + offsets[ix])))
            pc.positions.append(Float(props[iy].type.read(b, base + offsets[iy])))
            pc.positions.append(Float(props[iz].type.read(b, base + offsets[iz])))
            if let ir, let ig, let ib {
                pc.colors.append(color(props[ir].type.read(b, base + offsets[ir])))
                pc.colors.append(color(props[ig].type.read(b, base + offsets[ig])))
                pc.colors.append(color(props[ib].type.read(b, base + offsets[ib])))
            } else {
                pc.colors.append(200)
                pc.colors.append(200)
                pc.colors.append(200)
            }
        }
        return pc
    }
}
