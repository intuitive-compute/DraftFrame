import XCTest

@testable import DraftFrameKit

/// The unread flag: set when a turn ends while the user is not looking,
/// cleared when the session starts working again, and saved with the rest
/// of the session state.
@MainActor
final class SessionUnreadTests: XCTestCase {

  // MARK: - Policy

  private func unread(
    _ old: SessionState, _ new: SessionState, wasUnread: Bool = false, isViewed: Bool = false
  ) -> Bool {
    UnreadPolicy.unread(after: old, to: new, wasUnread: wasUnread, isViewed: isViewed)
  }

  func testTurnEndingUnseenMarksUnread() {
    for old in [SessionState.generating, .thinking] {
      for new in [SessionState.userInput, .idle, .needsAttention] {
        XCTAssertTrue(unread(old, new), "\(old) -> \(new)")
      }
    }
  }

  func testTurnEndingWhileViewedStaysRead() {
    for new in [SessionState.userInput, .idle, .needsAttention] {
      XCTAssertFalse(unread(.generating, new, isViewed: true), "generating -> \(new)")
    }
  }

  func testMovesBetweenRestingStatesDoNotMarkUnread() {
    XCTAssertFalse(unread(.idle, .userInput), "agent coming up after launch or restore")
    XCTAssertFalse(unread(.userInput, .idle), "process exiting")
    XCTAssertFalse(unread(.userInput, .needsAttention))
    XCTAssertFalse(unread(.needsAttention, .userInput))
  }

  func testRestingStateChangeKeepsExistingFlag() {
    XCTAssertTrue(unread(.userInput, .idle, wasUnread: true))
    XCTAssertTrue(unread(.needsAttention, .userInput, wasUnread: true, isViewed: true))
  }

  func testStartingToWorkClearsTheFlag() {
    XCTAssertFalse(unread(.userInput, .generating, wasUnread: true))
    XCTAssertFalse(unread(.needsAttention, .thinking, wasUnread: true))
  }

  // MARK: - Session

  /// A session outside `SessionManager` is never the active one, so it is
  /// never being viewed.
  func testSessionFlagsFinishedTurnAndClearsOnNextPrompt() {
    let s = Session(name: "a", agent: .claude)
    s.setState(.userInput)
    XCTAssertFalse(s.isUnread, "coming up at the prompt is not a finished turn")

    s.setState(.generating)
    s.setState(.userInput)
    XCTAssertTrue(s.isUnread)

    s.setState(.generating)
    XCTAssertFalse(s.isUnread)
  }

  func testIdleFlickerMidTurnLeavesNoStaleBadge() {
    let s = Session(name: "a", agent: .claude)
    s.setState(.thinking)
    s.setState(.idle)
    s.setState(.generating)
    XCTAssertFalse(s.isUnread)
  }

  func testUnreadChangePostsNotificationOnlyOnChange() {
    let s = Session(name: "a", agent: .claude)
    var posted: [UUID] = []
    let token = NotificationCenter.default.addObserver(
      forName: .sessionUnreadDidChange, object: nil, queue: nil
    ) { note in
      if let id = note.userInfo?[SessionEvents.sessionIDKey] as? UUID { posted.append(id) }
    }
    defer { NotificationCenter.default.removeObserver(token) }

    s.setUnread(true)
    s.setUnread(true)
    s.setUnread(false)
    XCTAssertEqual(posted, [s.id, s.id])
  }

  func testManualFlagSurvivesRestingStateChanges() {
    let s = Session(name: "a", agent: .claude)
    s.setState(.userInput)
    s.setUnread(true)
    s.setState(.idle)
    XCTAssertTrue(s.isUnread)
  }

  func testRestoredSessionIsNotFlaggedByItsOwnRelaunch() {
    let s = Session(name: "a", agent: .claude)
    s.isSettlingAfterRestore = true
    // The relaunch passing through a working state on its way to the prompt.
    s.setState(.generating)
    s.setState(.userInput)
    XCTAssertFalse(s.isUnread)
    XCTAssertFalse(s.isSettlingAfterRestore)

    // From here on turns count as usual.
    s.setState(.generating)
    s.setState(.userInput)
    XCTAssertTrue(s.isUnread)
  }

  func testRestoredUnreadFlagSurvivesTheRelaunch() {
    let s = Session(name: "a", agent: .claude)
    s.isSettlingAfterRestore = true
    s.setUnread(true)
    s.setState(.generating)
    s.setState(.userInput)
    XCTAssertTrue(s.isUnread)
  }

  // MARK: - Persistence

  func testRoundTripsUnread() throws {
    let file = SessionPersistence.SessionsFile(
      projectDir: "/p",
      sessions: [
        SessionPersistence.SavedSession(
          name: "done", worktreePath: nil, agent: "claude", agentSessionId: "abc",
          unread: true),
        SessionPersistence.SavedSession(
          name: "seen", worktreePath: nil, agent: "claude", agentSessionId: nil),
      ],
      activeSessionIndex: 1)
    let data = try JSONEncoder().encode(file)
    let decoded = try JSONDecoder().decode(SessionPersistence.SessionsFile.self, from: data)
    XCTAssertEqual(decoded.sessions[0].unread, true)
    XCTAssertNil(decoded.sessions[1].unread)
  }

  func testFileWithoutUnreadDecodesAsRead() throws {
    let json = """
      {
        "projectDir": "/p",
        "sessions": [
          {"name": "main", "worktreePath": null, "agent": "claude", "agentSessionId": "x"}
        ]
      }
      """
    let file = try JSONDecoder().decode(
      SessionPersistence.SessionsFile.self, from: Data(json.utf8))
    XCTAssertNil(file.sessions[0].unread)
  }

  func testDedupingResumeIdsKeepsUnread() {
    let sessions = [
      SessionPersistence.SavedSession(
        name: "a", worktreePath: "/p", agent: "claude", agentSessionId: "id-1"),
      SessionPersistence.SavedSession(
        name: "b", worktreePath: "/p", agent: "claude", agentSessionId: "id-1", unread: true),
    ]
    let deduped = SessionPersistence.dedupingResumeIds(sessions)
    XCTAssertEqual(deduped.map { $0.unread }, [nil, true])
  }
}
