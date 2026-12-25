import Foundation

/// Files that make a detailed scan recoverable when the app is closed before the scan is finished.
///
/// While it runs, every finished piece (about eight seconds) goes to `live/` in the scan folder. The pieces of a pass are
/// removed once the pass itself is saved, and the folder once the scan is.
public struct LiveScan: Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        public var voxelSize: Double
        public var maxDepth: Double

        public init(voxelSize: Double, maxDepth: Double) {
            self.voxelSize = voxelSize
            self.maxDepth = maxDepth
        }
    }

    /// What could be put back together.
    public struct Rescued: Sendable {
        public let settings: Settings
        /// Points for fused.ply.
        public let cloud: PointCloud
        /// Passes that went into `cloud`.
        public let passes: Int
        /// The pass that was open. It was never compared with the earlier ones, so it is held for review like any other
        /// doubtful pass: its points, the entry for pass-review.json and the file alignment-passN.json.
        public let unchecked: Unchecked?
    }

    public struct Unchecked: Sendable {
        public let points: PointCloud
        public let review: PassReview
        public let alignment: PassAlignment
    }

    private let scan: URL
    private let folder: URL

    /// - Parameter scan: the scan folder.
    public init(scan: URL) {
        self.scan = scan
        folder = scan.appendingPathComponent("live", isDirectory: true)
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: file("settings.json").path) }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    // MARK: While scanning

    public func begin(_ settings: Settings) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(settings).write(to: file("settings.json"), options: .atomic)
    }

    public func save(_ piece: WeightedCloud, pass: Int, number: Int) throws {
        try piece.encode().write(to: file("piece-\(pass)-\(number).bin"), options: .atomic)
    }

    /// Call when the pass has been saved in its own files.
    public func removePieces(ofPass pass: Int) {
        for p in pieces() where p.pass == pass { try? FileManager.default.removeItem(at: p.url) }
    }

    /// Call when the whole scan has been saved.
    public func remove() {
        guard exists else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func pieces() -> [(pass: Int, number: Int, url: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let found = files.compactMap { (url: URL) -> (pass: Int, number: Int, url: URL)? in
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
            guard url.pathExtension == "bin", parts.count == 3, parts[0] == "piece",
                  let pass = Int(parts[1]), let number = Int(parts[2]) else { return nil }
            return (pass: pass, number: number, url: url)
        }
        return found.sorted { ($0.pass, $0.number) < ($1.pass, $1.number) }
    }

    // MARK: After the app was closed

    /// Puts the scan back together from the passes that were saved and the pieces of the open one. Nil when there is
    /// nothing to rescue. Changes no file. Damaged pieces are left out.
    public func rescue() throws -> Rescued? {
        guard exists else { return nil }
        let settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: file("settings.json")))
        guard settings.voxelSize.isFinite, settings.voxelSize > 0.0005 else { throw FormatError.badFile("live/settings.json") }

        let reviews = (try? JSONDecoder().decode([PassReview].self, from: Data(contentsOf: scan.appendingPathComponent("pass-review.json")))) ?? []
        let saved = Set(reviews.map(\.number))
        let closed = VoxelGrid(voxelSize: settings.voxelSize)
        var passes = 0
        for n in 1...max(1, reviews.count) {
            let url = scan.appendingPathComponent("pass\(n).ply")
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let cloud = try? PLY.readPointCloud(data) else { continue }
            closed.add(points: cloud.positions, colors: cloud.colors)
            passes += 1
        }

        // The app may have been closed after a pass was saved and before its pieces were removed.
        let left = pieces().filter { !saved.contains($0.pass) }
        let open = VoxelGrid(voxelSize: settings.voxelSize)
        for p in left {
            guard let data = try? Data(contentsOf: p.url), let piece = try? WeightedCloud.decode(data) else { continue }
            open.merge(piece)
        }
        let points = open.pointCloud(minObservations: 2)
        if passes == 0 {
            return points.isEmpty ? nil : Rescued(settings: settings, cloud: points, passes: 1, unchecked: nil)
        }
        let cloud = closed.pointCloud()
        guard let pass = left.first?.pass, let box = points.bounds() else {
            return Rescued(settings: settings, cloud: cloud, passes: passes, unchecked: nil)
        }
        let part = PassAlignment.Part(id: 1, kind: .uncertain, slices: [.init(first: 0, count: points.count, correction: nil)],
                                      low: box.min, high: box.max)
        let alignment = PassAlignment(pass: pass, noise: 0, tolerance: 0, pieces: [], parts: [part])
        var review = PassReview(number: pass, overlap: nil, included: false,
                                message: "The app was closed during this round, before it was compared with the earlier ones. It is kept separate")
        review.heldAreas = 1
        return Rescued(settings: settings, cloud: cloud, passes: passes,
                       unchecked: Unchecked(points: points, review: review, alignment: alignment))
    }
}

/// Where the phone was carried during a scan (Z up, metres). Saved as walk.json.
public struct ScanWalk: Codable, Equatable, Sendable {
    public private(set) var points: [Vec3]

    public init(points: [Vec3] = []) { self.points = points }

    /// Adds a camera position of the capture frame (Y up). Positions closer than 20 cm to the last one are skipped.
    public mutating func add(camera: Vec3) {
        let p = camera.zUp
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return }
        if let last = points.last, (last - p).length < 0.2 { return }
        points.append(p)
    }
}

extension WeightedCloud {
    private static let magic: UInt32 = 0x4350_5341 // "ASPC"

    /// Little-endian: magic, number of points, positions (Float32), colours (UInt8), counts (UInt16).
    public func encode() -> Data {
        let n = points.count
        var out = Data(capacity: 8 + n * 17)
        var head = ByteWriter(capacity: 8)
        head.u32(Self.magic)
        head.u32(UInt32(n))
        out.append(head.data)
        points.positions.withUnsafeBytes { out.append(contentsOf: $0.prefix(n * 12)) }
        points.colors.withUnsafeBytes { out.append(contentsOf: $0.prefix(n * 3)) }
        counts.withUnsafeBytes { out.append(contentsOf: $0.prefix(n * 2)) }
        return out
    }

    public static func decode(_ data: Data) throws -> WeightedCloud {
        let head = [UInt8](data.prefix(8))
        guard head.count == 8, readU32(head, 0) == magic else { throw FormatError.badFile("piece of a scan") }
        let n = Int(readU32(head, 4))
        guard data.count == 8 + n * 17 else { throw FormatError.truncated }
        func values<T>(_ type: T.Type, _ count: Int, from start: Int) -> [T] {
            let first = data.startIndex + start
            return [T](unsafeUninitializedCapacity: count) { buffer, filled in
                filled = data.copyBytes(to: buffer, from: first..<(first + count * MemoryLayout<T>.stride)) / MemoryLayout<T>.stride
            }
        }
        var out = WeightedCloud()
        guard n > 0 else { return out }
        out.points = PointCloud(positions: values(Float.self, 3 * n, from: 8), colors: values(UInt8.self, 3 * n, from: 8 + 12 * n))
        out.counts = values(UInt16.self, n, from: 8 + 15 * n)
        return out
    }
}
