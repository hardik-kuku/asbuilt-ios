import Foundation
import SceneKit
import UIKit
import AsBuiltCore

struct ExportError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case plyCloud, las, e57, pts, xyz, csv, glbPoints, plyMesh, obj, stl, glbMesh, usdzMesh, ifc, dxf, usdzModel, pdf, json, tables, tablesCSV
    case unreviewedPLY, unreviewedOBJ, unreviewedSTL, unreviewedGLB, unreviewedUSDZ, unreviewedPasses
    var id: String { rawValue }

    var title: String {
        switch self {
        case .plyCloud: "PLY point cloud (Z up) · CloudCompare, MeshLab"
        case .las: "LAS 1.2 · ReCap, Civil 3D, QGIS"
        case .e57: "E57 · ReCap, Leica Cyclone, CloudCompare"
        case .pts: "PTS · Leica Cyclone, ReCap"
        case .xyz: "XYZ text"
        case .csv: "CSV (x, y, z, r, g, b)"
        case .glbPoints: "GLB points · web, Blender"
        case .plyMesh: "PLY mesh"
        case .obj: "OBJ mesh (metres, Y up) · Blender, Rhino, 3ds Max"
        case .stl: "STL (millimetres) · 3D printing, CAD"
        case .glbMesh: "GLB mesh · web, Windows 3D Viewer"
        case .usdzMesh: "USDZ mesh · Apple AR Quick Look"
        case .ifc: "IFC4 BIM · Revit, ArchiCAD, Navisworks"
        case .dxf: "DXF plan · AutoCAD"
        case .usdzModel: "USDZ model (RoomPlan / Object Capture)"
        case .pdf: "PDF accuracy report"
        case .json: "JSON report (all data)"
        case .tables: "Room and element lists · Excel"
        case .tablesCSV: "Room and element lists (CSV)"
        case .unreviewedPLY: "Unreviewed PLY mesh"
        case .unreviewedOBJ: "Unreviewed OBJ mesh"
        case .unreviewedSTL: "Unreviewed STL mesh (millimetres)"
        case .unreviewedGLB: "Unreviewed GLB mesh"
        case .unreviewedUSDZ: "Unreviewed USDZ mesh"
        case .unreviewedPasses: "Held repeat-pass point clouds (PLY)"
        }
    }

    var group: String {
        switch self {
        case .plyCloud, .las, .e57, .pts, .xyz, .csv, .glbPoints: "Point cloud"
        case .plyMesh, .obj, .stl, .glbMesh, .usdzMesh, .usdzModel: "Mesh / model"
        case .ifc, .dxf: "BIM / CAD"
        case .pdf, .json, .tables, .tablesCSV: "Report"
        case .unreviewedPLY, .unreviewedOBJ, .unreviewedSTL, .unreviewedGLB, .unreviewedUSDZ, .unreviewedPasses: "Unreviewed capture"
        }
    }

    func isAvailable(in dir: URL) -> Bool {
        let fm = FileManager.default
        func has(_ f: String) -> Bool { fm.fileExists(atPath: dir.appendingPathComponent(f).path) }
        switch group {
        case "Point cloud": return has("fused.ply")
        case "BIM / CAD": return has("elements-edited.json") || has("elements.json")
        case "Report": return self == .pdf || self == .json || has("elements-edited.json") || has("elements.json")
        case "Unreviewed capture":
            if self == .unreviewedPasses { return !Self.heldPassFiles(in: dir).isEmpty }
            return has("unreviewed-mesh.bin")
        default: return self == .usdzModel ? (has("room.usdz") || has("model.usdz")) : has("mesh.bin")
        }
    }

    static func heldPassFiles(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("review-pass") && $0.pathExtension == "ply" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

/// Everything a report needs, captured on the main actor.
struct ReportContext: Sendable {
    var projectName: String
    var scan: ScanRecord
    var references: FieldReferences
    var checkup: ScanCheckup?
    /// Scan folder, for the repeat-pass review section of reports.
    var scanDir: URL? = nil
    /// Logo and details from the Profile tab. Used in the PDF only.
    var branding = ReportBranding()
}

enum Exporter {
    /// Writes the chosen formats into <scan>/Exports/<stamp>/ and returns the files.
    static func export(_ formats: [ExportFormat], scanDir: URL, context c: ReportContext) throws -> (urls: [URL], errors: [String]) {
        let batch = "\(FileNames.stamp())_\(UUID().uuidString.prefix(6))"
        // The field log shows which exports are complete. Names of the project stay out of it.
        func note(written: Int, _ problems: [String]) {
            let name = FileNames.safe(c.projectName)
            let project = scanDir.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            var fields: [String: Any] = ["scan": Diagnostics.shortID(c.scan.folderName), "project": Diagnostics.shortID(project), "batch": batch]
            fields["requested"] = formats.map(\.rawValue)
            fields["written"] = written
            fields["errors"] = problems.map { (text: String) -> String in
                text.replacingOccurrences(of: c.projectName, with: "project").replacingOccurrences(of: name, with: "project")
            }
            Diagnostics.log("export_done", fields)
        }
        do {
            let result = try writeFiles(formats, scanDir: scanDir, batch: batch, context: c)
            note(written: result.urls.count, result.errors)
            return result
        } catch {
            note(written: 0, [error.localizedDescription])
            throw error
        }
    }

    private static func writeFiles(_ formats: [ExportFormat], scanDir: URL, batch: String, context c: ReportContext) throws -> (urls: [URL], errors: [String]) {
        let out = scanDir.appendingPathComponent("Exports/\(batch)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let base = "\(FileNames.safe(c.projectName))_\(c.scan.kind.shortName)_\(FileNames.stamp(c.scan.createdAt))"
        var cloudCache: PointCloud?, meshCache: Mesh?, unreviewedMeshCache: Mesh?, wallsCache: WallReview.Comparison?
        /// What the user wants of the scan. The scan files themselves stay complete.
        let area = ScanArea.region(in: scanDir)
        func wanted(_ c: PointCloud) throws -> PointCloud {
            let kept = c.inside(area)
            guard area == nil || !kept.isEmpty else { throw ExportError(message: "Nothing of it lies inside the scan area") }
            return kept
        }
        func wanted(_ m: Mesh) throws -> Mesh {
            let kept = m.inside(area)
            guard area == nil || !kept.isEmpty else { throw ExportError(message: "Nothing of it lies inside the scan area") }
            return kept
        }
        func cloud() throws -> PointCloud {
            if let cloudCache { return cloudCache }
            let p = try wanted(PLY.readPointCloud(Data(contentsOf: scanDir.appendingPathComponent("fused.ply"))))
            cloudCache = p
            return p
        }
        func mesh() throws -> Mesh {
            if let meshCache { return meshCache }
            let m = try wanted(MeshIO.decode(Data(contentsOf: scanDir.appendingPathComponent("mesh.bin"))))
            meshCache = m
            return m
        }
        func unreviewedMesh() throws -> Mesh {
            if let unreviewedMeshCache { return unreviewedMeshCache }
            let m = try wanted(MeshIO.decode(Data(contentsOf: scanDir.appendingPathComponent("unreviewed-mesh.bin"))))
            unreviewedMeshCache = m
            return m
        }
        /// The layout with what the LiDAR saw at each wall. Scans without that evidence have no findings.
        func walls() throws -> WallReview.Comparison {
            if let wallsCache { return wallsCache }
            if ElementEdits.warning(scanDir) != nil {
                throw ExportError(message: "Your corrected elements could not be read. Open the elements, check them and save once, then export again")
            }
            guard let e = BoxElement.approved(in: scanDir), !e.isEmpty else {
                throw ExportError(message: area == nil ? "This scan has no elements" : "No element lies inside the scan area")
            }
            let w = WallReview.load(scanDir) ?? WallReview.Comparison(elements: e, findings: e.map { _ in nil })
            wallsCache = w
            return w
        }
        func lists() throws -> [ScheduleTable] {
            let elements = try walls().elements
            let imperial = UserDefaults.standard.string(forKey: "measurementUnits") == "imperial"
            let made = Schedule.tables(elements: elements, rooms: RoomFinder.rooms(in: elements), units: imperial ? .imperial : .metric)
            guard !made.isEmpty else { throw ExportError(message: "This scan has no elements to list") }
            return made
        }
        var urls: [URL] = []
        var errors: [String] = []
        func recordFile(_ u: URL) throws {
            let values = try u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
                throw ExportError(message: "Export produced an empty or invalid file: \(u.lastPathComponent)")
            }
            urls.append(u)
        }
        func write(_ data: Data, _ suffix: String) throws {
            let u = out.appendingPathComponent(base + suffix)
            guard !data.isEmpty else { throw ExportError(message: "Export produced no data") }
            try data.write(to: u, options: .atomic)
            try recordFile(u)
        }
        for f in ExportFormat.allCases where formats.contains(f) {
            do {
            switch f {
            case .plyCloud: try write(PLY.pointCloud(cloud(), zUp: true), "_cloud.ply")
            case .las: try write(LAS.write(cloud()), ".las")
            case .e57: try write(E57.write(cloud(), name: c.projectName), ".e57")
            case .pts: try write(TextCloud.pts(cloud()), ".pts")
            case .xyz: try write(TextCloud.xyz(cloud()), ".xyz")
            case .csv: try write(TextCloud.csv(cloud()), ".csv")
            case .glbPoints: try write(GLB.points(cloud()), "_cloud.glb")
            case .plyMesh: try write(PLY.mesh(mesh()), "_mesh.ply")
            case .obj: try write(OBJ.mesh(mesh(), name: base), ".obj")
            case .stl: try write(STL.binary(mesh()), "_mm.stl")
            case .glbMesh: try write(GLB.mesh(mesh()), "_mesh.glb")
            case .usdzMesh:
                let u = out.appendingPathComponent(base + "_mesh.usdz")
                try USDZWriter.write(mesh(), to: u)
                try recordFile(u)
            case .ifc:
                try write(Data(IFCWriter.build(elements: WallReview.annotated(walls()), projectName: c.projectName, fileName: base + ".ifc").utf8), ".ifc")
            case .dxf:
                let w = try walls()
                try write(Data(PlanDrawing.dxf(w.elements, unseen: w.findings.map { $0?.unseen ?? [] }).utf8), "_plan.dxf")
            case .usdzModel:
                // Apple's file is one piece and cannot be cut here.
                guard area == nil else { throw ExportError(message: "Apple's model always holds the whole scan. Choose the USDZ mesh, or take the scan area away.") }
                let src = ["room.usdz", "model.usdz"].map { scanDir.appendingPathComponent($0) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
                if let src {
                    let u = out.appendingPathComponent(base + "_model.usdz")
                    try FileManager.default.copyItem(at: src, to: u)
                    try recordFile(u)
                } else { throw ExportError(message: "Source USDZ is missing") }
            case .pdf: try write(ReportBuilder.pdf(c), "_report.pdf")
            case .json: try write(JSONIO.encoder().encode(ReportBuilder.data(c)), "_report.json")
            case .tables:
                let u = out.appendingPathComponent(base + "_lists.xlsx")
                try Workbook.write(lists(), title: c.projectName, to: u)
                try recordFile(u)
            case .tablesCSV:
                for t in try lists() { try write(t.csv(), "_\(FileNames.safe(t.title)).csv") }
            case .unreviewedPLY: try write(PLY.mesh(unreviewedMesh()), "_UNREVIEWED_mesh.ply")
            case .unreviewedOBJ: try write(OBJ.mesh(unreviewedMesh(), name: base + "_UNREVIEWED"), "_UNREVIEWED_mesh.obj")
            case .unreviewedSTL: try write(STL.binary(unreviewedMesh()), "_UNREVIEWED_mesh_mm.stl")
            case .unreviewedGLB: try write(GLB.mesh(unreviewedMesh()), "_UNREVIEWED_mesh.glb")
            case .unreviewedUSDZ:
                let u = out.appendingPathComponent(base + "_UNREVIEWED_mesh.usdz")
                try USDZWriter.write(unreviewedMesh(), to: u)
                try recordFile(u)
            case .unreviewedPasses:
                var written = 0
                for source in ExportFormat.heldPassFiles(in: scanDir) {
                    let u = out.appendingPathComponent(base + "_UNREVIEWED_" + source.lastPathComponent)
                    if area == nil { try FileManager.default.copyItem(at: source, to: u) }
                    else {
                        let kept = try PLY.readPointCloud(Data(contentsOf: source)).inside(area)
                        if kept.isEmpty { continue }
                        try PLY.pointCloud(kept).write(to: u, options: .atomic)
                    }
                    try recordFile(u)
                    written += 1
                }
                if area != nil, written == 0 { throw ExportError(message: "Nothing of it lies inside the scan area") }
            }
            } catch {
                errors.append("\(f.title.components(separatedBy: " · ").first ?? f.rawValue): \(error.localizedDescription)")
            }
        }
        return (urls, errors)
    }
}

/// Mesh → USDZ through SceneKit (opens in AR Quick Look).
enum USDZWriter {
    static func write(_ mesh: Mesh, to url: URL) throws {
        guard !mesh.isEmpty else { throw ExportError(message: "Mesh is empty") }
        let n = mesh.vertexCount
        let pos = mesh.positions.withUnsafeBytes { Data($0) }
        let nor = mesh.vertexNormals().withUnsafeBytes { Data($0) }
        let idx = mesh.indices.withUnsafeBytes { Data($0) }
        let vs = SCNGeometrySource(data: pos, semantic: .vertex, vectorCount: n, usesFloatComponents: true,
                                   componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let ns = SCNGeometrySource(data: nor, semantic: .normal, vectorCount: n, usesFloatComponents: true,
                                   componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let el = SCNGeometryElement(data: idx, primitiveType: .triangles, primitiveCount: mesh.triangleCount, bytesPerIndex: 4)
        let g = SCNGeometry(sources: [vs, ns], elements: [el])
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor(white: 0.8, alpha: 1)
        mat.isDoubleSided = true
        g.materials = [mat]
        let scene = SCNScene()
        scene.rootNode.addChildNode(SCNNode(geometry: g))
        guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
            throw ExportError(message: "USDZ export failed")
        }
    }
}
