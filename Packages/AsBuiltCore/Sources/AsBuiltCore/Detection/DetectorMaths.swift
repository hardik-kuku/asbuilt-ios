import Foundation

/// Percentiles as numpy counts them (linear between two values), found without sorting everything.
struct Percentiles {
    private var values: [Double]

    init(_ values: [Double]) { self.values = values }

    mutating func median() -> Double { percentile(50) }

    /// 0 when there are no values.
    mutating func percentile(_ percent: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let rank = percent / 100 * Double(values.count - 1), k = Int(rank)
        let below = smallest(k)
        guard k + 1 < values.count else { return below }
        var above = Double.infinity
        for i in (k + 1)..<values.count where values[i] < above { above = values[i] }
        return below + (above - below) * (rank - Double(k))
    }

    /// The k-th smallest value, counted from 0. Afterwards no value behind position k is smaller than it.
    private mutating func smallest(_ k: Int) -> Double {
        var low = 0, high = values.count - 1
        var rounds = 0
        while low < high {
            rounds += 1
            if rounds > 60 { // very unlucky order
                values.sort()
                break
            }
            let pivot = values[(low + high) / 2]
            var i = low, j = high
            while i <= j {
                while values[i] < pivot { i += 1 }
                while values[j] > pivot { j -= 1 }
                if i <= j {
                    values.swapAt(i, j)
                    i += 1
                    j -= 1
                }
            }
            if k <= j { high = j } else if k >= i { low = i } else { break }
        }
        return values[k]
    }
}

/// Which 10 cm steps of a length were seen.
struct SeenSteps {
    private static let step = 0.1
    private let start: Double
    private var isSeen: [Bool]
    private(set) var count = 0

    init(from start: Double, steps: Int) {
        self.start = start
        isSeen = [Bool](repeating: false, count: max(1, steps))
    }

    /// Steps in a length; the last one may be shorter.
    static func number(in length: Double) -> Int { max(1, Int((length / step).rounded(.up))) }

    /// A place before the first or behind the last step counts for that step.
    mutating func mark(_ x: Double) {
        let k = max(0, min(isSeen.count - 1, Int((x - start) / SeenSteps.step)))
        if !isSeen[k] {
            isSeen[k] = true
            count += 1
        }
    }

    var share: Double { Double(count) / Double(isSeen.count) }
}

/// The two outer faces of a body, from the places of points on surfaces that face across it.
struct FacePair {
    private(set) var low: Double?
    private(set) var high: Double?

    var seen: Int { (low == nil ? 0 : 1) + (high == nil ? 0 : 1) }

    init(_ places: [Double]) {
        guard places.count >= 8 else { return }
        let sorted = places.sorted()
        var spread = Percentiles(sorted)
        let first = FacePair.settled(spread.percentile(5), in: sorted), last = FacePair.settled(spread.percentile(95), in: sorted)
        low = first
        if last - first >= 0.05 { high = last } // closer together it is one and the same face
    }

    /// Moves a first guess to the middle of the points within 3 cm, until it stays there.
    private static func settled(_ guess: Double, in v: [Double]) -> Double {
        var c = guess
        for _ in 0..<6 {
            let from = firstIndex(in: v) { $0 - c >= -0.03 }, to = firstIndex(in: v) { $0 - c > 0.03 }
            guard from < to else { return c }
            let middle = (v[(from + to - 1) / 2] + v[(from + to) / 2]) / 2
            if abs(middle - c) < 1e-4 { break }
            c = middle
        }
        return c
    }

    /// Place of the first value in a sorted list from which on `isBehind` holds.
    private static func firstIndex(in v: [Double], where isBehind: (Double) -> Bool) -> Int {
        var low = 0, high = v.count
        while low < high {
            let middle = (low + high) / 2
            if isBehind(v[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Heights at which many points lie.
enum HeightLevels {
    /// Mean heights of all groups of neighbouring 2 cm steps that are well filled, lowest first. For floor and ceiling.
    static func groups(_ heights: [Double]) -> [Double] {
        let need = max(50, Int(0.03 * Double(heights.count))), least = max(3, need / 4)
        let steps = histogram(heights, step: 0.02)
        var out: [Double] = []
        var i = 0
        while i < steps.count {
            var count = 0, sum = 0.0
            while i < steps.count && steps[i].count >= least {
                count += steps[i].count
                sum += steps[i].sum
                i += 1
            }
            if count >= need { out.append(sum / Double(count)) }
            i += 1
        }
        return out
    }

    /// Levels at least 4 cm apart, lowest first: the peaks of a smoothed histogram in 1 cm steps with at least 30 points.
    static func peaks(_ heights: [Double]) -> [Double] {
        let steps = histogram(heights, step: 0.01)
        guard !steps.isEmpty else { return [] }
        // Like numpy's `convolve(counts, [1, 2, 3, 2, 1], "same")`: at least five values, then not centred on the steps.
        let weights = [1, 2, 3, 2, 1]
        let shift = steps.count < 5 ? steps.count - 1 - steps.count / 2 : 2
        var smooth = [Int](repeating: 0, count: max(5, steps.count))
        for (j, s) in steps.enumerated() where s.count > 0 {
            for (w, weight) in weights.enumerated() where smooth.indices.contains(j + w - shift) {
                smooth[j + w - shift] += weight * s.count
            }
        }
        let last = smooth.count - 1
        let tops = smooth.indices.filter { i in
            smooth[i] > 0 && smooth[i] >= smooth[max(0, i - 1)] && smooth[i] >= smooth[min(last, i + 1)]
        }
        var isTaken = [Bool](repeating: false, count: smooth.count)
        var picked: [Int] = []
        for i in tops.sorted(by: { smooth[$0] != smooth[$1] ? smooth[$0] > smooth[$1] : $0 < $1 }) where !isTaken[i] {
            picked.append(i)
            for j in max(0, i - 3)...min(last, i + 3) { isTaken[j] = true }
        }
        var out: [Double] = []
        for i in picked.sorted() {
            let around = steps[min(steps.count, max(0, i - 2))..<min(steps.count, i + 3)]
            let count = around.reduce(0) { $0 + $1.count }, sum = around.reduce(0.0) { $0 + $1.sum }
            if count >= 30 { out.append(sum / Double(count)) }
        }
        return out
    }

    private static func histogram(_ values: [Double], step: Double) -> [(count: Int, sum: Double)] {
        guard let low = values.min(), let high = values.max() else { return [] }
        var out = [(count: Int, sum: Double)](repeating: (count: 0, sum: 0), count: Int((high - low) / step) + 1)
        for v in values {
            let i = Int((v - low) / step)
            out[i].count += 1
            out[i].sum += v
        }
        return out
    }
}

/// Least-squares circle through points in plan.
struct CircleFit {
    let x: Double, y: Double, radius: Double
    /// Typical distance of the points from the circle.
    let error: Double
    /// Part of the circle with points on it, degrees.
    let arc: Double

    /// Nil when the points lie on a line.
    init?(_ points: [Vec3]) {
        guard points.count >= 3 else { return nil }
        let n = Double(points.count)
        let middle = points.reduce(Vec3.zero) { $0 + $1 } / n
        var xx = 0.0, xy = 0.0, yy = 0.0, xr = 0.0, yr = 0.0
        for p in points {
            let a = p.x - middle.x, b = p.y - middle.y, r = a * a + b * b
            xx += a * a
            xy += a * b
            yy += b * b
            xr += a * r
            yr += b * r
        }
        let d = xx * yy - xy * xy
        guard d > 1e-9 * (xx + yy) * (xx + yy) else { return nil }
        let a = (xr * yy - yr * xy) / (2 * d), b = (yr * xx - xr * xy) / (2 * d)
        let size = (a * a + b * b + (xx + yy) / n).squareRoot()
        x = middle.x + a
        y = middle.y + b
        radius = size

        var squares = 0.0
        var angles: [Double] = []
        angles.reserveCapacity(points.count)
        for p in points {
            let u = p.x - middle.x - a, v = p.y - middle.y - b
            let off = (u * u + v * v).squareRoot() - size
            squares += off * off
            angles.append(atan2(v, u))
        }
        error = (squares / n).squareRoot()
        angles.sort()
        var gap = angles[0] + 2 * Double.pi - angles[angles.count - 1]
        for i in 1..<angles.count { gap = max(gap, angles[i] - angles[i - 1]) }
        arc = (2 * Double.pi - gap) * 180 / Double.pi
    }
}
