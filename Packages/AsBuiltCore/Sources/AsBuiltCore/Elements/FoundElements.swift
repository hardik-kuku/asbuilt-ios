import Foundation

/// Brings the elements the detector found into the list of a scan.
///
/// What is already in the list always wins: Apple's walls, everything a person typed in, corrected, confirmed or left out.
/// A found element is only added where nothing of its sort stands yet, and it waits for a person before it is used.
extension BoxElement {
    /// Found by the detector and not looked at yet. It is shown on the phone, but not used in drawings, BIM or lists.
    public var isWaiting: Bool { origin == .detected && review == nil }

    /// The list with the found elements that are new. Nothing in `list` changes.
    public static func adding(_ found: [ElementDetector.Element], to list: [BoxElement]) -> [BoxElement] {
        var out = withIDs(list)
        for f in found {
            var e = BoxElement(kind: f.kind, name: "", center: f.center, xAxis: f.xAxis, length: f.length, height: f.height,
                               thickness: f.thickness, confidence: f.remarks.map(\.text).joined(separator: " "),
                               id: UUID(), section: f.isRound ? .round : nil, origin: .detected)
            guard e.isValid, !out.contains(where: { $0.isSame(as: e) }) else { continue }
            e.name = freeName(ElementType.of(e).title, in: out)
            out.append(e)
        }
        return out
    }

    private static func freeName(_ title: String, in list: [BoxElement]) -> String {
        let taken = Set(list.map(\.name))
        var number = 1
        while taken.contains("\(title) \(number)") { number += 1 }
        return "\(title) \(number)"
    }

    /// Sorts that can be mistaken for each other. A column may stand against a wall, and a beam may rest on it.
    private var sort: Int {
        switch kind {
        case .wall, .door, .window, .opening: return 0
        case .beam, .duct, .pipe, .cableTray: return 1
        case .slab: return 2
        case .column: return 3
        case .object, .equipment, .fireProtection: return 4
        }
    }

    /// Do both describe the same thing in the building? True when a good part of the smaller one lies in the other.
    func isSame(as other: BoxElement) -> Bool {
        // A shape that was not recognised may be a column, or a cupboard that Apple has named already.
        let mixed = (sort == 4 && other.sort == 3) || (sort == 3 && other.sort == 4)
        guard sort == other.sort || mixed else { return false }
        return max(share(in: other), other.share(in: self)) >= 0.4
    }

    /// Part of this box, 0 to 1, that lies inside `other`. A face without a thickness counts as 10 cm.
    private func share(in other: BoxElement) -> Double {
        let a = max(thickness, 0.1), b = max(other.thickness, 0.1), n = 10
        let across = planNormal.normalized, otherAcross = other.planNormal.normalized
        // The scans of one wall can lie a few centimetres apart.
        let slack = 0.05
        let steps: [Double] = (0..<n).map { (i: Int) -> Double in (Double(i) + 0.5) / Double(n) - 0.5 }
        var inside = 0
        for i in steps {
            let p1: Vec3 = center + axis * (length * i)
            for j in steps {
                let p2: Vec3 = p1 + across * (a * j)
                for k in steps {
                    let p3: Vec3 = p2 + up * (height * k)
                    let p: Vec3 = p3 - other.center
                    if abs(p.dot(other.axis)) <= other.length / 2 + slack, abs(p.dot(otherAcross)) <= b / 2 + slack,
                       abs(p.dot(other.up)) <= other.height / 2 + slack { inside += 1 }
                }
            }
        }
        return Double(inside) / Double(n * n * n)
    }
}
