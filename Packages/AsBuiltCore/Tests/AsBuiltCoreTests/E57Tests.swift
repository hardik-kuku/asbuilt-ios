import XCTest
@testable import AsBuiltCore

final class E57Tests: XCTestCase {
    func testCRC32CCheckValue() {
        XCTAssertEqual(E57.crc32c(Array("123456789".utf8)), 0xE306_9283)
    }

    func testFileStructureAndPageChecksums() throws {
        var cloud = PointCloud()
        for i in 0..<4001 { cloud.append(Vec3(Double(i) * 0.001, 1, -2), r: 10, g: 20, b: 30) }
        let bytes = [UInt8](try E57.write(cloud, name: "Test"))
        XCTAssertEqual(bytes.count % 1024, 0)
        XCTAssertEqual(String(decoding: bytes.prefix(8), as: UTF8.self), "ASTM-E57")
        for page in stride(from: 0, to: bytes.count, by: 1024) {
            let crc = bytes[(page + 1020)..<(page + 1024)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            XCTAssertEqual(crc, E57.crc32c(bytes[page..<(page + 1020)]), "page \(page / 1024)")
        }
        var logical = [UInt8]()
        for page in stride(from: 0, to: bytes.count, by: 1024) { logical += bytes[page..<(page + 1020)] }
        let xml = String(decoding: logical, as: UTF8.self)
        XCTAssertTrue(xml.contains("recordCount=\"4001\""))
        XCTAssertTrue(xml.contains("fileOffset=\"48\""))
        XCTAssertEqual(logical[48], 1, "compressed vector section")
        XCTAssertEqual(logical[80], 1, "first data packet")
    }

    func testEmptyCloudIsRejected() {
        XCTAssertThrowsError(try E57.write(PointCloud()))
    }
}
