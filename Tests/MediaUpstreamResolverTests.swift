import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

final class MediaUpstreamResolverTests: XCTestCase {
    private func url(_ raw: String) -> URL { URL(string: raw)! }

    /// The production shape: `line` is a hint, and the same asset answers on all
    /// three values.
    func testEveryLineIsACandidateAndTheOriginalComesFirst() {
        let original = url("https://api-play.amemv.com/aweme/v1/play/?video_id=v0200&line=0&sign=abc")
        let candidates = MediaUpstreamResolver.candidates(for: original)

        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates.first, original)
        XCTAssertEqual(candidates.compactMap(MediaUpstreamResolver.line), [0, 1, 2])
        // Only the hint changes; the signature and id must survive verbatim.
        XCTAssertTrue(candidates.allSatisfy { $0.absoluteString.contains("video_id=v0200") })
        XCTAssertTrue(candidates.allSatisfy { $0.absoluteString.contains("sign=abc") })
    }

    func testCandidatesStartFromTheAdvertisedLine() {
        let original = url("https://api-play.amemv.com/aweme/v1/play/?video_id=v1&line=2")
        XCTAssertEqual(
            MediaUpstreamResolver.candidates(for: original).compactMap(MediaUpstreamResolver.line),
            [2, 0, 1]
        )
    }

    /// No `line` means no alternative edge to race: do not invent one.
    func testURLWithoutLineHasNoAlternatives() {
        let original = url("https://v26-colds.douyinvod.com/abc/video.mp4?br=500")
        XCTAssertEqual(MediaUpstreamResolver.candidates(for: original), [original])
        XCTAssertNil(MediaUpstreamResolver.line(of: original))
    }

    func testNonNumericLineIsLeftAlone() {
        let original = url("https://api-play.amemv.com/aweme/v1/play/?video_id=v1&line=auto")
        XCTAssertEqual(MediaUpstreamResolver.candidates(for: original), [original])
    }
}
