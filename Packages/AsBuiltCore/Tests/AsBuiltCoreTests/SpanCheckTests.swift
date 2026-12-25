import XCTest
@testable import AsBuiltCore

final class SpanCheckTests: XCTestCase {
    func testIndependentMeasurementDecisions() {
        func check(_ a: Double?, _ b: Double?, _ ref: Double? = 1, _ tolerance: Double? = 0.005,
                   _ repeatLimit: Double? = 0.003, _ confirmed: Bool = true, _ metric: Bool = true,
                   _ stable: Bool = true) -> SpanCheck {
            SpanCheck.evaluate(first: a, second: b, reference: ref, tolerance: tolerance,
                               repeatLimit: repeatLimit, confirmed: confirmed, metric: metric, stable: stable)
        }
        XCTAssertEqual(check(0.999, 1.001), .withinLimits)
        XCTAssertEqual(check(1.005, 1.005), .withinLimits)
        XCTAssertEqual(check(1.3, 1.3, 1, 0.005, 0.003, false), .missingEvidence)
        XCTAssertEqual(check(nil, 1), .missingEvidence)
        XCTAssertEqual(check(1, 1, 1, 0.005, 0.003, true, false), .unknownScale)
        XCTAssertEqual(check(1, 1, 1, 0.005, 0.003, true, true, false), .trackingUnstable)
        XCTAssertEqual(check(1, 1, 0), .invalidInput)
        XCTAssertEqual(check(.nan, 1), .invalidInput)
        XCTAssertEqual(check(1, 1, 1, .infinity), .invalidInput)
        XCTAssertEqual(check(1, 1, 1, 0.005, -1), .invalidInput)
        XCTAssertEqual(check(0.995, 1.005), .repeatDisagreement)
        XCTAssertEqual(check(1.3, 1.301), .referenceDisagreement)
        XCTAssertEqual(check(0.899, 0.9), .referenceDisagreement)
        XCTAssertEqual(check(1, 1.006, 1, 0.005, 0.01), .referenceDisagreement)
    }

    func testNoSubstituteForMissingOrDiscontinuousDepth() {
        var depth = [Float](repeating: 2, count: 9)
        var confidence = [Bool](repeating: true, count: 9)
        XCTAssertEqual(SpanCheck.centerDepth(depth, confidence: confidence), 2)
        depth[0] = 3
        XCTAssertNil(SpanCheck.centerDepth(depth, confidence: confidence))
        depth[0] = .nan
        XCTAssertNil(SpanCheck.centerDepth(depth, confidence: confidence))
        depth[0] = 0
        XCTAssertNil(SpanCheck.centerDepth(depth, confidence: confidence))
        depth[0] = 2
        confidence[8] = false
        XCTAssertNil(SpanCheck.centerDepth(depth, confidence: confidence))
        XCTAssertNil(SpanCheck.centerDepth([], confidence: []))
    }
}
