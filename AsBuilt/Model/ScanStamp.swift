import Foundation

/// Tells whether the points of a scan are still those an accuracy check was made with.
///
/// Deciding about a held part writes `fused.ply` again. Distances that were tapped before that belong to the older
/// points. The stamp is the file size and a checksum of 64 blocks spread over the file, so it stays the same when the
/// file is only copied or restored from a backup, and is quick enough for a list of scans.
enum ScanStamp {
    static func of(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        let block: UInt64 = 4096, blocks: UInt64 = 64
        var sum: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a
        for i in 0..<blocks {
            let at = size <= block * blocks ? i * block : (size - block) / (blocks - 1) * i
            if at >= size { break }
            guard (try? handle.seek(toOffset: at)) != nil, let data = try? handle.read(upToCount: Int(block)) else { return nil }
            for byte in data { sum = (sum ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        }
        return "\(size)-\(String(sum, radix: 16))"
    }

    /// The points of a scan folder.
    static func ofScan(in dir: URL) -> String? { of(dir.appendingPathComponent("fused.ply")) }
}
