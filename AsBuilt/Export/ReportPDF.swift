import UIKit
import AsBuiltCore

/// Client report (A4): logo and details, scan picture, key figures, plan, accuracy table and open items.
/// Wording comes from ReportBuilder so the PDF never claims more than the checks support.
final class ReportPDF {
    private let c: ReportContext
    private let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    private let margin: CGFloat = 44
    private let bottom: CGFloat = 842 - 64
    private var y: CGFloat = 0
    private var number = 0
    private var ctx: UIGraphicsPDFRendererContext!
    private let logo: UIImage?
    private let accuracyReport: AccuracyReport
    /// The walls and what the LiDAR saw there; nil when the scan has no such evidence.
    private let walls: WallReview.Comparison?

    private let ink = Theme.hex(0x12163A)
    private let navy = Theme.hex(0x1F2557)
    private let grey = Theme.hex(0x5A6080)
    private let rule = Theme.hex(0xDFE2EB)
    private let red = Theme.hex(0xDA483B)
    private let redText = Theme.hex(0xB5332A)
    private let amber = Theme.hex(0x8F5200)

    private var width: CGFloat { page.width - 2 * margin }
    private var profile: UserProfile { c.branding.profile }

    init(_ c: ReportContext) {
        self.c = c
        accuracyReport = ReportBuilder.accuracy(c)
        walls = c.scanDir.flatMap { WallReview.load($0) }
        logo = c.branding.logo.flatMap { UIImage(data: $0) }
            ?? UIImage(named: "EnhceptLogo", in: nil, compatibleWith: UITraitCollection(userInterfaceStyle: .light))
    }

    func render() -> Data {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "\(c.projectName) as-built scan report", kCGPDFContextCreator as String: "Enhcept AsBuilt"]
        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            ctx = context
            cover()
            plan()
            accuracy()
            details()
        }
    }

    // MARK: Pages

    private func newPage() {
        ctx.beginPage()
        number += 1
        y = margin
        if profile.showBranding, let logo {
            let box = CGSize(width: number == 1 ? 170 : 110, height: number == 1 ? 34 : 22)
            let k = min(box.width / logo.size.width, box.height / logo.size.height)
            logo.draw(in: CGRect(x: margin, y: y, width: logo.size.width * k, height: logo.size.height * k))
        }
        if number == 1 {
            var lines = [c.scan.createdAt.formatted(date: .long, time: .omitted)]
            let who = [profile.name, profile.role].filter { !$0.isEmpty }.joined(separator: ", ")
            if profile.showPreparedBy, !who.isEmpty { lines.append("Prepared by \(who)") }
            if profile.showBranding, !profile.address.isEmpty { lines.append(profile.address) }
            if profile.showBranding, !profile.registration.isEmpty { lines.append("Reg. no. \(profile.registration)") }
            let h = draw(lines.joined(separator: "\n"), 9.5, colour: grey, x: page.width / 2, y: y, width: page.width / 2 - margin, align: .right)
            y += max(h, 34) + 26
        } else {
            _ = draw(c.projectName, 9, colour: grey, x: page.width / 2, y: y + 5, width: page.width / 2 - margin, align: .right)
            y += 22 + 22
        }
        // Footer
        let fy = page.height - 46
        fill(CGRect(x: margin, y: fy, width: width, height: 0.7), rule)
        let contact = profile.showBranding ? [profile.company, profile.phone, profile.email].filter { !$0.isEmpty }.joined(separator: " · ") : ""
        _ = draw(contact.isEmpty ? "Made with Enhcept AsBuilt" : contact, 8.5, colour: grey, x: margin, y: fy + 9, width: width - 80)
        _ = draw("Page \(number)", 8.5, colour: grey, x: page.width - margin - 70, y: fy + 9, width: 70, align: .right)
    }

    private func cover() {
        newPage()
        text(c.projectName, 32, .bold, navy, kern: -1.1, gap: 2)
        text("As-built scan report · \(c.scan.kind.title)", 13, colour: grey, gap: 16)
        if let dir = c.scanDir, let picture = CloudSnapshot.image(for: dir).map(tinted) {
            let box = CGRect(x: margin, y: y, width: width, height: 290)
            fill(box, Theme.hex(0xECEEF4))
            let k = min((box.width - 20) / picture.size.width, (box.height - 20) / picture.size.height)
            let s = CGSize(width: picture.size.width * k, height: picture.size.height * k)
            picture.draw(in: CGRect(x: box.midX - s.width / 2, y: box.midY - s.height / 2, width: s.width, height: s.height))
            y = box.maxY + 18
        }
        stats()
        text(accuracyReport.statement, 11, colour: accuracyReport.status == .checked ? ink : redText, gap: 12)
        let open = openItems()
        if !open.isEmpty { box("Open items", open) }
        if !c.scan.notes.isEmpty { text("Notes: \(c.scan.notes)", 10, colour: grey) }
    }

    /// Pixels in brand navy. A PDF ignores the opacity of UIImage.withTintColor and fills the whole box.
    private func tinted(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { r in
            let box = CGRect(origin: .zero, size: image.size)
            Theme.hex(0xECEEF4).setFill()
            r.fill(box)
            image.withTintColor(navy).draw(in: box)
        }
    }

    private func stats() {
        var items: [(String, String)] = []
        if let r = c.checkup?.current(with: c.references).result {
            if r.isHeld { items.append(("HOLD", "Checks conflict, no accuracy given")) }
            else if let error = accuracyReport.estimatedError, let grade = accuracyReport.grade {
                items.append(("±\(Fmt.mm(error))", "Estimated, \(r.count) checked distances"))
                items.append((grade.rawValue, "Band \(grade.band), indicative"))
            } else { items.append(("Not complete", "\(r.count) checked \(r.count == 1 ? "distance" : "distances"), no accuracy given yet")) }
        } else { items.append(("Not checked", "No accuracy grade")) }
        items.append((c.scan.pointCount.formatted(), "Points, \(c.scan.passCount) \(c.scan.passCount == 1 ? "pass" : "passes")"))
        let w = width / CGFloat(items.count)
        var h: CGFloat = 0
        for (i, item) in items.enumerated() {
            let x = margin + CGFloat(i) * w
            let a = draw(item.0, 19, .bold, colour: navy, x: x + 12, y: y, width: w - 16, kern: -0.5)
            h = max(h, a + draw(item.1, 9.5, colour: grey, x: x + 12, y: y + a + 1, width: w - 16))
        }
        for i in items.indices { fill(CGRect(x: margin + CGFloat(i) * w, y: y, width: 0.7, height: h), rule) }
        y += h + 18
    }

    private func openItems() -> [String] {
        var out: [String] = []
        if let holds = c.checkup?.result?.holds { out += holds }
        if let layout = c.scanDir.flatMap(ElementEdits.warning) { out.append(layout) }
        out += (ReportBuilder.repeatPassLines(c) ?? []).filter { $0.contains("still undecided") && !$0.contains("still undecided: 0") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if let n = walls?.open, n > 0 { out.append("Walls that do not clearly match the LiDAR surface: \(n). See the floor plan page.") }
        if let n = walls?.notMeasured, n > 0 { out.append("Walls whose position was not measured, hidden or not scanned: \(n).") }
        if accuracyReport.status == .notChecked { out.append("The scan was not compared with site measurements.") }
        out += accuracyReport.missing.map { "Accuracy check: \($0)." }
        if accuracyReport.status == .hold, !c.references.selfTestPassed { out.append("The measuring tool has no passed self-test.") }
        return out
    }

    // MARK: Plan

    private func plan() {
        guard let dir = c.scanDir,
              let elements = BoxElement.approved(in: dir) else { return }
        // As in the DXF and IFC: nothing that was left out, and risers as what they are.
        let shown = elements.filter { $0.kind != .object && $0.isValid }.map(\.asRiser)
        func corners(_ e: BoxElement) -> [Vec3] {
            e.planOutline()
        }
        let pts = shown.flatMap(corners).filter { $0.x.isFinite && $0.y.isFinite }
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return }
        newPage()
        text("Floor plan", 22, .bold, navy, kern: -0.6, gap: 12)
        let box = CGRect(x: margin, y: y, width: width, height: 400)
        let k = min(Double(box.width - 60) / max(0.25, maxX - minX), Double(box.height - 60) / max(0.25, maxY - minY))
        func at(_ p: Vec3) -> CGPoint {
            CGPoint(x: Double(box.midX) + (p.x - (minX + maxX) / 2) * k, y: Double(box.midY) - (p.y - (minY + maxY) / 2) * k)
        }
        if profile.planWatermark, let logo {
            let s = min(box.width * 0.6 / logo.size.width, box.height * 0.6 / logo.size.height)
            let size = CGSize(width: logo.size.width * s, height: logo.size.height * s)
            logo.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height), blendMode: .normal, alpha: 0.08)
        }
        let cg = ctx.cgContext
        var anyHidden = false
        let order: (BoxElement) -> Int = { $0.kind == .wall ? 0 : [.door, .window, .opening].contains($0.kind) ? 1 : 2 }
        for e in shown.sorted(by: { order($0) < order($1) }) {
            let q = corners(e).map(at)
            let path = CGMutablePath()
            path.addLines(between: q)
            path.closeSubpath()
            cg.saveGState()
            cg.addPath(path)
            switch order(e) {
            case 0: cg.setFillColor(navy.cgColor); cg.fillPath()
            case 1: cg.setFillColor(UIColor.white.cgColor); cg.setStrokeColor(navy.cgColor); cg.setLineWidth(0.8); cg.drawPath(using: .fillStroke)
            default:
                cg.setFillColor(red.withAlphaComponent(0.12).cgColor); cg.setStrokeColor(red.cgColor); cg.setLineWidth(0.9)
                cg.setLineDash(phase: 0, lengths: [4, 2]); cg.drawPath(using: .fillStroke)
            }
            cg.restoreGState()
            for part in walls?.finding(for: e)?.unseen ?? [] {
                anyHidden = true
                let n = e.planNormal * (max(e.thickness, 0.02) / 2)
                let from = e.planStart + e.xAxis * part.lowerBound, to = e.planStart + e.xAxis * part.upperBound
                let shape = CGMutablePath()
                shape.addLines(between: [from + n, to + n, to - n, from - n].map(at))
                shape.closeSubpath()
                cg.addPath(shape)
                cg.setFillColor(Theme.hex(0xB9BED3).cgColor)
                cg.fillPath()
            }
            if Double(e.length) * k > 34, order(e) != 1 {
                let p = at(e.center), a = at(e.planStart), b = at(e.planEnd)
                var angle = atan2(b.y - a.y, b.x - a.x)
                if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle <= -.pi / 2 + 0.01 { angle += .pi }
                let label = NSAttributedString(string: (order(e) == 2 ? "\(e.name)\(e.isUnchecked ? " ?" : "") · " : "") + Fmt.m(e.length),
                                               attributes: attributes(8, .medium, order(e) == 2 ? redText : ink))
                let s = label.size()
                cg.saveGState()
                cg.translateBy(x: p.x, y: p.y)
                cg.rotate(by: angle)
                // Wall sizes go on the outside of the plan.
                let gap = CGFloat(max(e.thickness, 0.02) * k) / 2 + 2
                let outward = (p.x - box.midX) * sin(angle) - (p.y - box.midY) * cos(angle)
                label.draw(at: CGPoint(x: -s.width / 2, y: order(e) == 0 && outward < 0 ? gap : -gap - s.height))
                cg.restoreGState()
            }
        }
        let rooms = RoomFinder.rooms(in: elements)
        for r in rooms {
            let p = r.labelPoint, at = at(Vec3(p.x, p.y, 0))
            let label = NSAttributedString(string: "\(r.name)\n\(String(format: "%.2f m²", r.area))", attributes: attributes(8.5, .semibold, navy, align: .center))
            let s = label.size()
            label.draw(in: CGRect(x: at.x - s.width / 2, y: at.y - s.height / 2, width: s.width + 1, height: s.height + 1))
        }
        y = box.maxY + 8
        let assumed = shown.contains { $0.kind == .wall && $0.isThicknessAssumed }
        let edited = dir.appendingPathComponent("elements-edited.json").isReachable && ElementEdits.warning(dir) == nil
        var caption = "Lengths in metres from the scan" + (edited ? " and manual edits" : "") + ", not to a fixed scale. Overhead or added elements are dashed red."
        let unchecked = shown.filter(\.isUnchecked).count
        if unchecked > 0 { caption += " \(unchecked) of the elements were found by the app and not checked by a person (marked ?)." }
        if !rooms.isEmpty { caption += " Room areas are between the scanned wall faces." }
        if assumed { caption += " Wall thickness was not observed and is drawn at an assumed value." }
        if anyHidden { caption += " Light parts of a wall were hidden from the scanner; their position was not measured." }
        text(caption, 9, colour: grey, gap: 14)
        guard let walls else { return }
        text("Walls compared with the LiDAR surface", 15, .bold, navy, kern: -0.3, gap: 6)
        for line in WallReview.lines(walls) { text(line.text, 10, colour: line.needsLook ? amber : ink) }
        text("Both sides of this comparison come from the phone, so a match does not prove accuracy.", 8.5, colour: grey, gap: 14)
    }

    // MARK: Accuracy

    private func accuracy() {
        let items = c.references.measuredItems
        let checkup = c.checkup?.current(with: c.references)
        let matches = checkup?.used(with: c.references) ?? []
        if number == 1 || y > bottom - 200 { newPage() }
        text("Accuracy checks", 22, .bold, navy, kern: -0.6, gap: 8)
        if let m = c.references.meter {
            let st = c.references.selfTest.map { Fmt.mm($0) }.joined(separator: ", ")
            text("\(m.name), stated accuracy ±\(String(format: "%g", m.accuracyMM)) mm. Self-test \(c.references.selfTestPassed ? "passed" : "not passed") (\(st.isEmpty ? "no readings" : st)).", 10, colour: grey, gap: 10)
        } else { text("No meter recorded.", 10, colour: grey, gap: 10) }
        guard !items.isEmpty else {
            text("No site measurements were recorded, so the scan has not been checked.", 11, colour: redText, gap: 14)
            return
        }
        let cols: [CGFloat] = [0.32, 0.15, 0.15, 0.16, 0.22]
        // A very long name is cut, so that a row always fits on a page.
        func short(_ s: String) -> String {
            let line = s.components(separatedBy: .newlines).joined(separator: " ")
            return line.count > 200 ? line.prefix(199) + "…" : line
        }
        func row(_ whole: [String], header: Bool = false) {
            let cells = whole.map(short)
            var x = margin, h: CGFloat = 0
            let top = y + 6
            var heights: [CGFloat] = []
            for (i, cell) in cells.enumerated() { heights.append(measure(cell, header ? 9 : 10, header || i == 0 || i == 3 ? .semibold : .regular, width * cols[i] - 8)) }
            h = heights.max() ?? 0
            if top + h + 6 > bottom { newPage(); if !header { row(["Distance", "Meter", "Scan", "Error", "Method"], header: true) }; return row(cells, header: header) }
            for (i, cell) in cells.enumerated() {
                _ = draw(cell, header ? 9 : 10, header || i == 0 || i == 3 ? .semibold : .regular, colour: header ? grey : ink,
                         x: x, y: top, width: width * cols[i] - (i == 0 ? 8 : 0), align: i == 0 ? .left : .right)
                x += width * cols[i]
            }
            y = top + h + 6
            fill(CGRect(x: margin, y: y, width: width, height: 0.7), rule)
        }
        row(["Distance", "Meter", "Scan", "Error", "Method"], header: true)
        for item in items {
            guard let v = item.value else { continue }
            if let m = matches.first(where: { $0.referenceID == item.id }) {
                row([item.name, Fmt.m(v), Fmt.m(m.distance.value), Fmt.signedMM(m.distance.value - v), m.distance.method.rawValue])
            } else { row([item.name, Fmt.m(v), "–", "Not checked", "–"]) }
        }
        y += 12
        if let r = checkup?.result {
            text((r.isHeld ? "Measured values, not a grade: " : "") + "Bias \(Fmt.signedMM(r.bias)) · RMS \(Fmt.mm(r.rmsRaw)) · largest error \(Fmt.mm(r.maxAbsRaw))"
                 + (r.repeatability.map { " · pass to pass ±\(Fmt.mm($0))" } ?? "") + (r.rmsLeaveOneOut.map { " · leave-one-out RMS \(Fmt.mm($0)) with a tried size correction, not valid for the files" } ?? ""), 10.5, gap: 6)
            for w in r.warnings { text(w, 10, colour: amber) }
        }
        let passes = matches.filter { !$0.passDistances.isEmpty }
        if !passes.isEmpty {
            y += 6
            text("Each pass on its own", 11, .semibold)
            for m in passes {
                let name = items.first { $0.id == m.referenceID }?.name ?? "Distance"
                text("\(name): \(m.passDistances.map { Fmt.m($0) }.joined(separator: ", "))", 9.5, colour: grey)
            }
        }
        y += 8
    }

    private func details() {
        let s = c.scan
        if number == 1 || y > bottom - 160 { newPage() }
        text("Scan details", 15, .bold, navy, kern: -0.3, gap: 6)
        text("\(s.createdAt.formatted(date: .long, time: .shortened)) · \(s.device) (\(s.deviceModel)), iOS \(s.iosVersion)", 10)
        text("\(s.passCount) passes · \(s.pointCount.formatted()) points · \(s.triangleCount.formatted()) triangles"
             + (s.voxelSize.map { " · point spacing \(Fmt.mm($0))" } ?? "") + (s.maxDepth.map { " · range limit \(Fmt.m($0))" } ?? ""), 10)
        if let area = ReportBuilder.areaLine(c) { text(area, 10) }
        if let lines = ReportBuilder.repeatPassLines(c) {
            y += 8
            text("Repeat passes", 15, .bold, navy, kern: -0.3, gap: 6)
            for l in lines { text(l.trimmingCharacters(in: .whitespaces), 10, colour: l.contains("undecided: 0") || !l.contains("undecided") ? ink : amber) }
        }
        y += 10
        text("LOA bands are used as indicative categories for measured reference distances. A complete survey requires independent verification of geometry, registration and element completeness.", 8.5, colour: grey)
        text("Report made \(Date().formatted(date: .long, time: .shortened)) with Enhcept AsBuilt.", 8.5, colour: grey)
    }

    // MARK: Drawing

    private func attributes(_ size: CGFloat, _ weight: UIFont.Weight, _ colour: UIColor, kern: CGFloat = 0, align: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineSpacing = size * 0.18
        return [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: colour, .kern: kern, .paragraphStyle: p]
    }

    private func measure(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight, _ w: CGFloat, kern: CGFloat = 0) -> CGFloat {
        ceil(NSAttributedString(string: s, attributes: attributes(size, weight, ink, kern: kern))
            .boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }

    /// Draws at a fixed place and returns the height used.
    private func draw(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight = .regular, colour: UIColor, x: CGFloat, y: CGFloat, width w: CGFloat,
                      align: NSTextAlignment = .left, kern: CGFloat = 0) -> CGFloat {
        let h = measure(s, size, weight, w, kern: kern)
        NSAttributedString(string: s, attributes: attributes(size, weight, colour, kern: kern, align: align))
            .draw(with: CGRect(x: x, y: y, width: w, height: h + 2), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return h
    }

    /// Flowing text; starts a new page when the block does not fit.
    private func text(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight = .regular, _ colour: UIColor? = nil, kern: CGFloat = 0, gap: CGFloat = 4) {
        let h = measure(s, size, weight, width, kern: kern)
        if y + h > bottom { newPage() }
        y += draw(s, size, weight, colour: colour ?? ink, x: margin, y: y, width: width, kern: kern) + gap
    }

    private func text(_ s: String, _ size: CGFloat, colour: UIColor, gap: CGFloat = 4) { text(s, size, .regular, colour, gap: gap) }

    private func box(_ title: String, _ lines: [String]) {
        let body = lines.map { "• \($0)" }.joined(separator: "\n")
        let h = measure(title, 10.5, .bold, width - 26) + measure(body, 10, .regular, width - 26) + 24
        if y + h > bottom { newPage() }
        fill(CGRect(x: margin, y: y, width: width, height: h), Theme.hex(0xFBF1DF))
        let a = draw(title, 10.5, .bold, colour: amber, x: margin + 13, y: y + 10, width: width - 26)
        _ = draw(body, 10, colour: ink, x: margin + 13, y: y + 13 + a, width: width - 26)
        y += h + 14
    }

    private func fill(_ r: CGRect, _ colour: UIColor) {
        ctx.cgContext.setFillColor(colour.cgColor)
        ctx.cgContext.fill(r)
    }
}

private extension URL {
    var isReachable: Bool { (try? checkResourceIsReachable()) ?? false }
}
