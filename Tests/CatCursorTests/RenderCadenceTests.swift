import XCTest
@testable import CatCursorCore

final class RenderCadenceTests: XCTestCase {
    func testStationaryRates() {
        for clip in CatClip.allCases {
            var cadence = RenderCadence()
            let draws = (0..<60).filter { _ in
                cadence.shouldDraw(clip: clip, pointer: .zero)
            }
            let expected = clip == .sleep ? 10 : ([.idle, .sit].contains(clip) ? 30 : 60)
            XCTAssertEqual(draws.count, expected, clip.rawValue)
        }
    }

    func testMotionAndClipChangesDrawImmediately() {
        var cadence = RenderCadence()
        XCTAssertTrue(cadence.shouldDraw(clip: .sleep, pointer: .zero))
        XCTAssertFalse(cadence.shouldDraw(clip: .sleep, pointer: .zero))
        for x in 1...60 {
            XCTAssertTrue(cadence.shouldDraw(clip: .sleep, pointer: CGPoint(x: x, y: 0)))
        }
        let end = CGPoint(x: 60, y: 0)
        XCTAssertFalse(cadence.shouldDraw(clip: .sleep, pointer: end))
        XCTAssertTrue(cadence.shouldDraw(clip: .sit, pointer: end))
        XCTAssertFalse(cadence.shouldDraw(clip: .sit, pointer: end))
        XCTAssertTrue(cadence.shouldDraw(clip: .wakeUp, pointer: end))
    }
}
