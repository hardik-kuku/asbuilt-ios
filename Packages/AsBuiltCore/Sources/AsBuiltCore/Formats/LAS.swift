import Foundation

/// LAS 1.2, point data format 2 (XYZ + RGB), Z up, 0.1 mm resolution.
/// Opens in Revit / Autodesk ReCap, Civil 3D, CloudCompare, QGIS, Navisworks (via ReCap).
public enum LAS {
    public static let headerSize = 227
    public static let recordLength = 26

    public static func write(_ cloud: PointCloud, date: Date = Date(), software: String = "Enhcept AsBuilt") -> Data {
        let n = cloud.count
        var pts: [Vec3] = []
        pts.reserveCapacity(n)
        var lo = Vec3(Double.infinity, Double.infinity, Double.infinity)
        var hi = Vec3(-Double.infinity, -Double.infinity, -Double.infinity)
        for i in 0..<n {
            let p = cloud.point(i).zUp
            pts.append(p)
            lo = Vec3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z))
            hi = Vec3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
        }
        if n == 0 {
            lo = .zero
            hi = .zero
        }
        let scale = 0.0001
        let offset = Vec3(lo.x.rounded(.down), lo.y.rounded(.down), lo.z.rounded(.down))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let year = calendar.component(.year, from: date)

        var w = ByteWriter(capacity: headerSize + n * recordLength)
        w.ascii("LASF")
        w.u16(0)                        // file source ID
        w.u16(0)                        // global encoding
        w.u32(0); w.u16(0); w.u16(0)    // project GUID
        w.fixedASCII("", length: 8)
        w.u8(1); w.u8(2)                // version 1.2
        w.fixedASCII("Enhcept AsBuilt iPhone LiDAR", length: 32)
        w.fixedASCII(software, length: 32)
        w.u16(UInt16(clamping: dayOfYear))
        w.u16(UInt16(clamping: year))
        w.u16(UInt16(headerSize))
        w.u32(UInt32(headerSize))       // offset to point data (no VLRs)
        w.u32(0)                        // number of VLRs
        w.u8(2)                         // point data format 2
        w.u16(UInt16(recordLength))
        w.u32(UInt32(clamping: n))
        w.u32(UInt32(clamping: n)); w.u32(0); w.u32(0); w.u32(0); w.u32(0) // points by return
        w.f64(scale); w.f64(scale); w.f64(scale)
        w.f64(offset.x); w.f64(offset.y); w.f64(offset.z)
        w.f64(hi.x); w.f64(lo.x)
        w.f64(hi.y); w.f64(lo.y)
        w.f64(hi.z); w.f64(lo.z)
        precondition(w.count == headerSize, "LAS header size mismatch")

        for i in 0..<n {
            let p = pts[i]
            w.i32(Int32(clamping: Int64(((p.x - offset.x) / scale).rounded())))
            w.i32(Int32(clamping: Int64(((p.y - offset.y) / scale).rounded())))
            w.i32(Int32(clamping: Int64(((p.z - offset.z) / scale).rounded())))
            let r = cloud.colors[3 * i], g = cloud.colors[3 * i + 1], b = cloud.colors[3 * i + 2]
            let luminance = (299 * UInt32(r) + 587 * UInt32(g) + 114 * UInt32(b)) / 1000
            w.u16(UInt16(luminance * 257))  // intensity from brightness
            w.u8(0b0000_1001)               // return 1 of 1
            w.u8(1)                         // class 1 = unclassified
            w.i8(0)                         // scan angle
            w.u8(0)                         // user data
            w.u16(1)                        // point source ID
            w.u16(UInt16(r) * 257)
            w.u16(UInt16(g) * 257)
            w.u16(UInt16(b) * 257)
        }
        return w.data
    }
}
