import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

final class ExperimentVariantTests: XCTestCase {
    func testLaunchSequenceUsesStickyArm() {
        XCTAssertEqual(ExperimentVariant.variant(forLaunchSeq: 0), .sticky)
        XCTAssertEqual(ExperimentVariant.variant(forLaunchSeq: 1), .sticky)
        XCTAssertEqual(ExperimentVariant.variant(forLaunchSeq: 2), .sticky)
        XCTAssertEqual(ExperimentVariant.variant(forLaunchSeq: 3), .sticky)
    }
}
