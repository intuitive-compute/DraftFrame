import XCTest

@testable import DraftFrameKit

final class PRIconTests: XCTestCase {

  private func check(_ conclusion: PRConclusion?, status: String = "COMPLETED") -> PRCheck {
    PRCheck(name: "ci", status: status, conclusion: conclusion)
  }

  private func status(
    state: PRState = .open, checks: [PRCheck] = [], queued: Bool = false,
    review: PRReview? = nil
  ) -> PRStatus {
    PRStatus(
      number: 66, state: state, url: "https://example.com/pull/66",
      checks: checks, rollup: PRMonitor.computeRollup(checks: checks),
      autoMergeQueued: queued, review: review)
  }

  // MARK: Mapping

  func testStateBadges() {
    XCTAssertEqual(status().stateBadge.icon, .pullRequest)
    XCTAssertEqual(status(state: .merged).stateBadge.icon, .merged)
    XCTAssertEqual(status(state: .closed).stateBadge.icon, .closed)
    XCTAssertEqual(status(queued: true).stateBadge.icon, .mergeQueue)
    // Failing checks mean the merge is not going to happen as queued.
    XCTAssertEqual(status(checks: [check(.failure)], queued: true).stateBadge.icon, .pullRequest)
    // Auto-merge armed on a PR that has since merged is just merged.
    XCTAssertEqual(status(state: .merged, queued: true).stateBadge.icon, .merged)
  }

  func testChecksBadges() {
    XCTAssertNil(status().checksBadge, "no checks, no icon")
    XCTAssertEqual(status(checks: [check(.success)]).checksBadge?.icon, .checkCircle)
    XCTAssertEqual(status(checks: [check(.failure)]).checksBadge?.icon, .xCircle)
    XCTAssertEqual(
      status(checks: [check(nil, status: "IN_PROGRESS")]).checksBadge?.icon, .dotFill)
    XCTAssertNil(status(state: .merged, checks: [check(.success)]).checksBadge)
  }

  func testReviewBadges() {
    XCTAssertEqual(PRReview.approved.badge.icon, .thumbsUp)
    XCTAssertEqual(PRReview.changesRequested.badge.icon, .fileDiff)
  }

  func testBadgesInDisplayOrder() {
    let s = status(checks: [check(.success)], review: .approved)
    XCTAssertEqual(s.badges.map(\.icon), [.pullRequest, .checkCircle, .thumbsUp])
    XCTAssertEqual(status(state: .closed).badges.map(\.icon), [.closed])
  }

  /// Every state combination that can be on screen at once uses different
  /// shapes, so nothing is told apart by color alone.
  func testEachStateHasItsOwnShape() {
    let icons: [PRIcon] =
      [
        status().stateBadge, status(state: .merged).stateBadge,
        status(state: .closed).stateBadge, status(queued: true).stateBadge,
        PRReview.approved.badge, PRReview.changesRequested.badge,
      ].map(\.icon)
      + [PRRollup.passing, .failing, .pending].compactMap(\.icon)
    XCTAssertEqual(Set(icons).count, icons.count)
    XCTAssertEqual(Set(PRIcon.allCases.map(\.svgPath)).count, PRIcon.allCases.count)
  }

  // MARK: Words

  func testEveryBadgeCarriesItsWords() {
    XCTAssertEqual(status().stateBadge.text, "PR #66 open")
    XCTAssertEqual(status(queued: true).stateBadge.text, "PR #66 queued to merge")
    XCTAssertEqual(
      status(checks: [check(.success), check(.failure)]).checksBadge?.text,
      "Checks failing (1/2 passed)")
    XCTAssertEqual(PRReview.approved.badge.text, "Approved by a reviewer")
  }

  func testStatusDescription() {
    XCTAssertEqual(status().statusDescription, "PR #66 open · No checks")
    XCTAssertEqual(
      status(checks: [check(.success)], review: .changesRequested).statusDescription,
      "PR #66 open · Checks passing (1/1 passed) · A reviewer requested changes")
    XCTAssertEqual(status(state: .merged).statusDescription, "PR #66 merged")
  }

  // MARK: Rendering

  /// Every icon parses and draws something, in the requested color.
  @MainActor
  func testIconsRenderTinted() throws {
    for icon in PRIcon.allCases {
      let image = icon.image(size: 11, color: .red)
      XCTAssertEqual(image.size, NSSize(width: 11, height: 11))
      let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep, "\(icon)")
      var inked = 0
      for x in 0..<rep.pixelsWide {
        for y in 0..<rep.pixelsHigh {
          guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.9 else { continue }
          inked += 1
          XCTAssertGreaterThan(c.redComponent, 0.9, "\(icon)")
          XCTAssertLessThan(c.greenComponent, 0.1, "\(icon)")
        }
      }
      XCTAssertGreaterThan(inked, 20, "\(icon) drew nothing")
      XCTAssertLessThan(inked, rep.pixelsWide * rep.pixelsHigh, "\(icon) filled its box")
    }
  }

  // MARK: Graph

  func testGraphPRNodeCarriesBadges() {
    let s = status(checks: [check(.failure)], review: .approved)
    let root = GraphSessionInput(
      id: UUID(), displayName: "s", branch: "s", state: .idle, model: "m", cost: 0,
      pr: GraphPRInput(
        number: s.number, text: s.statusDescription, color: s.displayColor, isOpen: true,
        badges: [s.stateBadge, s.checksBadge].compactMap { $0 }, review: s.review))
    let node = GraphModelBuilder.build(root: root, agents: []).nodes(of: .pullRequest).first
    XCTAssertEqual(node?.badges, s.badges)
  }
}
