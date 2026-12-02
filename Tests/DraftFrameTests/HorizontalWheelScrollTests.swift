import XCTest

@testable import DraftFrameKit

final class HorizontalWheelScrollTests: XCTestCase {

  private func offset(
    from current: CGFloat = 100, dx: CGFloat = 0, dy: CGFloat = 0, precise: Bool = true,
    range: ClosedRange<CGFloat> = 0...500
  ) -> CGFloat {
    HorizontalWheelScrollView.horizontalOffset(
      current: current, deltaX: dx, deltaY: dy, precise: precise, range: range)
  }

  func testVerticalWheelScrollsHorizontally() {
    // Wheel down (negative delta) reveals tabs to the right.
    XCTAssertEqual(offset(dy: -30), 130)
    XCTAssertEqual(offset(dy: 30), 70)
  }

  func testHorizontalGestureStillScrolls() {
    XCTAssertEqual(offset(dx: -30), 130)
    XCTAssertEqual(offset(dx: 30), 70)
  }

  func testDominantAxisWins() {
    XCTAssertEqual(offset(dx: -5, dy: -40), 140)
    XCTAssertEqual(offset(dx: -40, dy: 5), 140)
  }

  func testLineDeltasAreScaled() {
    let step = HorizontalWheelScrollView.pointsPerLine
    XCTAssertEqual(offset(dy: -1, precise: false), 100 + step)
  }

  func testClampedToRange() {
    XCTAssertEqual(offset(dy: -10_000), 500)
    XCTAssertEqual(offset(dy: 10_000), 0)
    // Nothing overflows: the strip stays put.
    XCTAssertEqual(offset(from: 0, dy: -50, range: 0...0), 0)
  }
}
