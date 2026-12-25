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

extension AccuracyResult {
    /// For a row of figures: "±6.0 mm", "Check again" or "Too few".
    var shortText: String { isHeld ? "Check again" : isEnough ? "±\(Fmt.mm(fileError))" : "Too few" }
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
/// Never a filled "success" colour, and no range from fewer than three checked distances.
struct GradeTag: View {
    let result: AccuracyResult?

    var body: some View {
        if let result, result.isHeld || result.isEnough {
            let colour = result.isHeld ? Theme.redText : Theme.ink
            let grade = result.fileGrade
            VStack(spacing: 0) {
                Text(result.isHeld ? "Check again" : grade.range).font(.footnote.bold())
                if !result.isHeld { Text(grade.rawValue).font(.caption2) }
            }
                .foregroundStyle(colour)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(colour, lineWidth: 1.5))
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(result.isHeld ? "Accuracy: check again, some distances do not match" : "Accuracy: \(grade.range), level \(grade.rawValue)")
        } else {
            Text(result == nil ? "Not checked" : "Too few checks").font(.caption).foregroundStyle(Theme.sub).fixedSize()
        }
    }
}

struct LOABadge: View {
    let result: AccuracyResult

    private var title: String {
        if result.isHeld { return "Some distances do not match" }
        return result.isEnough ? "±\(Fmt.mm(result.fileError))" : "Not enough distances yet"
    }

    private var detail: String {
        if result.isHeld { return "Measure them again before you use this scan." }
        guard result.isEnough else { return "You checked \(result.count). Check at least \(AccuracyResult.enough) to get an estimated error." }
        return "Estimated error, from \(result.count) distances you measured by hand"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(result.isHeld || !result.isEnough ? .title2.bold() : .largeTitle.bold()).tracking(-1).foregroundStyle(Theme.ink)
                    Text(detail).font(.footnote).foregroundStyle(Theme.sub)
                }
                Spacer()
                GradeTag(result: result)
            }
            if result.scaleApplied, !result.isHeld {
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
