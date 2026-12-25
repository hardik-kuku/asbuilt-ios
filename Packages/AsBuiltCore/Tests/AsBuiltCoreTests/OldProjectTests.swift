import Foundation
import XCTest
@testable import AsBuiltCore

/// Files exactly as earlier app versions wrote them must keep opening after an update.
/// Do not edit the JSON here to make a test pass: a failure means old projects would break.
final class OldProjectTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// pass-review.json before the area-by-area check existed. A nil overlap was omitted.
    func testPassReviewFromBeforeLocalCheck() throws {
        let r = try decode([PassReview].self, """
        [{"included": true, "message": "Baseline saved", "number": 1},
         {"included": false, "message": "Low repeat overlap; pass kept separately", "number": 2, "overlap": 0.21}]
        """)
        XCTAssertEqual(r.count, 2)
        XCTAssertNil(r[0].overlap)
        XCTAssertNil(r[1].heldAreas)
        XCTAssertFalse(r[0].needsReview)
        XCTAssertTrue(r[1].needsReview)
    }

    func testCurrentPassReviewRoundTrips() throws {
        var r = PassReview(number: 3, overlap: 0.8, included: true, message: "x")
        r.heldAreas = 2
        r.largestShift = 0.08
        XCTAssertEqual(try JSONDecoder().decode(PassReview.self, from: JSONEncoder().encode(r)), r)
        XCTAssertTrue(r.needsReview)
    }

    /// Check-up result saved before HOLD reasons existed.
    func testAccuracyResultWithoutHolds() throws {
        let r = try decode(AccuracyResult.self, """
        {"bias": 0.001, "count": 3, "loa": "LOA30", "maxAbsRaw": 0.004, "referenceAccuracy": 0.002,
         "residuals": [0.001, -0.002, 0.004], "rmsRaw": 0.003, "scaleApplied": false, "u95": 0.006, "warnings": []}
        """)
        XCTAssertNil(r.holds)
        XCTAssertFalse(r.isHeld)
        XCTAssertEqual(r.residuals.count, 3)
    }

    /// elements.json with only the fields of the first release, optionals omitted.
    func testElementsFromFirstRelease() throws {
        let e = try decode([BoxElement].self, """
        [{"center": {"x": 2, "y": 0, "z": 1.5}, "height": 3, "kind": "wall", "length": 4, "name": "Wall 1",
          "thickness": 0, "xAxis": {"x": 1, "y": 0, "z": 0}}]
        """)
        XCTAssertEqual(e.first?.length, 4)
        XCTAssertNil(e.first?.category)
        XCTAssertEqual(e.first?.isThicknessAssumed, true)
    }
}
