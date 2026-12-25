import Foundation
import RoomPlan
import simd
import AsBuiltCore

/// CapturedRoom → room.usdz, room.json, elements.json (Z up BIM boxes) and room-model-mesh.bin: what RoomPlan drew.
/// LiDAR evidence, kept apart from it: surface.bin, walk.json, fused.ply (2 cm points, Y up) and mesh.bin. Without any evidence
/// fused.ply and mesh.bin show the drawn room, as in earlier builds, and there is no surface.bin.
enum RoomExporter {
    struct Stats { var points = 0, triangles = 0, walls = 0, openings = 0, objects = 0; var hasSurface = false }

    static func export(_ room: CapturedRoom, observedMesh: Mesh, recording: RoomEvidence.Recording?, to dir: URL) throws -> Stats {
        try room.export(to: dir.appendingPathComponent("room.usdz"), exportOptions: .parametric)
        try JSONEncoder().encode(room).write(to: dir.appendingPathComponent("room.json"))

        var elements: [BoxElement] = []
        var mesh = Mesh()
        var s = Stats()
        func add(_ surfaces: [CapturedRoom.Surface], kind: BoxElement.Kind?, cls: MeshClass, label: String) {
            for (n, w) in surfaces.enumerated() {
                addQuad(&mesh, w.transform, w.dimensions, cls: cls)
                guard let kind else { continue }
                elements.append(element(kind, "\(label) \(n + 1)", w.transform, w.dimensions, nil, String(describing: w.confidence)))
            }
        }
        add(room.walls, kind: .wall, cls: .wall, label: "Wall")
        add(room.doors, kind: .door, cls: .door, label: "Door")
        add(room.windows, kind: .window, cls: .window, label: "Window")
        add(room.openings, kind: .opening, cls: .none, label: "Opening")
        add(room.floors, kind: nil, cls: .floor, label: "Floor")
        for (n, o) in room.objects.enumerated() {
            addBox(&mesh, o.transform, o.dimensions)
            let cat = String(describing: o.category)
            elements.append(element(.object, "\(cat.capitalized) \(n + 1)", o.transform, o.dimensions, cat, String(describing: o.confidence)))
        }
        s.walls = room.walls.count
        s.openings = room.doors.count + room.windows.count + room.openings.count
        s.objects = room.objects.count

        try JSONIO.write(PlanTools.solidWalls(elements), to: dir.appendingPathComponent("elements.json"))
        try MeshIO.encode(mesh).write(to: dir.appendingPathComponent("room-model-mesh.bin"))
        let outputMesh = observedMesh.isEmpty ? mesh : observedMesh
        try MeshIO.encode(outputMesh).write(to: dir.appendingPathComponent("mesh.bin"))
        let surface = recording?.surface ?? ScannedSurface(mesh: observedMesh)
        s.hasSurface = !surface.isEmpty
        if s.hasSurface { try surface.encode().write(to: dir.appendingPathComponent("surface.bin")) }
        if let walk = recording?.walk { try JSONIO.write(walk, to: dir.appendingPathComponent("walk.json")) }
        let cloud = recording?.cloud ?? outputMesh.sampleSurface(spacing: 0.02)
        try PLY.pointCloud(cloud).write(to: dir.appendingPathComponent("fused.ply"))
        s.points = cloud.count
        s.triangles = outputMesh.triangleCount
        return s
    }

    private static func v(_ c: simd_float4) -> Vec3 { Vec3(Double(c.x), Double(c.y), Double(c.z)) }

    private static func element(_ kind: BoxElement.Kind, _ name: String, _ t: simd_float4x4, _ d: simd_float3,
                                _ category: String?, _ confidence: String) -> BoxElement {
        var x = v(t.columns.0).zUp
        x.z = 0
        x = x.length > 1e-6 ? x.normalized : Vec3(1, 0, 0)
        return BoxElement(kind: kind, name: name, center: v(t.columns.3).zUp, xAxis: x,
                          length: Double(d.x), height: Double(d.y), thickness: Double(d.z),
                          category: category, confidence: confidence)
    }

    private static func append(_ m: inout Mesh, _ t: simd_float4x4, _ corners: [SIMD3<Float>], _ quads: [[Int]], cls: MeshClass) {
        let base = UInt32(m.positions.count / 3)
        for c in corners {
            let w = t * SIMD4<Float>(c, 1)
            m.positions += [w.x, w.y, w.z]
        }
        for q in quads {
            m.indices += [q[0], q[1], q[2], q[0], q[2], q[3]].map { base + UInt32($0) }
            m.faceClasses += [cls.rawValue, cls.rawValue]
        }
    }

    private static func addQuad(_ m: inout Mesh, _ t: simd_float4x4, _ d: simd_float3, cls: MeshClass) {
        let x = d.x / 2, y = d.y / 2
        append(&m, t, [[-x, -y, 0], [x, -y, 0], [x, y, 0], [-x, y, 0]], [[0, 1, 2, 3]], cls: cls)
    }

    private static func addBox(_ m: inout Mesh, _ t: simd_float4x4, _ d: simd_float3) {
        let x = d.x / 2, y = d.y / 2, z = d.z / 2
        let c: [SIMD3<Float>] = [[-x, -y, -z], [x, -y, -z], [x, y, -z], [-x, y, -z],
                                 [-x, -y, z], [x, -y, z], [x, y, z], [-x, y, z]]
        append(&m, t, c, [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]], cls: .table)
    }
}
