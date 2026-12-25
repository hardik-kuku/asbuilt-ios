import Foundation

/// ASTM E57 1.0 point cloud: XYZ in metres (Z up) and 8-bit RGB, one scan, uncompressed bitpack codec.
/// Opens in Autodesk ReCap (and Revit through ReCap), Leica Cyclone, CloudCompare and other E57 readers.
///
/// File layout (the logical stream is split into 1024-byte pages: 1020 data bytes + CRC-32C):
///   48-byte file header · CompressedVector section (32-byte header + data packets) · XML description.
/// The layout was validated against libE57Format: identical points read back, and a corrupted byte is rejected.
public enum E57 {
    public struct EmptyCloudError: LocalizedError {
        public var errorDescription: String? { "E57 export needs at least one point." }
    }

    static let pageSize = 1024
    static let payloadSize = 1020
    /// 4000 points × 15 bytes + headers stays under the 64 KiB packet limit.
    static let pointsPerPacket = 4000
    static let fileHeaderSize = 48
    static let sectionHeaderSize = 32

    public static func write(_ cloud: PointCloud, name: String = "Enhcept AsBuilt scan", guid: UUID = UUID()) throws -> Data {
        let n = cloud.count
        guard n > 0 else { throw EmptyCloudError() }

        var xs = [Float](), ys = [Float](), zs = [Float]()
        xs.reserveCapacity(n); ys.reserveCapacity(n); zs.reserveCapacity(n)
        var lo = Vec3(Double.infinity, Double.infinity, Double.infinity)
        var hi = Vec3(-Double.infinity, -Double.infinity, -Double.infinity)
        for i in 0..<n {
            let p = cloud.point(i).zUp
            xs.append(Float(p.x)); ys.append(Float(p.y)); zs.append(Float(p.z))
            lo = Vec3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
            hi = Vec3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
        }

        // Data packets: one bytestream per field (x, y, z as float32; r, g, b as 8-bit integers).
        var packets = ByteWriter(capacity: n * 15 + (n / pointsPerPacket + 1) * 24)
        var start = 0
        while start < n {
            let end = min(n, start + pointsPerPacket)
            let k = end - start
            let lengths = [4 * k, 4 * k, 4 * k, k, k, k]
            let used = 6 + 2 * lengths.count + lengths.reduce(0, +)
            let packetLength = (used + 3) / 4 * 4
            packets.u8(1)                               // data packet
            packets.u8(0)                               // flags
            packets.u16(UInt16(packetLength - 1))
            packets.u16(UInt16(lengths.count))
            for length in lengths { packets.u16(UInt16(length)) }
            for i in start..<end { packets.f32(xs[i]) }
            for i in start..<end { packets.f32(ys[i]) }
            for i in start..<end { packets.f32(zs[i]) }
            for channel in 0..<3 {
                for i in start..<end { packets.u8(cloud.colors[3 * i + channel]) }
            }
            for _ in used..<packetLength { packets.u8(0) }
            start = end
        }

        let sectionLogical = fileHeaderSize
        let sectionLength = sectionHeaderSize + packets.count
        let xml = Data(xmlText(count: n, name: name, guid: guid, lo: lo, hi: hi,
                               sectionOffset: physical(sectionLogical)).utf8)
        let xmlLogical = sectionLogical + sectionLength
        let pages = (xmlLogical + xml.count + payloadSize - 1) / payloadSize

        var stream = ByteWriter(capacity: pages * payloadSize)
        stream.ascii("ASTM-E57")
        stream.u32(1)                                   // major version
        stream.u32(0)                                   // minor version
        stream.u64(UInt64(pages * pageSize))            // physical file length
        stream.u64(UInt64(physical(xmlLogical)))
        stream.u64(UInt64(xml.count))
        stream.u64(UInt64(pageSize))
        precondition(stream.count == sectionLogical, "E57 header size mismatch")
        stream.u8(1)                                    // compressed vector section
        for _ in 0..<7 { stream.u8(0) }
        stream.u64(UInt64(sectionLength))
        stream.u64(UInt64(physical(sectionLogical + sectionHeaderSize)))
        stream.u64(0)                                   // no index packets
        stream.append(packets.bytes)
        precondition(stream.count == xmlLogical, "E57 section size mismatch")
        stream.append(xml)
        while stream.count < pages * payloadSize { stream.u8(0) }

        var out = [UInt8]()
        out.reserveCapacity(pages * pageSize)
        let bytes = stream.bytes
        for p in 0..<pages {
            let page = bytes[(p * payloadSize)..<((p + 1) * payloadSize)]
            out.append(contentsOf: page)
            let crc = crc32c(page)
            out.append(UInt8(truncatingIfNeeded: crc >> 24))   // libE57Format stores the checksum big-endian
            out.append(UInt8(truncatingIfNeeded: crc >> 16))
            out.append(UInt8(truncatingIfNeeded: crc >> 8))
            out.append(UInt8(truncatingIfNeeded: crc))
        }
        return Data(out)
    }

    /// Physical file offset of a logical stream offset (each page holds 1020 data bytes).
    static func physical(_ logical: Int) -> Int {
        (logical / payloadSize) * pageSize + logical % payloadSize
    }

    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0x82F6_3B78 : c >> 1 }
        return c
    }

    /// CRC-32C (Castagnoli), as required for E57 pages.
    public static func crc32c<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    static func cdata(_ s: String) -> String {
        "<![CDATA[" + s.replacingOccurrences(of: "]]>", with: "]] >") + "]]>"
    }

    static func xmlText(count: Int, name: String, guid: UUID, lo: Vec3, hi: Vec3, sectionOffset: Int) -> String {
        func bound(_ tag: String, _ v: Double) -> String { "<\(tag) type=\"Float\">\(v)</\(tag)>" }
        func channel(_ c: String) -> String {
            "<color\(c)Minimum type=\"Integer\">0</color\(c)Minimum><color\(c)Maximum type=\"Integer\">255</color\(c)Maximum>"
        }
        func field(_ tag: String) -> String { "<\(tag) type=\"Float\" precision=\"single\"/>" }
        func colour(_ tag: String) -> String { "<\(tag) type=\"Integer\" minimum=\"0\" maximum=\"255\"/>" }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <e57Root type="Structure" xmlns="http://www.astm.org/COMMIT/E57/2010-e57-v1.0">
        <formatName type="String">\(cdata("ASTM E57 3D Imaging Data File"))</formatName>
        <guid type="String">\(cdata("{" + UUID().uuidString + "}"))</guid>
        <versionMajor type="Integer">1</versionMajor>
        <versionMinor type="Integer">0</versionMinor>
        <coordinateMetadata type="String"></coordinateMetadata>
        <data3D type="Vector" allowHeterogeneousChildren="1">
        <vectorChild type="Structure">
        <guid type="String">\(cdata("{" + guid.uuidString + "}"))</guid>
        <name type="String">\(cdata(name))</name>
        <description type="String">\(cdata("iPhone LiDAR scan in metres, Z up. Phone scan reference data; not certified as-built."))</description>
        <cartesianBounds type="Structure">
        \(bound("xMinimum", lo.x))\(bound("xMaximum", hi.x))
        \(bound("yMinimum", lo.y))\(bound("yMaximum", hi.y))
        \(bound("zMinimum", lo.z))\(bound("zMaximum", hi.z))
        </cartesianBounds>
        <colorLimits type="Structure">
        \(channel("Red"))\(channel("Green"))\(channel("Blue"))
        </colorLimits>
        <points type="CompressedVector" fileOffset="\(sectionOffset)" recordCount="\(count)">
        <prototype type="Structure">
        \(field("cartesianX"))\(field("cartesianY"))\(field("cartesianZ"))
        \(colour("colorRed"))\(colour("colorGreen"))\(colour("colorBlue"))
        </prototype>
        <codecs type="Vector" allowHeterogeneousChildren="1"></codecs>
        </points>
        </vectorChild>
        </data3D>
        <images2D type="Vector" allowHeterogeneousChildren="1"></images2D>
        </e57Root>

        """
    }
}
