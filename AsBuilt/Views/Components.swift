import SwiftUI
import QuickLook
import AsBuiltCore

enum Fmt {
    static func measurement(_ metres: Double, units: String) -> String {
        let metric = abs(metres) < 1 ? mm(metres) : m(metres)
        let inches = (abs(metres) / 0.0254 * 100).rounded() / 100
        let feet = floor(inches / 12)
        let sign = metres < 0 ? "−" : ""
        let imperial = feet >= 1 ? String(format: "%@%.0f ft %.2f in", sign, feet, inches - feet * 12)
                                 : String(format: "%@%.2f in", sign, inches)
        switch units {
        case "metric": return metric
        case "imperial": return imperial
        default: return "\(metric) / \(imperial)"
        }
    }
    static func mm(_ metres: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f mm", metres * 1000)
    }

    static func signedMM(_ metres: Double) -> String {
        String(format: "%+.1f mm", metres * 1000)
    }

    static func m(_ metres: Double) -> String {
        String(format: "%.3f m", metres)
    }
}

extension LOAClass {
    /// "5–15 mm"
    var range: String { band.replacingOccurrences(of: "-", with: "–") }
}

extension MeasureMethod {
    var plain: String {
        switch self {
        case .planeToPlane: return "Between two flat surfaces"
        case .pointToPlane: return "From a point to a flat surface"
        case .pointToPoint: return "Between two points"
        }
    }
}

/// Accuracy as a range in an ink outline, with the LOA level small. Conflicts say "Check again" in red.
/// Never a filled "success" colour, and no range or level before every step of the check is complete.
struct GradeTag: View {
    let report: AccuracyReport?

    var body: some View {
        let isHeld = report?.status == .hold
        if isHeld || report?.grade != nil {
            let colour = isHeld ? Theme.redText : Theme.ink
            let range = report?.grade?.range ?? "", level = report?.grade?.rawValue ?? ""
            VStack(spacing: 0) {
                Text(isHeld ? "Check again" : range).font(.footnote.bold())
                if !isHeld { Text(level).font(.caption2) }
            }
                .foregroundStyle(colour)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(colour, lineWidth: 1.5))
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(isHeld ? "Accuracy: check again, some distances do not match" : "Accuracy: \(range), level \(level)")
        } else {
            Text(report?.status == .preliminary ? "Check not complete" : "Not checked").font(.caption).foregroundStyle(Theme.sub).fixedSize()
        }
    }
}

struct LOABadge: View {
    let result: AccuracyResult
    let report: AccuracyReport

    private var title: String {
        if report.status == .hold { return "Some distances do not match" }
        return report.estimatedError.map { "±\(Fmt.mm($0))" } ?? "Check not complete"
    }

    private var detail: String {
        if report.status == .hold { return "Measure them again before you use this scan." }
        guard report.estimatedError != nil else { return "To get an estimated error: \(report.missing.joined(separator: ", "))." }
        return "Estimated error, from \(result.count) distances you measured by hand"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(report.estimatedError == nil ? .title2.bold() : .largeTitle.bold()).tracking(-1).foregroundStyle(Theme.ink)
                    Text(detail).font(.footnote).foregroundStyle(Theme.sub)
                }
                Spacer()
                GradeTag(report: report)
            }
            if result.scaleApplied, report.status == .checked {
                Text("With a size correction it would be ±\(Fmt.mm(result.u95)). Your scan and files are not corrected, so that number is not valid for them.")
                    .font(.footnote).foregroundStyle(Theme.warnText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PreviewItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// iOS share sheet (Files, WhatsApp, Mail, AirDrop...).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Apple Quick Look (USDZ models open in 3D and AR).
struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
