import SwiftUI
import AsBuiltCore

/// Small single-colour picture of a scan, used in lists and in the report.
/// Only the opacity is stored, so the same picture works on white, black and paper.
enum CloudSnapshot {
    /// Cached picture for the scan folder; made from fused.ply when missing or outdated.
    static func image(for dir: URL) -> UIImage? {
        let source = dir.appendingPathComponent("fused.ply")
        guard let values = try? source.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), let date = values.contentModificationDate,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("ScanPictures", isDirectory: true)
        let url = folder.appendingPathComponent("\(dir.lastPathComponent)-\(Int(date.timeIntervalSince1970))-\(values.fileSize ?? 0)-v1.png")
        if let data = try? Data(contentsOf: url), let image = UIImage(data: data, scale: 2) { return image }
        guard let file = try? Data(contentsOf: source, options: .mappedIfSafe),
              let cloud = try? PLY.readPointCloud(file, maxPoints: 160_000), let made = render(cloud) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? made.pngData()?.write(to: url, options: .atomic)
        return made
    }

    /// Oblique view from above; near and dark points are more opaque. The ceiling is left out to show the inside.
    static func render(_ cloud: PointCloud, width: Int = 1100, height: Int = 640) -> UIImage? {
        guard let layers = CloudLayers(cloud) else { return nil }
        let theta = -layers.yaw + 0.6, pitch = 0.5
        let ct = cos(theta), st = sin(theta), cp = cos(pitch), sp = sin(pitch)
        var pts: [(u: Double, v: Double, d: Double, a: Double)] = []
        pts.reserveCapacity(cloud.count)
        for i in 0..<cloud.count {
            let fx = cloud.positions[3 * i], fy = cloud.positions[3 * i + 1], fz = cloud.positions[3 * i + 2]
            guard fx.isFinite, fy.isFinite, fz.isFinite else { continue }
            let layer = layers.layer(x: fx, y: fy, z: fz)
            if layer == .ceiling { continue }
            let x = Double(fx), y = Double(fy), z = Double(fz)
            let across = x * ct - z * st, toward = x * st + z * ct
            let lum = (Double(cloud.colors[3 * i]) * 0.3 + Double(cloud.colors[3 * i + 1]) * 0.6 + Double(cloud.colors[3 * i + 2]) * 0.1) / 255
            let base = layer == .other ? 0.9 : layer == .upright ? 0.6 : 0.35
            pts.append((across, y * cp - toward * sp, y * sp + toward * cp, base * (1.1 - 0.4 * lum)))
        }
        guard pts.count >= 50 else { return nil }
        func span(_ a: [Double]) -> (lo: Double, hi: Double) {
            let b = a.sorted(), k = b.count / 200
            return (b[k], b[b.count - 1 - k])
        }
        let u = span(pts.map(\.u)), v = span(pts.map(\.v)), d = span(pts.map(\.d))
        let k = min(Double(width) * 0.92 / max(0.02, u.hi - u.lo), Double(height) * 0.9 / max(0.02, v.hi - v.lo))
        var depth = [Double](repeating: -.infinity, count: width * height)
        var alpha = [UInt8](repeating: 0, count: width * height)
        for p in pts {
            let px = Double(width) / 2 + (p.u - (u.lo + u.hi) / 2) * k, py = Double(height) / 2 - (p.v - (v.lo + v.hi) / 2) * k
            guard px >= 0, py >= 0, px < Double(width - 1), py < Double(height - 1) else { continue }
            let near = max(0, min(1, (p.d - d.lo) / max(0.02, d.hi - d.lo)))
            let a = UInt8(max(20, min(255, p.a * (0.65 + 0.35 * near) * 255)))
            for (ox, oy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let i = (Int(py) + oy) * width + Int(px) + ox
                if p.d > depth[i] { depth[i] = p.d; alpha[i] = a }
            }
        }
        // Black with alpha: every colour channel stays 0 (premultiplied).
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for i in alpha.indices { rgba[4 * i + 3] = alpha[i] }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg, scale: 2, orientation: .up)
    }
}

/// Picture of a scan on the light scan background.
struct ScanPicture: View {
    let dir: URL?
    var height: CGFloat = 176
    /// Changes when the scan may have changed.
    var token = 0
    @State private var image: UIImage?
    @State private var done = false

    var body: some View {
        ZStack {
            Theme.scanBG
            if let image {
                Image(uiImage: image).renderingMode(.template).resizable().scaledToFit().foregroundStyle(Theme.ink).padding(8)
            } else if done || dir == nil {
                Image(systemName: "cube.transparent").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.dots)
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity).frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
        .accessibilityHidden(true)
        .task(id: "\(dir?.path ?? "")|\(token)") {
            guard let dir else { return }
            image = await Task.detached(priority: .utility) { CloudSnapshot.image(for: dir) }.value
            done = true
        }
    }
}
