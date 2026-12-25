import SwiftUI
import AsBuiltCore

/// Top view of observed surfaces coloured by support, with the camera and the next weak area.
/// Shapes differ by status as well as colour: good = filled square, limited = dot, weak = cross.
/// Unobserved space is simply blank (unknown), never shown as complete.
struct CoverageMapView: View {
    let update: DenseIntegrator.CoverageUpdate
    let heading: Double?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Canvas { ctx, size in draw(ctx, size) }
                .frame(width: 112, height: 112)
                .background(Theme.scanBG, in: RoundedRectangle(cornerRadius: Theme.radius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Observed surfaces (10 cm cells)").font(.caption2.weight(.semibold))
                legendRow(Theme.ink, "square.fill", "Good", update.summary.good)
                legendRow(Theme.dots, "circle.fill", "Limited", update.summary.limited)
                legendRow(Theme.redText, "xmark", "Weak", update.summary.weak)
                legendRow(Theme.warnText, "scope", update.target == nil ? "No weak area nearby" : "Next area", nil)
                Text("Blank = not observed yet").font(.caption2).foregroundStyle(Theme.sub)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Coverage: \(update.summary.good) good, \(update.summary.limited) limited, \(update.summary.weak) weak observed cells")
    }

    private func legendRow(_ color: Color, _ symbol: String, _ title: String, _ count: Int?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 12)
            Text(count.map { "\(title) \($0)" } ?? title)
        }
        .font(.caption2.monospacedDigit())
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        var minX = update.camera.x, maxX = update.camera.x
        var minZ = update.camera.z, maxZ = update.camera.z
        for c in update.cells {
            minX = min(minX, c.center.x); maxX = max(maxX, c.center.x)
            minZ = min(minZ, c.center.z); maxZ = max(maxZ, c.center.z)
        }
        let span = max(maxX - minX, maxZ - minZ, 1.0)
        let pad = 8.0
        let scale = (Double(min(size.width, size.height)) - 2 * pad) / span
        let ox = pad + (Double(size.width) - 2 * pad - (maxX - minX) * scale) / 2
        let oz = pad + (Double(size.height) - 2 * pad - (maxZ - minZ) * scale) / 2
        func pt(_ v: Vec3) -> CGPoint { CGPoint(x: ox + (v.x - minX) * scale, y: oz + (v.z - minZ) * scale) }
        let cell = max(1.5, 0.1 * scale)

        // Good first, weak last, so gaps in support stay visible on top.
        for status in [SurfaceCoverage.Status.good, .limited, .weak] {
            for c in update.cells where c.status == status {
                let p = pt(c.center)
                switch status {
                case .good:
                    ctx.fill(Path(CGRect(x: p.x - cell / 2, y: p.y - cell / 2, width: cell, height: cell)), with: .color(Theme.ink))
                case .limited:
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - cell / 2, y: p.y - cell / 2, width: cell, height: cell)), with: .color(Theme.dots))
                case .weak:
                    var x = Path()
                    x.move(to: CGPoint(x: p.x - cell / 2, y: p.y - cell / 2)); x.addLine(to: CGPoint(x: p.x + cell / 2, y: p.y + cell / 2))
                    x.move(to: CGPoint(x: p.x + cell / 2, y: p.y - cell / 2)); x.addLine(to: CGPoint(x: p.x - cell / 2, y: p.y + cell / 2))
                    ctx.stroke(x, with: .color(Theme.red), lineWidth: 1.2)
                }
            }
        }
        if let target = update.target {
            let p = pt(target.center)
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)), with: .color(Theme.warnText), lineWidth: 2)
        }
        let cam = pt(update.camera)
        ctx.fill(Path(ellipseIn: CGRect(x: cam.x - 4, y: cam.y - 4, width: 8, height: 8)), with: .color(Theme.ink))
        ctx.stroke(Path(ellipseIn: CGRect(x: cam.x - 5, y: cam.y - 5, width: 10, height: 10)), with: .color(Theme.bg), lineWidth: 2)
        if let h = heading {
            var arrow = Path()
            arrow.move(to: cam)
            arrow.addLine(to: CGPoint(x: cam.x + 14 * sin(h), y: cam.y - 14 * cos(h)))
            ctx.stroke(arrow, with: .color(Theme.bg), lineWidth: 4)
            ctx.stroke(arrow, with: .color(Theme.ink), lineWidth: 2)
        }
    }
}
