import Foundation
import XCTest
@testable import AsBuiltCore

/// A backup that cannot be restored is the worst fault, so damaged and foreign files are tested as well.
final class ArchiveTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ArchiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func bytes(_ n: Int, seed: UInt64) -> Data {
        var r = SplitMix64(seed: seed)
        return Data((0..<n).map { _ in UInt8(Int(r.nextUnit() * 255)) })
    }

    private func archive(_ files: [(String, Data)]) throws -> URL {
        let url = folder.appendingPathComponent("a.zip")
        try? FileManager.default.removeItem(at: url)
        let w = try ZipWriter(url: url)
        for (name, data) in files { try w.add(data, as: name) }
        try w.finish()
        return url
    }

    func testRoundTrip() throws {
        let big = bytes(3_300_000, seed: 1)
        let source = folder.appendingPathComponent("fused.ply")
        try big.write(to: source)
        let url = folder.appendingPathComponent("p.zip")
        let w = try ZipWriter(url: url)
        try w.add(file: source, as: "Büro कार्यालय_1/Scans/fused.ply")
        try w.add(Data(), as: "Büro कार्यालय_1/empty.json")
        try w.finish()
        XCTAssertThrowsError(try ZipWriter(url: url), "never replaces a file")
        let r = try ZipReader(url: url)
        XCTAssertEqual(r.entries.map(\.path), ["Büro कार्यालय_1/Scans/fused.ply", "Büro कार्यालय_1/empty.json"])
        XCTAssertEqual(try r.data(of: r.entries[0]), big)
        XCTAssertEqual(try r.data(of: r.entries[1]).count, 0)
        let out = folder.appendingPathComponent("out.ply")
        try r.extract(r.entries[0], to: out)
        XCTAssertEqual(try Data(contentsOf: out), big)
    }

    func testUnsafePathsAreRefused() {
        for bad in ["../x", "a/../../x", "/etc/x", "C:/x", "a\\..\\..\\x", "", "a//b", "a/\u{1}b"] { XCTAssertFalse(ZipReader.isSafe(path: bad), bad) }
        for good in ["a/b.json", "Büro 1/x y.ply", "a/..b/c"] { XCTAssertTrue(ZipReader.isSafe(path: good), good) }
    }

    /// Every cut and thousands of flipped bytes: an error or the right data, never a crash or wrong data.
    func testDamage() throws {
        let content = [("a/one.json", Data("{\"x\": 1}".utf8)), ("a/two.bin", bytes(300, seed: 2))]
        let good = try Data(contentsOf: archive(content))
        let file = folder.appendingPathComponent("damaged.zip")
        func check(_ data: Data, _ what: String) throws {
            try data.write(to: file)
            guard let r = try? ZipReader(url: file) else { return }
            for e in r.entries {
                guard let got = try? r.data(of: e) else { continue }
                XCTAssertTrue(content.contains { $0.1 == got } || got.isEmpty, "\(what): wrong data for \(e.path)")
            }
        }
        for n in 0..<good.count { try check(good.prefix(n), "cut at \(n)") }
        var random = SplitMix64(seed: 3)
        for k in 0..<1500 {
            var d = good
            d[Int(random.nextUnit() * Double(good.count - 1))] ^= UInt8(1 << (k % 8))
            try check(d, "flip \(k)")
        }
    }

    /// Reads what other programs wrote, and leaves its own files for them. Run by hand with ASBUILT_ZIP_DIR.
    func testWithOtherPrograms() throws {
        guard let path = ProcessInfo.processInfo.environment["ASBUILT_ZIP_DIR"] else { throw XCTSkip("set ASBUILT_ZIP_DIR") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let zips = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "zip" && $0.lastPathComponent != "swift.zip" }
        XCTAssertFalse(zips.isEmpty)
        var seen = 0
        for zip in zips {
            let r = try ZipReader(url: zip)
            for e in r.entries where !e.isFolder {
                let name = e.path.split(separator: "/").last.map(String.init) ?? ""
                XCTAssertEqual(try r.data(of: e), try Data(contentsOf: dir.appendingPathComponent("src").appendingPathComponent(name)), "\(zip.lastPathComponent) \(e.path)")
                seen += 1
            }
        }
        print("entries compared: \(seen)")
        let w = try ZipWriter(url: dir.appendingPathComponent("swift.zip"))
        for f in try FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("src"), includingPropertiesForKeys: nil) {
            try w.add(file: f, as: "Projekt ü/\(f.lastPathComponent)")
        }
        for i in 0..<70_000 { try w.add(Data([UInt8(i % 251)]), as: "many/\(i).bin") }
        try w.finish()
    }
}
