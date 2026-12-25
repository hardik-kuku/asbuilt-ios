import Foundation

/// Text point clouds, Z up, metres with 0.1 mm resolution.
public enum TextCloud {
    /// "x y z r g b" per line. Revit (Insert > Point Cloud), ReCap, CloudCompare, Rhino.
    public static func xyz(_ cloud: PointCloud) -> Data {
        var t = DecimalText(capacity: cloud.count * 42)
        for i in 0..<cloud.count {
            let p = cloud.point(i).zUp
            t.fixed(p.x, decimals: 4); t.space()
            t.fixed(p.y, decimals: 4); t.space()
            t.fixed(p.z, decimals: 4); t.space()
            t.int(Int(cloud.colors[3 * i])); t.space()
            t.int(Int(cloud.colors[3 * i + 1])); t.space()
            t.int(Int(cloud.colors[3 * i + 2])); t.newline()
        }
        return t.data
    }

    /// Leica PTS: first line = point count, then "x y z intensity r g b".
    public static func pts(_ cloud: PointCloud) -> Data {
        var t = DecimalText(capacity: cloud.count * 44 + 16)
        t.int(cloud.count)
        t.newline()
        for i in 0..<cloud.count {
            let p = cloud.point(i).zUp
            t.fixed(p.x, decimals: 4); t.space()
            t.fixed(p.y, decimals: 4); t.space()
            t.fixed(p.z, decimals: 4); t.space()
            t.int(0); t.space()
            t.int(Int(cloud.colors[3 * i])); t.space()
            t.int(Int(cloud.colors[3 * i + 1])); t.space()
            t.int(Int(cloud.colors[3 * i + 2])); t.newline()
        }
        return t.data
    }

    /// CSV with header row (Excel, Python, GIS).
    public static func csv(_ cloud: PointCloud) -> Data {
        var t = DecimalText(capacity: cloud.count * 42 + 32)
        t.text("x,y,z,red,green,blue\n")
        for i in 0..<cloud.count {
            let p = cloud.point(i).zUp
            t.fixed(p.x, decimals: 4); t.byte(44)
            t.fixed(p.y, decimals: 4); t.byte(44)
            t.fixed(p.z, decimals: 4); t.byte(44)
            t.int(Int(cloud.colors[3 * i])); t.byte(44)
            t.int(Int(cloud.colors[3 * i + 1])); t.byte(44)
            t.int(Int(cloud.colors[3 * i + 2])); t.newline()
        }
        return t.data
    }
}
