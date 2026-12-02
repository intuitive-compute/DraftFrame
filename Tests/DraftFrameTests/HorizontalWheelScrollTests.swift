import XCTest

@testable import DraftFrameKit

final class HorizontalWheelScrollTests: XCTestCase {

  private func offset(
    from current: CGFloat = 100, dx: CGFloat = 0, dy: CGFloat = 0,
    axis: HorizontalWheelScrollView.Axis? = nil, precise: Bool = true,
    range: ClosedRange<CGFloat> = 0...500
  ) -> CGFloat {
    HorizontalWheelScrollView.horizontalOffset(
      current: current, deltaX: dx, deltaY: dy,
      axis: axis ?? HorizontalWheelScrollView.dominantAxis(deltaX: dx, deltaY: dy),
      precise: precise, range: range)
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

  func testLatchedAxisIgnoresDriftOnTheOtherAxis() {
    // A gesture that started vertical keeps using the vertical delta even
    // when one event drifts further sideways, and the other way round.
    XCTAssertEqual(offset(dx: 9, dy: -4, axis: .vertical), 104)
    XCTAssertEqual(offset(dx: -3, dy: 4, axis: .horizontal), 103)
  }

  func testLineDeltasAreScaled() {
    let step = HorizontalWheelScrollView.pointsPerLine
    XCTAssertEqual(offset(dy: -1, precise: false), 100 + step)
    XCTAssertEqual(offset(dy: -3, precise: false), 100 + 3 * step)
  }

  func testSlowNotchMovesAFullLine() {
    let step = HorizontalWheelScrollView.pointsPerLine
    XCTAssertEqual(offset(dy: -0.1, precise: false), 100 + step)
    XCTAssertEqual(offset(dy: 0.1, precise: false), 100 - step)
    XCTAssertEqual(offset(dy: 0, precise: false), 100)
  }

  func testClampedToRange() {
    XCTAssertEqual(offset(dy: -10_000), 500)
    XCTAssertEqual(offset(dy: 10_000), 0)
    // Nothing overflows: the strip stays put.
    XCTAssertEqual(offset(from: 0, dy: -50, range: 0...0), 0)
  }
}
