import Foundation
import XCTest
@testable import AsBuiltCore

/// CI uploads a small synthetic package for independent CAD/point-cloud reader validation.
/// The fixture has a known 4 m wall and point-cloud span. No captured project data is used.
final class FixtureExportTests: XCTestCase {
    /// A 6.2 x 4.8 x 2.95 m room turned by 25 degrees, the phone started 1.37 m above its floor.
    /// The same room was opened in Revit 2026 (22 Dec 2026), so the text of this file can be compared with that one.
    static let room: [BoxElement] = {
        let c = cos(25 * Double.pi / 180), s = sin(25 * Double.pi / 180)
        let x = Vec3(c, s, 0), y = Vec3(-s, c, 0), w = 6.2, d = 4.8, h = 2.95
        let face = "medium; Wall thickness assumed (0.1 m); only the room-side face was scanned"
        func e(_ kind: BoxElement.Kind, _ name: String, _ px: Double, _ py: Double, _ pz: Double, _ axis: Vec3, _ length: Double,
               _ height: Double, _ thickness: Double, _ confidence: String, _ category: String? = nil) -> BoxElement {
            BoxElement(kind: kind, name: name, center: Vec3(px * c - py * s, px * s + py * c, pz - 1.37), xAxis: axis, length: length,
                       height: height, thickness: thickness, category: category, confidence: confidence)
        }
        let hand = "Manual entry"
        return [
            e(.wall, "Wall 1", w / 2, -0.05, h / 2, x, w, h, 0.1, face), e(.wall, "Wall 2", w / 2, d + 0.05, h / 2, x, w, h, 0.1, face),
            e(.wall, "Wall 3", -0.05, d / 2, h / 2, y, d, h, 0.1, face), e(.wall, "Wall 4", w + 0.05, d / 2, h / 2, y, d, h, 0.1, face),
            e(.door, "Door 1", 4.8, 0, 1.05, x, 0.9, 2.1, 0, "high"), e(.window, "Window 1", 2, d, 1.6, x, 1.5, 1.2, 0, "high"),
            e(.opening, "Opening 1", 0, 1.2, 1.1, y, 1.1, 2.2, 0, "low"), e(.object, "Table 1", 2, 2, 0.375, x, 1.4, 0.75, 0.8, "high", "table"),
            e(.beam, "Beam 1", w / 2, 2.4, 2.5, x, w, 0.4, 0.3, hand), e(.column, "Column 1", 4.4, 3.4, h / 2, x, 0.3, h, 0.3, hand),
            e(.slab, "Slab 1", w / 2, d / 2, -0.075, x, w, 0.15, d, hand), e(.duct, "Duct 1", w / 2, 1.2, 2.6, x, w, 0.25, 0.4, hand),
            e(.pipe, "Pipe 1", w / 2, 4.5, 2.7, x, w, 0.05, 0.05, hand), e(.cableTray, "Tray 1", w / 2, 0.6, 2.75, x, w, 0.06, 0.3, hand),
            e(.equipment, "Unit 1", 5.5, 0.6, 2.2, x, 0.9, 0.3, 0.25, hand), e(.fireProtection, "Sprinkler 1", 3, 3, 2.9, x, 0.05, 0.08, 0.05, hand),
            BoxElement(kind: .fireProtection, name: "Extinguisher 1", center: Vec3(1, 1.2, -0.27), xAxis: Vec3(1, 0, 0), length: 0.2, height: 0.5, thickness: 0.2, confidence: hand),
            BoxElement(kind: .opening, name: "Loose opening", center: Vec3(30, 0, -0.27), xAxis: Vec3(1, 0, 0), length: 1, height: 2.2, thickness: 0, confidence: "low"),
            BoxElement(kind: .door, name: "Loose door", center: Vec3(33, 0, -0.32), xAxis: Vec3(0, 1, 0), length: 0.9, height: 2.1, thickness: 0, confidence: "low")
        ]
    }()

    /// Shapes that are easy to get wrong: a round column, sloping and vertical runs, a 10 mm pipe, text that is not
    /// English, elements that nobody checked, that were left out, or that have no size.
    static let hard: [BoxElement] = {
        let x = Vec3(1, 0, 0), y = Vec3(0, 1, 0), hand = "Manual entry"
        func e(_ kind: BoxElement.Kind, _ name: String, _ c: Vec3, _ axis: Vec3, _ l: Double, _ h: Double, _ t: Double,
               _ type: String? = nil, round: Bool = false, pitch: Double? = nil, origin: BoxElement.Origin = .manual) -> BoxElement {
            BoxElement(kind: kind, name: name, center: c, xAxis: axis, length: l, height: h, thickness: t, category: type,
                       confidence: origin == .manual ? hand : nil, section: round ? .round : nil, pitch: pitch, origin: origin)
        }
        var all = [
            e(.wall, "Wall S", Vec3(3, -0.1, 1.5), x, 6, 3, 0.2), e(.wall, "Wall W", Vec3(-0.1, 2, 1.5), y, 4, 3, 0.2),
            e(.door, "Door 1", Vec3(1.5, 0, 1.05), x, 0.9, 2.1, 0), e(.window, "Window 1", Vec3(4, 0, 1.6), x, 1.2, 1.2, 0),
            e(.column, "Round column", Vec3(2, 2, 1.5), x, 0.4, 3, 0.4, round: true),
            e(.column, "Square column", Vec3(4, 2, 1.5), Vec3(0.6, 0.8, 0), 0.4, 3, 0.4),
            e(.beam, "Sloping beam", Vec3(3, 3, 2.7), x, 4, 0.4, 0.3, pitch: 30),
            e(.pipe, "Riser", Vec3(5, 3, 1.5), x, 3, 0.11, 0.11, "drainPipe", round: true, pitch: 90),
            e(.pipe, "Old riser", Vec3(5.5, 3, 1.5), x, 0.11, 3, 0.11),
            e(.pipe, "Small pipe", Vec3(3, 3.5, 2.8), x, 5, 0.010, 0.010, "waterPipe", round: true),
            e(.duct, "Round duct", Vec3(3, 1, 2.6), x, 5, 0.3, 0.3, "roundDuct", round: true),
            e(.fireProtection, "Sprinkler valve", Vec3(1, 3, 1), x, 0.2, 0.2, 0.2),
            e(.equipment, "स्विच 你好 Ø50 é", Vec3(1, 3.8, 1.2), x, 0.1, 0.1, 0.05, "lightSwitch"),
            e(.slab, "Sloping roof", Vec3(3, 2, 3.3), x, 6, 0.15, 4, "roof", pitch: 10),
            e(.beam, "Detected beam", Vec3(3, 1.5, 2.8), x, 6, 0.4, 0.3, origin: .detected),
            e(.column, "Left out", Vec3(5, 1, 1.5), x, 0.3, 3, 0.3, origin: .detected),
            e(.pipe, "No size", Vec3(5, 1, 1.5), x, 0, 0.1, 0.1)
        ]
        all[15].review = .leftOut
        all[5].details = ElementDetails(mark: "C2", level: "Ground", material: "Concrete")
        return all
    }()

    func testWriteVerificationFixturesWhenRequested() throws {
        guard let path = ProcessInfo.processInfo.environment["ASBUILT_EXPORT_FIXTURE_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var cloud = PointCloud()
        for index in 0...4000 {
            cloud.append(Vec3(Double(index) / 1000, 0.5, 1), r: 123, g: 45, b: 67)
        }
        let mesh = Mesh(positions: [0, 0, 0, 4, 0, 0, 4, 0, 2, 0, 0, 2], indices: [0, 1, 2, 0, 2, 3])
        let elements = [BoxElement(kind: .wall, name: "Measured wall", center: Vec3(2, 0, 1.5),
                                   xAxis: Vec3(1, 0, 0), length: 4, height: 3, thickness: 0.2),
                        BoxElement(kind: .beam, name: "Measured beam", center: Vec3(2, 0, 2.8),
                                   xAxis: Vec3(1, 0, 0), length: 4, height: 0.4, thickness: 0.3)]
        let outputs: [(String, Data)] = [
            ("sample.e57", try E57.write(cloud, name: "Synthetic 4 m span")),
            ("sample.las", LAS.write(cloud)), ("sample-cloud.ply", PLY.pointCloud(cloud, zUp: true)),
            ("sample.xyz", TextCloud.xyz(cloud)), ("sample.pts", TextCloud.pts(cloud)),
            ("sample.csv", TextCloud.csv(cloud)), ("sample-cloud.glb", try GLB.points(cloud)),
            ("sample.obj", OBJ.mesh(mesh)), ("sample.stl", STL.binary(mesh)),
            ("sample-mesh.ply", PLY.mesh(mesh)), ("sample-mesh.glb", try GLB.mesh(mesh)),
            ("sample.dxf", Data(PlanDrawing.dxf(elements).utf8)),
            ("sample.ifc", Data(IFCWriter.build(elements: elements, projectName: "Synthetic test", fileName: "sample.ifc").utf8)),
            ("room.ifc", Data(IFCWriter.build(elements: Self.room, projectName: "Synthetic room", fileName: "room.ifc").utf8)),
            ("hard.ifc", Data(IFCWriter.build(elements: Self.hard, projectName: "Büro 東京", fileName: "hard.ifc").utf8)),
            ("hard.dxf", Data(PlanDrawing.dxf(Self.hard).utf8)),
            ("README.txt", Data("Synthetic geometry only. All lengths are metres; expected X span is 4 m. Point cloud count: 4001. Mesh: 4 vertices, 2 triangles. DXF/IFC contain a 4 m wall and beam. STL coordinates are millimetres; STL does not carry a unit field. room.ifc is a 6.2 x 4.8 m room with every element type.\n".utf8))
        ]
        for (name, data) in outputs {
            XCTAssertGreaterThan(data.count, 0, name)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }
}
