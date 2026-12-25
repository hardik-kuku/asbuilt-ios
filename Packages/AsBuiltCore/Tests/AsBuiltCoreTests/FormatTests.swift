import XCTest
@testable import AsBuiltCore

final class PointFormatTests: XCTestCase {
    private func sampleCloud() -> PointCloud {
        var pc = PointCloud()
        pc.append(Vec3(1, 2, 3), r: 10, g: 20, b: 30)
        pc.append(Vec3(-1.5, 0.25, 4), r: 255, g: 0, b: 7)
        return pc
    }

    func testPLYRoundTrip() throws {
        let pc = sampleCloud()
        let back = try PLY.readPointCloud(PLY.pointCloud(pc))
        XCTAssertEqual(back.positions, pc.positions)
        XCTAssertEqual(back.colors, pc.colors)
        let zUp = try PLY.readPointCloud(PLY.pointCloud(pc, zUp: true))
        XCTAssertEqual(zUp.point(0), Vec3(1, -3, 2))
    }

    func testPLYRejectsOtherFiles() {
        XCTAssertThrowsError(try PLY.readPointCloud(Data("hello world, not a ply".utf8)))
    }

    func testPLYPreviewDoesNotChangeFullResolutionData() throws {
        var cloud = PointCloud()
        for index in 0..<100 {
            cloud.append(Vec3(Double(index), 2, 3), r: UInt8(index), g: 20, b: 30)
        }
        let bytes = PLY.pointCloud(cloud)
        let preview = try PLY.readPointCloud(bytes, maxPoints: 10)
        XCTAssertEqual(preview.count, 10)
        XCTAssertEqual(preview.point(9), cloud.point(90))
        XCTAssertEqual(preview.colors[27], cloud.colors[270])
        let full = try PLY.readPointCloud(bytes)
        XCTAssertEqual(full.positions, cloud.positions)
        XCTAssertEqual(full.colors, cloud.colors)
    }

    func testLargePLYPreviewIsBounded() throws {
        let count = 5_000_000
        let header = "ply\nformat binary_little_endian 1.0\nelement vertex \(count)\n"
            + "property float x\nproperty float y\nproperty float z\n"
            + "property uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n"
        var bytes = Data(header.utf8)
        bytes.append(Data(count: count * 15))
        let preview = try PLY.readPointCloud(bytes, maxPoints: 400_000)
        XCTAssertEqual(preview.count, 400_000)
        XCTAssertEqual(preview.positions.count, 1_200_000)
        XCTAssertEqual(preview.point(399_999), .zero)
    }

    func testLASHeaderAndFirstPoint() {
        var pc = PointCloud()
        pc.append(Vec3(1, 2, 3), r: 255, g: 128, b: 0)
        pc.append(Vec3(4, 5, 6), r: 0, g: 0, b: 0)
        let b = [UInt8](LAS.write(pc))
        XCTAssertEqual(b.count, 227 + 2 * 26)
        XCTAssertEqual(Array(b[0..<4]), Array("LASF".utf8))
        XCTAssertEqual(b[24], 1)
        XCTAssertEqual(b[25], 2)
        XCTAssertEqual(readU16(b, 94), 227)
        XCTAssertEqual(readU32(b, 96), 227)
        XCTAssertEqual(b[104], 2)
        XCTAssertEqual(readU16(b, 105), 26)
        XCTAssertEqual(readU32(b, 107), 2)
        let scale = Double(bitPattern: readU64(b, 131))
        XCTAssertEqual(scale, 0.0001)
        let offX = Double(bitPattern: readU64(b, 155))
        let offY = Double(bitPattern: readU64(b, 163))
        let offZ = Double(bitPattern: readU64(b, 171))
        let x = Double(Int32(bitPattern: readU32(b, 227))) * scale + offX
        let y = Double(Int32(bitPattern: readU32(b, 231))) * scale + offY
        let z = Double(Int32(bitPattern: readU32(b, 235))) * scale + offZ
        // (1, 2, 3) Y-up becomes (1, -3, 2) Z-up
        XCTAssertEqual(x, 1, accuracy: 1e-4)
        XCTAssertEqual(y, -3, accuracy: 1e-4)
        XCTAssertEqual(z, 2, accuracy: 1e-4)
        XCTAssertEqual(readU16(b, 227 + 20), 255 * 257) // red, 16 bit
    }

    func testXYZLine() {
        var pc = PointCloud()
        pc.append(Vec3(1.23456, -0.5, 2.0), r: 1, g: 2, b: 3)
        let s = String(decoding: TextCloud.xyz(pc), as: UTF8.self)
        XCTAssertEqual(s, "1.2346 -2.0000 -0.5000 1 2 3\n")
    }

    func testPTSStartsWithCount() {
        let s = String(decoding: TextCloud.pts(sampleCloud()), as: UTF8.self)
        XCTAssertTrue(s.hasPrefix("2\n"))
        XCTAssertEqual(s.split(separator: "\n").count, 3)
    }

    func testGLBPoints() throws {
        let b = [UInt8](try GLB.points(sampleCloud()))
        XCTAssertEqual(readU32(b, 0), 0x4654_6C67)
        XCTAssertEqual(Int(readU32(b, 8)), b.count)
    }
}

final class MeshFormatTests: XCTestCase {
    private let square = Mesh(positions: [0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0],
                              indices: [0, 1, 2, 0, 2, 3],
                              faceClasses: [1, 2])

    func testSTLSize() {
        let d = [UInt8](STL.binary(square))
        XCTAssertEqual(d.count, 84 + 2 * 50)
        XCTAssertEqual(readU32(d, 80), 2)
    }

    /// Print and CAD programs read STL numbers as millimetres: a 1 m edge must be written as 1000.
    func testSTLIsInMillimetres() {
        let d = [UInt8](STL.binary(square))
        XCTAssertTrue(String(decoding: d.prefix(80), as: UTF8.self).contains("millimetres"))
        let numbers = (0..<9).map { Float(bitPattern: readU32(d, 84 + 12 + 4 * $0)) }
        XCTAssertEqual(numbers.map(abs).max(), 1000)
        XCTAssertEqual(numbers[3], 1000, "second corner of the first triangle")
    }

    func testOBJGroupsByClass() {
        let s = String(decoding: OBJ.mesh(square), as: UTF8.self)
        XCTAssertTrue(s.contains("g wall\n"))
        XCTAssertTrue(s.contains("g floor\n"))
        XCTAssertTrue(s.contains("f 1 2 3\n"))
        XCTAssertEqual(s.components(separatedBy: "\nv ").count - 1, 4)
    }

    func testGLBStructure() throws {
        let b = [UInt8](try GLB.mesh(square))
        XCTAssertEqual(readU32(b, 0), 0x4654_6C67)
        XCTAssertEqual(readU32(b, 4), 2)
        XCTAssertEqual(Int(readU32(b, 8)), b.count)
        let jsonLength = Int(readU32(b, 12))
        XCTAssertEqual(readU32(b, 16), 0x4E4F_534A)
        XCTAssertEqual(jsonLength % 4, 0)
        let json = try JSONSerialization.jsonObject(with: Data(b[20..<(20 + jsonLength)])) as? [String: Any]
        let asset = json?["asset"] as? [String: Any]
        XCTAssertEqual(asset?["version"] as? String, "2.0")
        let binStart = 20 + jsonLength
        XCTAssertEqual(readU32(b, binStart + 4), 0x004E_4942)
        XCTAssertEqual(Int(readU32(b, binStart)) % 4, 0)
    }

    func testGLBRejectsEmptyMesh() {
        XCTAssertThrowsError(try GLB.mesh(Mesh()))
    }

    func testPLYMeshHeader() {
        let s = String(decoding: PLY.mesh(square).prefix(300), as: UTF8.self)
        XCTAssertTrue(s.contains("element vertex 4"))
        XCTAssertTrue(s.contains("element face 2"))
    }

    func testMeshIORoundTrip() throws {
        let back = try MeshIO.decode(MeshIO.encode(square))
        XCTAssertEqual(back.positions, square.positions)
        XCTAssertEqual(back.indices, square.indices)
        XCTAssertEqual(back.faceClasses, square.faceClasses)
    }

    func testSurfaceSamplingDensity() {
        XCTAssertEqual(square.surfaceArea, 1, accuracy: 1e-9)
        let pc = square.sampleSurface(spacing: 0.01)
        XCTAssertTrue(abs(pc.count - 10_000) <= 2, "got \(pc.count)")
    }
}

final class PlanFormatTests: XCTestCase {
    private func room() -> [BoxElement] {
        [
            BoxElement(kind: .wall, name: "S", center: Vec3(2, 0, 1.35), xAxis: Vec3(1, 0, 0), length: 4, height: 2.7, thickness: 0),
            BoxElement(kind: .wall, name: "N", center: Vec3(2, 3, 1.35), xAxis: Vec3(1, 0, 0), length: 4, height: 2.7, thickness: 0),
            BoxElement(kind: .wall, name: "W", center: Vec3(0, 1.5, 1.35), xAxis: Vec3(0, 1, 0), length: 3, height: 2.7, thickness: 0),
            BoxElement(kind: .wall, name: "E", center: Vec3(4, 1.5, 1.35), xAxis: Vec3(0, 1, 0), length: 3, height: 2.7, thickness: 0),
            BoxElement(kind: .door, name: "Door's 1", center: Vec3(1, 0, 1.0), xAxis: Vec3(1, 0, 0), length: 0.9, height: 2.0, thickness: 0),
            BoxElement(kind: .window, name: "Window 1", center: Vec3(3, 3, 1.5), xAxis: Vec3(1, 0, 0), length: 1.2, height: 1.2, thickness: 0),
            BoxElement(kind: .object, name: "Table 1", center: Vec3(2, 1.5, 0.375), xAxis: Vec3(1, 0, 0), length: 1.6, height: 0.75, thickness: 0.8, category: "table")
        ]
    }

    func testSolidWallsKeepScannedFace() {
        let solid = PlanTools.solidWalls(room(), defaultThickness: 0.1)
        XCTAssertEqual(solid[0].center.y, -0.05, accuracy: 1e-9)
        XCTAssertEqual(solid[1].center.y, 3.05, accuracy: 1e-9)
        XCTAssertEqual(solid[2].center.x, -0.05, accuracy: 1e-9)
        XCTAssertEqual(solid[3].center.x, 4.05, accuracy: 1e-9)
        XCTAssertTrue(solid.prefix(4).allSatisfy { $0.thickness == 0.1 })
        XCTAssertEqual(solid[4].center, room()[4].center) // doors are not moved
    }

    func testDXFPlan() {
        let dxf = PlanDrawing.dxf(PlanTools.solidWalls(room()))
        XCTAssertTrue(dxf.hasPrefix("0\nSECTION\n2\nHEADER"))
        XCTAssertTrue(dxf.contains("\n$ACADVER\n1\nAC1015\n"))
        XCTAssertTrue(dxf.contains("\n$INSUNITS\n70\n6\n"), "drawing insertion units must be metres")
        XCTAssertTrue(dxf.contains("\n100\nAcDbLine\n"))
        XCTAssertTrue(dxf.contains("\nTABLES\n"))
        XCTAssertTrue(dxf.contains("\nBLOCKS\n"))
        XCTAssertTrue(dxf.contains("\nOBJECTS\n"))
        XCTAssertFalse(dxf.contains("__ASBUILT_"))
        XCTAssertTrue(dxf.contains("\n330\n17\n100\nAcDbEntity\n"), "model-space ownership must be explicit")
        XCTAssertTrue(dxf.contains("\nENTITIES\n"))
        XCTAssertTrue(dxf.hasSuffix("0\nEOF\n"))
        XCTAssertTrue(dxf.contains("\n4.000\n"))
        XCTAssertTrue(dxf.contains("A-DOOR"))
    }

    func testIFCFromRoom() {
        let ifc = IFCWriter.build(elements: PlanTools.solidWalls(room()), projectName: "Test site", fileName: "test.ifc")
        XCTAssertTrue(ifc.hasPrefix("ISO-10303-21;"))
        XCTAssertTrue(ifc.contains("FILE_SCHEMA(('IFC4'));"))
        XCTAssertTrue(ifc.hasSuffix("END-ISO-10303-21;\n"))
        XCTAssertEqual(ifc.components(separatedBy: "=IFCWALL(").count - 1, 4)
        XCTAssertEqual(ifc.components(separatedBy: "=IFCDOOR(").count - 1, 1)
        XCTAssertEqual(ifc.components(separatedBy: "=IFCWINDOW(").count - 1, 1)
        XCTAssertEqual(ifc.components(separatedBy: "=IFCFURNITURE(").count - 1, 1)
        XCTAssertTrue(ifc.contains("'Door''s 1'"))
        let ids = ifc.split(separator: "\n")
            .filter { $0.hasPrefix("#") }
            .map { String($0.prefix(while: { $0 != "=" })) }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertGreaterThan(ids.count, 50)
    }

    private func count(_ type: String, in ifc: String) -> Int { ifc.components(separatedBy: "=\(type)(").count - 1 }

    /// The parts Revit needs to make native walls with hosted doors and windows.
    func testIFCHostsDoorsAndWindowsInWalls() {
        let ifc = IFCWriter.build(elements: PlanTools.solidWalls(room()), projectName: "Test site", fileName: "test.ifc")
        XCTAssertEqual(count("IFCOPENINGELEMENT", in: ifc), 2)
        XCTAssertEqual(count("IFCRELVOIDSELEMENT", in: ifc), 2)
        XCTAssertEqual(count("IFCRELFILLSELEMENT", in: ifc), 2)
        XCTAssertEqual(count("IFCMATERIALLAYERSETUSAGE", in: ifc), 1, "four walls share one build-up")
        XCTAssertEqual(ifc.components(separatedBy: "'Axis','Curve2D'").count - 1, 4)
        XCTAssertEqual(count("IFCWALLTYPE", in: ifc), 1)
        XCTAssertEqual(ifc.components(separatedBy: "'Scanned wall 100 mm (thickness assumed)'").count - 1, 6, "4 walls, layer set, type")
    }

    func testIFCOpeningIsAHoleInItsWall() {
        let opening = BoxElement(kind: .opening, name: "O", center: Vec3(1, 0, 1.05), xAxis: Vec3(1, 0, 0), length: 1, height: 2.1, thickness: 0)
        var ifc = IFCWriter.build(elements: PlanTools.solidWalls(room() + [opening]), projectName: "T", fileName: "t.ifc")
        XCTAssertEqual(count("IFCOPENINGELEMENT", in: ifc), 3)
        XCTAssertEqual(count("IFCBUILDINGELEMENTPROXY", in: ifc), 0)
        var loose = opening
        loose.center = Vec3(40, 0, 1.05)
        ifc = IFCWriter.build(elements: PlanTools.solidWalls(room() + [loose]), projectName: "T", fileName: "t.ifc")
        XCTAssertEqual(count("IFCOPENINGELEMENT", in: ifc), 2)
        XCTAssertEqual(count("IFCBUILDINGELEMENTPROXY", in: ifc), 1, "no wall there: kept as it was scanned")
    }

    func testIFCStoreyIsAtTheFootOfTheWalls() {
        let low = room().map { e -> BoxElement in
            var m = e
            m.center.z -= 1.37
            return m
        }
        let ifc = IFCWriter.build(elements: PlanTools.solidWalls(low), projectName: "T", fileName: "t.ifc")
        XCTAssertTrue(ifc.contains(".ELEMENT.,-1.370000);"), "storey elevation")
        XCTAssertTrue(ifc.contains("IFCCARTESIANPOINT((0.000000,0.000000,-1.370000))"), "storey placement")
        XCTAssertTrue(ifc.contains("IFCCARTESIANPOINT((2.000000,-0.050000,0.000000))"), "walls stand on it")
    }

    func testIFCNamesEveryLineOnceAndPointsOnlyToExistingLines() {
        let kinds: [BoxElement.Kind] = [.beam, .column, .slab, .duct, .pipe, .cableTray, .equipment, .fireProtection]
        let more = kinds.enumerated().map { i, kind in
            BoxElement(kind: kind, name: kind.rawValue, center: Vec3(2, 1.5, Double(i) / 4), xAxis: Vec3(0.6, 0.8, 0), length: 2, height: 0.2, thickness: 0.2)
        }
        let ifc = IFCWriter.build(elements: PlanTools.solidWalls(room() + more), projectName: "T", fileName: "t.ifc")
        var known = Set<Substring>(), used = Set<Substring>()
        for line in ifc.split(separator: "\n") where line.hasPrefix("#") {
            let parts = line.split(separator: "=", maxSplits: 1)
            XCTAssertTrue(known.insert(parts[0]).inserted)
            for word in parts[1].split(whereSeparator: { ",()".contains($0) }) where word.hasPrefix("#") { used.insert(word) }
        }
        XCTAssertTrue(used.isSubset(of: known), "unknown lines: \(used.subtracting(known))")
        for type in ["IFCBEAM", "IFCCOLUMN", "IFCSLAB", "IFCDUCTSEGMENT", "IFCPIPESEGMENT", "IFCCABLECARRIERSEGMENT"] {
            XCTAssertEqual(count(type, in: ifc), 1, type)
        }
        XCTAssertEqual(count("IFCDISTRIBUTIONELEMENT", in: ifc), 2, "equipment and fire protection without a known trade")
        XCTAssertEqual(count("IFCCIRCLEPROFILEDEF", in: ifc), 1, "a pipe as wide as it is high is round")
    }

    /// An L-shaped room: the middle of all walls lies outside or on the wrong side for some of them.
    func testWallsGrowAwayFromAnLShapedRoom() {
        let corners: [(Double, Double)] = [(0, 0), (8, 0), (8, 2), (2, 2), (2, 7), (0, 7)]
        for turned in [0.0, 0.4, 2.1] {
            let points = corners.map { x, y in Vec3(x * cos(turned) - y * sin(turned), x * sin(turned) + y * cos(turned), 0) }
            let walls = points.indices.map { i -> BoxElement in
                let a = points[i], b = points[(i + 1) % points.count]
                return BoxElement(kind: .wall, name: "\(i)", center: (a + b) / 2, xAxis: (b - a).normalized, length: (b - a).length, height: 2.7, thickness: 0)
            }
            // The corners run anticlockwise, so the room is on the left of every wall.
            for (face, solid) in zip(walls, PlanTools.solidWalls(walls)) {
                XCTAssertEqual(solid.scannedSide, 1, "wall \(face.name)")
                XCTAssertEqual((solid.center - face.center).dot(face.planNormal), -0.05, accuracy: 1e-9, "wall \(face.name) grows into the room")
            }
        }
    }

    /// Typing the real wall thickness must not move the face that was scanned.
    func testMeasuredThicknessKeepsTheScannedFace() {
        let solid = PlanTools.solidWalls(room())
        for wall in solid.prefix(4) {
            let face = { (e: BoxElement) in e.center + e.planNormal * (PlanTools.scannedSide(of: e, among: solid) * e.thickness / 2) }
            let thick = PlanTools.withThickness(0.23, wall, among: solid)
            XCTAssertEqual(thick.thickness, 0.23)
            XCTAssertEqual((face(thick) - face(wall)).length, 0, accuracy: 1e-9)
            XCTAssertEqual((thick.center - wall.center).length, 0.065, accuracy: 1e-9)
            XCTAssertFalse(thick.isThicknessAssumed)
        }
        let table = solid[6]
        XCTAssertEqual(PlanTools.withThickness(1.2, table, among: solid).center, table.center, "furniture grows about its centre")
    }

    /// Files from builds before 7 have no `scannedSide`; the side must be the one those builds used.
    func testOldWallsKeepTheirScannedSide() throws {
        let solid = PlanTools.solidWalls(room())
        let old = try JSONDecoder().decode([BoxElement].self, from: JSONEncoder().encode(solid.map { e -> BoxElement in
            var m = e
            m.scannedSide = nil
            return m
        }))
        XCTAssertNil(old[0].scannedSide)
        for (a, b) in zip(old, solid) where a.kind == .wall {
            XCTAssertEqual(PlanTools.scannedSide(of: a, among: old), b.scannedSide)
        }
        XCTAssertEqual(PlanDrawing.dxf(old).components(separatedBy: "\nA-WALL\n").count, PlanDrawing.dxf(solid).components(separatedBy: "\nA-WALL\n").count)
    }

    func testAssumedThicknessIsTracked() {
        var wall = BoxElement(kind: .wall, name: "W", center: .zero, xAxis: Vec3(1, 0, 0), length: 4, height: 2.7, thickness: 0)
        XCTAssertTrue(wall.isThicknessAssumed, "no thickness observed")
        wall = PlanTools.solidWalls([wall, BoxElement(kind: .wall, name: "W2", center: Vec3(0, 3, 0), xAxis: Vec3(1, 0, 0),
                                                       length: 4, height: 2.7, thickness: 0)])[0]
        XCTAssertTrue(wall.isThicknessAssumed, "placeholder from solidWalls")
        XCTAssertTrue(wall.confidence?.contains("only the room-side face was scanned") == true)
        wall.thickness = 0.23
        XCTAssertFalse(wall.isThicknessAssumed, "a corrected, measured thickness is no longer assumed")
    }

    func testDXFSeparatesScannedFaceFromAssumedThickness() {
        let dxf = PlanDrawing.dxf(PlanTools.solidWalls(room()))
        XCTAssertTrue(dxf.hasPrefix("0\nSECTION\n2\nHEADER"))
        XCTAssertTrue(dxf.contains("\nA-WALL-ASSUMED-THK\n"))
        XCTAssertTrue(dxf.contains("\nA-WALL\n"), "the scanned face stays on the measured layer")
        XCTAssertTrue(dxf.contains("UNITS: METRES"))
        XCTAssertTrue(dxf.contains("NOT CERTIFIED AS-BUILT"))
        XCTAssertTrue(dxf.contains("WALL THICKNESS ASSUMED, NOT MEASURED"))
        XCTAssertTrue(dxf.hasSuffix("0\nEOF\n"))
    }

    func testDXFWithMeasuredWallsHasNoAssumedLayer() {
        let measured = room().map { e -> BoxElement in
            var m = e
            if m.kind == .wall { m.thickness = 0.2 }
            return m
        }
        let dxf = PlanDrawing.dxf(measured)
        XCTAssertFalse(dxf.contains("A-WALL-ASSUMED-THK"))
        XCTAssertTrue(dxf.contains("UNITS: METRES"))
    }

    func testDXFMarksHiddenWallPartsAsInferred() {
        let walls = PlanTools.solidWalls(room())
        var unseen = [[ClosedRange<Double>]](repeating: [], count: walls.count)
        unseen[0] = [0.5...1.5]
        let dxf = PlanDrawing.dxf(walls, unseen: unseen)
        XCTAssertTrue(dxf.contains("\nA-WALL-INFERRED\n"))
        XCTAssertTrue(dxf.contains("POSITION NOT MEASURED"))
        XCTAssertTrue(dxf.contains("\nA-WALL\n"), "the seen parts stay on the measured layer")
        let plain = PlanDrawing.dxf(walls)
        XCTAssertFalse(plain.contains("A-WALL-INFERRED"))
        XCTAssertFalse(plain.contains("POSITION NOT MEASURED"))
    }

    func testIFCStatesNoticeAndAssumedDimensions() {
        let ifc = IFCWriter.build(elements: PlanTools.solidWalls(room()), projectName: "Test site", fileName: "test.ifc")
        XCTAssertTrue(ifc.contains("FILE_DESCRIPTION(('ViewDefinition [DesignTransferView]','Phone scan reference model in metres. Not certified as-built."))
        XCTAssertTrue(ifc.contains("=IFCPROJECT(") && ifc.contains("'Test site','Phone scan reference model"))
        XCTAssertEqual(ifc.components(separatedBy: "Wall thickness assumed (0.1 m)").count - 1, 4)
        XCTAssertTrue(ifc.contains("Thickness not observed; 0.050000 m placeholder"), "door with no thickness")
    }

    private var hard: [BoxElement] { FixtureExportTests.hard }
    private func hardIFC() -> String { IFCWriter.build(elements: hard, projectName: "Büro 東京", fileName: "h.ifc") }

    /// The line of the element with this name.
    private func line(_ name: String, in ifc: String) throws -> String {
        String(try XCTUnwrap(ifc.split(separator: "\n").first { $0.contains("'\(name)'") && !$0.contains("PROPERTY") }, name))
    }

    func testIFCKeepsRoundSlopingUprightAndSmallElements() throws {
        let ifc = hardIFC()
        // Column, two risers, small pipe, round duct.
        XCTAssertEqual(count("IFCCIRCLEPROFILEDEF", in: ifc), 5)
        XCTAssertTrue(ifc.contains("IFCDIRECTION((0.866025,0.000000,0.500000))"), "30 degree beam")
        XCTAssertTrue(ifc.contains("IFCDIRECTION((-0.173648,0.000000,0.984808))"), "10 degree roof")
        XCTAssertTrue(ifc.contains(",0.005000);"), "a pipe of 10 mm")
        XCTAssertTrue(try line("Small pipe", in: ifc).contains("=IFCPIPESEGMENT("))
        XCTAssertTrue(try line("Sloping roof", in: ifc).contains(".ROOF."))
    }

    func testIFCUsesTheTypeAndNotTheName() throws {
        let ifc = hardIFC()
        XCTAssertTrue(try line("Sprinkler valve", in: ifc).contains("=IFCDISTRIBUTIONELEMENT("), "the name alone says nothing")
        XCTAssertEqual(count("IFCSWITCHINGDEVICE", in: ifc), 1)
        XCTAssertTrue(ifc.contains("'Büro".replacingOccurrences(of: "ü", with: "\\X2\\00FC\\X0\\")))
        XCTAssertTrue(ifc.contains("\\X2\\67714EAC\\X0\\"), "Tokyo in its own script")
        XCTAssertTrue(ifc.utf8.allSatisfy { $0 < 127 })
    }

    func testExportsSayWhatIsUncheckedLeftOutOrMissing() throws {
        let ifc = hardIFC(), dxf = PlanDrawing.dxf(hard)
        XCTAssertTrue(try line("Detected beam", in: ifc).contains("not checked by a person"))
        XCTAssertTrue(ifc.contains("'Review',$,IFCTEXT('Not checked by a person')"))
        XCTAssertFalse(ifc.contains("'Left out'"))
        XCTAssertTrue(ifc.contains("Not included, no valid size: No size."))
        XCTAssertTrue(dxf.contains("\nS-BEAM-UNCHECKED\n"))
        XCTAssertFalse(dxf.contains("Left out"))
        XCTAssertTrue(dxf.contains("1 ELEMENT(S) WERE LEFT OUT"))
        XCTAssertTrue(dxf.contains("NO VALID SIZE: NO SIZE."))
        let plain = PlanDrawing.dxf(PlanTools.solidWalls(room()))
        XCTAssertFalse(plain.contains("UNCHECKED"))
    }

    /// Revit, Navisworks and other programs update a linked model by these IDs.
    func testIFCKeepsItsIDsWhenExportedAgain() {
        func ids(_ ifc: String) -> [String] {
            ifc.split(separator: "\n").compactMap { line in
                guard let at = line.range(of: "('") else { return nil }
                let id = line[at.upperBound...].prefix(23)
                return id.count == 23 && id.last == "'" ? String(id.dropLast()) : nil
            }
        }
        let first = ids(hardIFC())
        XCTAssertGreaterThan(first.count, 40)
        XCTAssertEqual(Set(first).count, first.count, "no ID twice")
        XCTAssertEqual(first, ids(hardIFC()))
        var moved = BoxElement.withIDs(hard)
        moved[4].center.x += 1
        let second = ids(IFCWriter.build(elements: moved, projectName: "Büro 東京", fileName: "h.ifc"))
        XCTAssertEqual(first, second, "an element that was moved is still the same element")
    }

    func testRoomsAreInTheModelAndOnThePlan() {
        let walls = PlanTools.solidWalls(room())
        let ifc = IFCWriter.build(elements: walls, projectName: "T", fileName: "t.ifc"), dxf = PlanDrawing.dxf(walls)
        XCTAssertEqual(count("IFCSPACE", in: ifc), 1)
        XCTAssertTrue(ifc.contains("IFCQUANTITYAREA('NetFloorArea',$,$,12.000000,$)"), "4 x 3 m between the wall faces")
        XCTAssertTrue(dxf.contains("\n12.00 m2\n"))
        // One side missing: no room, so no area that somebody could rely on.
        let open = walls.filter { $0.name != "E" }
        XCTAssertEqual(count("IFCSPACE", in: IFCWriter.build(elements: open, projectName: "T", fileName: "t.ifc")), 0)
        XCTAssertFalse(PlanDrawing.dxf(open).contains(" m2"))
    }

    func testDXFDrawsRoundAndSlopingElementsAtTheirRealSize() {
        let dxf = PlanDrawing.dxf(hard)
        XCTAssertEqual(dxf.components(separatedBy: "\nAcDbCircle\n").count - 1, 3, "column and two risers")
        XCTAssertTrue(dxf.contains("\nAcDbCircle\n10\n2.0000\n20\n2.0000\n30\n0.0\n40\n0.2000\n"))
        XCTAssertTrue(dxf.contains("DIA 0.010 L 5.000"))
        XCTAssertTrue(dxf.contains("SLOPE 30.0 DEG"))
        XCTAssertTrue(dxf.contains("\n3.5050\n"), "a 10 mm pipe is drawn 10 mm wide")
        XCTAssertTrue(dxf.contains("\\U+4F60\\U+597D"))
        XCTAssertFalse(dxf.lowercased().contains("nan"))
    }

    func testDXFCutsWallsAtDoorsAndInventsNoSwing() {
        let wall = BoxElement(kind: .wall, name: "W", center: Vec3(3, 0, 1.5), xAxis: Vec3(1, 0, 0), length: 6, height: 3, thickness: 0.2)
        let door = BoxElement(kind: .door, name: "D", center: Vec3(1.5, 0, 1), xAxis: Vec3(1, 0, 0), length: 1, height: 2, thickness: 0)
        func lines(_ dxf: String, _ layer: String) -> [[Double]] {
            dxf.components(separatedBy: "\n0\nLINE\n").dropFirst().filter { $0.contains("\n8\n\(layer)\n") }.map { part in
                let rows = part.components(separatedBy: "\n")
                let start = rows.firstIndex(of: "AcDbLine")! + 1
                return [1, 3, 7, 9].map { Double(rows[start + $0])! }
            }
        }
        let dxf = PlanDrawing.dxf([wall, door])
        let drawn = lines(dxf, "A-WALL")
        XCTAssertEqual(drawn.count, 8, "two pieces of wall")
        XCTAssertFalse(drawn.contains { min($0[0], $0[2]) < 1.5 && max($0[0], $0[2]) > 1.5 }, "nothing crosses the door")
        XCTAssertEqual(lines(dxf, "A-DOOR"), [[1, 0, 2, 0]], "closed door, no leaf")
        XCTAssertTrue(dxf.contains("SWING WERE NOT MEASURED"))
        XCTAssertEqual(PlanDrawing.remaining(5, [1...2, 1.5...3, 4.9995...5]), [0...1, 3...4.9995])
        XCTAssertEqual(PlanDrawing.remaining(5, [0...5]), [])
    }

    func testGLBColoursAreLinear() throws {
        var cloud = PointCloud()
        cloud.append(.zero, r: 0, g: 128, b: 255)
        let bytes = [UInt8](try GLB.points(cloud))
        // Black, middle grey (21.6 % of the light) and white, then opacity.
        let expected: [UInt16] = [0, 14146, 65535, 65535]
        let wanted = expected.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
        XCTAssertTrue(bytes.indices.contains { Array(bytes[$0...].prefix(8)) == wanted })
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("\"componentType\":5123"))
    }

    func testIFCGuid() {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        XCTAssertEqual(IFCGuid.compress(zero), String(repeating: "0", count: 22))
        let ff = UUID(uuid: (255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255))
        XCTAssertEqual(IFCGuid.compress(ff), "3" + String(repeating: "$", count: 21))
        XCTAssertEqual(IFCGuid.new().count, 22)
    }
}

final class LaserMeterTests: XCTestCase {
    private func floatBytes(_ v: Float) -> [UInt8] {
        let bits = v.bitPattern
        return [UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8(bits >> 24)]
    }

    func testBoschMeasurementPacket() throws {
        let packet: [UInt8] = [0xC0, 0x55, 0x10, 0x06, 0x00, 0x00, 0x00] + floatBytes(2.345) + [0x00, 0x00]
        let v = try XCTUnwrap(LaserMeterBLE.parse(characteristic: LaserMeterBLE.boschCharacteristic.lowercased(), bytes: packet))
        XCTAssertEqual(v, 2.345, accuracy: 1e-6)
        XCTAssertNil(LaserMeterBLE.parse(characteristic: LaserMeterBLE.boschCharacteristic,
                                         bytes: LaserMeterBLE.boschEnableSync))
    }

    func testLeicaDistance() throws {
        let v = try XCTUnwrap(LaserMeterBLE.parse(characteristic: "3AB10101-F831-4395-B29D-570977D5BF94",
                                                  bytes: floatBytes(3.21)))
        XCTAssertEqual(v, 3.21, accuracy: 1e-6)
        XCTAssertNil(LaserMeterBLE.parse(characteristic: "2A19", bytes: floatBytes(3.21)))
        XCTAssertNil(LaserMeterBLE.parse(characteristic: "3AB10101-F831-4395-B29D-570977D5BF94",
                                         bytes: floatBytes(-1)))
    }
}
