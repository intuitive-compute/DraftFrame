import XCTest

@testable import DraftFrameKit

final class ActivityClassifierTests: XCTestCase {

  private func bash(_ command: String) -> String {
    ActivityClassifier.label(toolName: "Bash", input: ["command": command])
  }

  func testShellCommandsAreClassified() {
    XCTAssertEqual(bash("swift test --filter Foo"), "Running tests")
    XCTAssertEqual(bash("npm run test:unit"), "Running tests")
    XCTAssertEqual(bash("python -m pytest tests/"), "Running tests")
    XCTAssertEqual(bash("swift build"), "Building")
    XCTAssertEqual(bash("git push -u origin feature"), "Pushing")
    XCTAssertEqual(bash("git commit -m 'secret message'"), "Committing")
    XCTAssertEqual(bash("gh pr view 12 --comments"), "Reading PR comments")
    XCTAssertEqual(bash("gh api repos/o/r/pulls/3/comments"), "Reading PR comments")
    XCTAssertEqual(bash("gh pr create --title x"), "Opening a pull request")
    XCTAssertEqual(bash("gh pr checks"), "Checking CI")
    XCTAssertEqual(bash("rg -n TODO Sources"), "Searching the code")
    XCTAssertEqual(bash("swift-format lint --strict Sources"), "Linting")
    XCTAssertEqual(bash("some-unknown-tool --flag"), "Running a command")
    XCTAssertEqual(bash(""), "Running a command")
  }

  func testTheMostTellingSegmentWins() {
    XCTAssertEqual(bash("cd /tmp/repo && swift test 2>&1 | tail -5"), "Running tests")
    XCTAssertEqual(bash("git add -A && git commit -m wip && git push"), "Pushing")
    XCTAssertEqual(bash("swift build && swift test"), "Running tests")
    XCTAssertEqual(bash("FOO=bar /usr/bin/git -C /repo push"), "Pushing")
  }

  func testFileToolsKeepOnlyTheBaseName() {
    XCTAssertEqual(
      ActivityClassifier.label(
        toolName: "Edit", input: ["file_path": "/Users/me/secret/DFSessionBar.swift"]),
      "Editing DFSessionBar.swift")
    XCTAssertEqual(
      ActivityClassifier.label(toolName: "Read", input: ["file_path": "/a/b/notes.md"]),
      "Reading notes.md")
    XCTAssertEqual(ActivityClassifier.label(toolName: "Write", input: [:]), "Writing a file")
  }

  func testOtherTools() {
    XCTAssertEqual(ActivityClassifier.label(toolName: "Grep", input: [:]), "Searching the code")
    XCTAssertEqual(ActivityClassifier.label(toolName: "Task", input: [:]), "Running a subagent")
    XCTAssertEqual(
      ActivityClassifier.label(toolName: "mcp__claude_ai_Slack__send", input: [:]), "Using Slack")
    XCTAssertEqual(ActivityClassifier.label(toolName: "Frobnicate", input: [:]), "Using Frobnicate")
  }

  /// The acceptance rule: nothing of a raw command survives classification.
  func testLabelsNeverCarryTheCommand() {
    let secret = "curl -H 'Authorization: hunter2' https://internal.example/x"
    let update = ActivityUpdate.from(event: [
      "hook_event_name": "PreToolUse", "tool_name": "Bash",
      "tool_input": ["command": secret, "description": "call the internal api"],
    ])
    guard case .toolStarted(let label, let taskOp, let need, _) = update else {
      return XCTFail("expected a tool start")
    }
    XCTAssertEqual(label, "Fetching a URL")
    XCTAssertNil(taskOp)
    XCTAssertNil(need)
    XCTAssertFalse(String(describing: update).contains("hunter2"))
    XCTAssertFalse(String(describing: update).contains("internal"))
  }
}

final class TaskListTests: XCTestCase {

  func testTodoWriteReplacesTheList() {
    var list = TaskList()
    list.apply(
      .replace([
        TaskItem(id: "1", title: "Read the ticket", status: .completed),
        TaskItem(id: "2", title: "Fix the bug", status: .inProgress),
        TaskItem(id: "3", title: "Add tests", status: .pending),
      ]))
    XCTAssertEqual(list.total, 3)
    XCTAssertEqual(list.completedCount, 1)
    XCTAssertEqual(list.countText, "1/3")
    XCTAssertEqual(list.current?.title, "Fix the bug")
    XCTAssertFalse(list.isAllCompleted)

    list.apply(.replace([TaskItem(id: "1", title: "Only", status: .completed)]))
    XCTAssertEqual(list.total, 1)
    XCTAssertTrue(list.isAllCompleted)
    XCTAssertNil(list.current)
  }

  func testCreateThenUpdateByGuessedID() {
    var list = TaskList()
    list.apply(.create(title: "First"))
    list.apply(.create(title: "Second"))
    XCTAssertEqual(list.items.map(\.id), ["1", "2"])
    list.apply(.update(id: "1", status: .inProgress, title: nil, deleted: false))
    XCTAssertEqual(list.current?.title, "First")
    list.apply(.update(id: "1", status: .completed, title: "First, renamed", deleted: false))
    XCTAssertEqual(list.items[0].title, "First, renamed")
    XCTAssertEqual(list.countText, "1/2")
  }

  func testToolResultCorrectsAGuessedID() {
    var list = TaskList()
    list.apply(.create(title: "First"))
    list.apply(.assignID(title: "First", id: "7"))
    list.apply(.create(title: "Second"))
    list.apply(.assignID(title: "Second", id: "8"))
    XCTAssertEqual(list.items.map(\.id), ["7", "8"])
    list.apply(.update(id: "8", status: .inProgress, title: nil, deleted: false))
    XCTAssertEqual(list.current?.title, "Second")
    // A confirmed id is not reassigned by a later result for the same title.
    list.apply(.assignID(title: "First", id: "9"))
    XCTAssertEqual(list.items.map(\.id), ["7", "8"])
  }

  func testDeleteAndUnknownIDs() {
    var list = TaskList()
    list.apply(.create(title: "First"))
    list.apply(.create(title: "Second"))
    list.apply(.update(id: "99", status: .completed, title: nil, deleted: false))
    XCTAssertEqual(list.completedCount, 0)
    list.apply(.update(id: "1", status: nil, title: nil, deleted: true))
    XCTAssertEqual(list.items.map(\.title), ["Second"])
  }

  func testOnlyItemsAreSaved() throws {
    var list = TaskList()
    list.apply(.create(title: "First"))
    let data = try JSONEncoder().encode(list)
    let decoded = try JSONDecoder().decode(TaskList.self, from: data)
    XCTAssertEqual(decoded.items, list.items)
  }
}

final class TaskListOrderingTests: XCTestCase {

  func testAnIDThatArrivesBeforeItsCreateIsKept() {
    var list = TaskList()
    // PostToolUse overtook PreToolUse; Claude Code's counter is already at 5.
    list.apply(.assignID(title: "Write the test", id: "5"))
    list.apply(.create(title: "Write the test"))
    XCTAssertEqual(list.items.map(\.id), ["5"])
    list.apply(.update(id: "5", status: .completed, title: nil, deleted: false))
    XCTAssertEqual(list.countText, "1/1")
    // A later task still gets a guess and then its own real id.
    list.apply(.create(title: "Ship it"))
    list.apply(.assignID(title: "Ship it", id: "6"))
    XCTAssertEqual(list.items.map(\.id), ["5", "6"])
  }
}

final class ActivityUpdateTests: XCTestCase {

  private func update(_ name: String, _ extra: [String: Any] = [:]) -> ActivityUpdate? {
    var event: [String: Any] = ["hook_event_name": name]
    event.merge(extra) { $1 }
    return ActivityUpdate.from(event: event)
  }

  func testPromptIsTrimmedAndFlattened() {
    XCTAssertEqual(
      update("UserPromptSubmit", ["prompt": "  fix\n\nthe   bug  "]), .prompt("fix the bug"))
    let long = String(repeating: "a", count: 2000)
    guard case .prompt(let text) = update("UserPromptSubmit", ["prompt": long]) else {
      return XCTFail("expected a prompt")
    }
    XCTAssertEqual(text.count, ActivityText.promptLimit)
    XCTAssertTrue(text.hasSuffix("…"))
  }

  func testTodoWriteBecomesAReplace() {
    let got = update(
      "PreToolUse",
      [
        "tool_name": "TodoWrite",
        "tool_input": [
          "todos": [
            ["content": "One", "status": "completed", "activeForm": "Doing one"],
            ["content": "Two", "status": "in_progress", "activeForm": "Doing two"],
          ]
        ],
      ])
    XCTAssertEqual(
      got,
      .toolStarted(
        label: "Updating the plan",
        taskOp: .replace([
          TaskItem(id: "1", title: "One", status: .completed),
          TaskItem(id: "2", title: "Two", status: .inProgress),
        ]), need: nil))
  }

  func testTaskCreateAndUpdate() {
    XCTAssertEqual(
      update(
        "PreToolUse",
        ["tool_name": "TaskCreate", "tool_input": ["subject": "Write tests", "description": "x"]]),
      .toolStarted(label: "Updating the plan", taskOp: .create(title: "Write tests"), need: nil))
    XCTAssertEqual(
      update(
        "PostToolUse",
        [
          "tool_name": "TaskCreate", "tool_input": ["subject": "Write tests"],
          "tool_response": ["task": ["id": "4", "subject": "Write tests"]],
        ]),
      .toolFinished(taskOp: .assignID(title: "Write tests", id: "4")))
    XCTAssertEqual(
      update(
        "PreToolUse",
        ["tool_name": "TaskUpdate", "tool_input": ["taskId": "4", "status": "in_progress"]]),
      .toolStarted(
        label: "Updating the plan",
        taskOp: .update(id: "4", status: .inProgress, title: nil, deleted: false), need: nil))
    XCTAssertEqual(
      update(
        "PreToolUse",
        ["tool_name": "TaskUpdate", "tool_input": ["taskId": "4", "status": "deleted"]]),
      .toolStarted(
        label: "Updating the plan",
        taskOp: .update(id: "4", status: nil, title: nil, deleted: true), need: nil))
  }

  func testQuestionAndPlanReviewAreNeeds() {
    let question = update(
      "PreToolUse",
      [
        "tool_name": "AskUserQuestion",
        "tool_input": ["questions": [["question": "Dismiss on outside click?", "options": []]]],
      ])
    XCTAssertEqual(
      question,
      .toolStarted(
        label: "Asking a question", taskOp: nil,
        need: SessionNeed(kind: .question, text: "Dismiss on outside click?")))
    guard
      case .toolStarted(_, _, let need, _) = update("PreToolUse", ["tool_name": "ExitPlanMode"])
    else { return XCTFail("expected a tool start") }
    XCTAssertEqual(need?.kind, .planReview)
  }

  func testAToolFinishingNamesTheNeedItResolves() {
    XCTAssertEqual(
      update("PostToolUse", ["tool_name": "AskUserQuestion"]),
      .toolFinished(taskOp: nil, resolves: .question))
    XCTAssertEqual(
      update("PostToolUse", ["tool_name": "ExitPlanMode"]),
      .toolFinished(taskOp: nil, resolves: .planReview))
    XCTAssertEqual(update("PostToolUse", ["tool_name": "Read"]), .toolFinished(taskOp: nil))
  }

  func testASubagentToolStartIsMarked() {
    guard
      case .toolStarted(_, _, _, let fromSubagent) = update(
        "PreToolUse", ["tool_name": "Read", "agent_id": "a1"])
    else { return XCTFail("expected a tool start") }
    XCTAssertTrue(fromSubagent)
  }

  func testNotificationsStopAndReset() {
    XCTAssertEqual(
      update(
        "Notification",
        ["notification_type": "permission_prompt", "message": "Claude needs permission"]),
      .notification(message: "Claude needs permission"))
    XCTAssertNil(update("Notification", ["notification_type": "idle_prompt"]))
    XCTAssertEqual(
      update("Stop", ["last_assistant_message": "All done."]),
      .stopped(closingMessage: "All done."))
    XCTAssertEqual(update("Stop"), .stopped(closingMessage: nil))
    XCTAssertEqual(update("SessionStart", ["source": "startup"]), .reset)
    XCTAssertEqual(update("SessionStart", ["source": "clear"]), .reset)
    XCTAssertNil(update("SessionStart", ["source": "resume"]), "a resumed conversation continues")
    XCTAssertNil(update("SessionEnd"))
  }

  func testWaitingToolsNeedAttention() {
    func event(_ payload: [String: Any]) -> HookEvent {
      var p = payload
      p["session_id"] = "s"
      let data = try! JSONSerialization.data(
        withJSONObject: ["tab": UUID().uuidString, "event": p])
      return HookEvent.parse(data)!
    }
    XCTAssertEqual(
      event(["hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion"]).stateTransition,
      .needsAttention)
    XCTAssertEqual(
      event(["hook_event_name": "PreToolUse", "tool_name": "ExitPlanMode"]).stateTransition,
      .needsAttention)
    XCTAssertEqual(
      event(["hook_event_name": "PreToolUse", "tool_name": "Bash"]).stateTransition, .generating)
    XCTAssertEqual(
      event(["hook_event_name": "PostToolUse", "tool_name": "AskUserQuestion"]).stateTransition,
      .generating)
  }
}

final class SessionActivityTests: XCTestCase {

  func testATurnFromPromptToStop() {
    var a = SessionActivity()
    a.apply(.prompt("Fix the snapshots"))
    XCTAssertEqual(a.lastPrompt, "Fix the snapshots")
    a.apply(.toolStarted(label: "Running tests", taskOp: nil, need: nil))
    XCTAssertEqual(a.activityLabel, "Running tests")
    a.apply(.toolFinished(taskOp: nil))
    a.apply(.stopped(closingMessage: "Fixed."))
    XCTAssertNil(a.activityLabel)
    XCTAssertEqual(a.closingMessage, "Fixed.")
    XCTAssertEqual(a.lastPrompt, "Fix the snapshots")

    // The next prompt supersedes the last turn's closing message.
    a.apply(.prompt("Now push it"))
    XCTAssertNil(a.closingMessage)
  }

  func testAQuestionIsClearedWhenAnswered() {
    var a = SessionActivity()
    let need = SessionNeed(kind: .question, text: "Which one?")
    a.apply(.toolStarted(label: "Asking a question", taskOp: nil, need: need))
    XCTAssertEqual(a.need, need)
    // The generic notification must not replace the question itself.
    a.apply(.notification(message: "Claude needs your input"))
    XCTAssertEqual(a.need, need)
    a.apply(.toolFinished(taskOp: nil, resolves: .question))
    XCTAssertNil(a.need)
    XCTAssertNil(a.activityLabel)
  }

  func testOtherToolActivityDoesNotAnswerAQuestion() {
    var a = SessionActivity()
    let t0 = Date()
    let need = SessionNeed(kind: .question, text: "Which one?")
    a.apply(.toolStarted(label: "Asking a question", taskOp: nil, need: need), now: t0)
    // A call sent in the same message, and its result.
    a.apply(.toolStarted(label: "Reading a file", taskOp: nil, need: nil), now: t0 + 0.2)
    a.apply(.toolFinished(taskOp: nil), now: t0 + 5)
    // A subagent working in the background, however much later.
    a.apply(
      .toolStarted(label: "Searching the code", taskOp: nil, need: nil, fromSubagent: true),
      now: t0 + 60)
    XCTAssertEqual(a.need, need)
    XCTAssertEqual(a.activityLabel, "Asking a question")
    XCTAssertTrue(a.isBlockedOnUser)
  }

  func testTheMainAgentMovingOnDropsADismissedQuestion() {
    var a = SessionActivity()
    let t0 = Date()
    a.apply(
      .toolStarted(
        label: "Reviewing the plan", taskOp: nil,
        need: SessionNeed(kind: .planReview, text: "Review the plan to continue")), now: t0)
    a.apply(.toolStarted(label: "Reading a file", taskOp: nil, need: nil), now: t0 + 30)
    XCTAssertNil(a.need)
    XCTAssertEqual(a.activityLabel, "Reading a file")
  }

  func testAnyToolFinishingAnswersAPermissionPrompt() {
    var a = SessionActivity()
    a.apply(.toolStarted(label: "Running a command", taskOp: nil, need: nil))
    a.apply(.notification(message: "Claude needs your permission to use Bash"))
    XCTAssertFalse(a.isBlockedOnUser)
    a.apply(.toolFinished(taskOp: nil))
    XCTAssertNil(a.need)
  }

  func testAPermissionPromptIsANeed() {
    var a = SessionActivity()
    a.apply(.toolStarted(label: "Running a command", taskOp: nil, need: nil))
    a.apply(.notification(message: "Claude needs your permission to use Bash"))
    XCTAssertEqual(
      a.need, SessionNeed(kind: .permission, text: "Claude needs your permission to use Bash"))
    a.apply(.toolFinished(taskOp: nil))
    XCTAssertNil(a.need)
    a.apply(.notification(message: nil))
    XCTAssertEqual(a.need?.text, "Waiting for your approval")
    a.apply(.stopped(closingMessage: nil))
    XCTAssertNil(a.need)
  }

  func testAFinishedPlanIsDroppedByTheNextPrompt() {
    var a = SessionActivity()
    a.apply(
      .toolStarted(
        label: "Updating the plan",
        taskOp: .replace([TaskItem(id: "1", title: "One", status: .inProgress)]), need: nil))
    a.apply(.prompt("keep going"))
    XCTAssertEqual(a.tasks.total, 1, "an unfinished plan carries over")
    a.apply(
      .toolStarted(
        label: "Updating the plan",
        taskOp: .update(id: "1", status: .completed, title: nil, deleted: false), need: nil))
    a.apply(.prompt("something else"))
    XCTAssertTrue(a.tasks.isEmpty)
  }

  func testResetClearsEverything() {
    var a = SessionActivity()
    a.apply(.prompt("x"))
    a.apply(.toolStarted(label: "Building", taskOp: .create(title: "T"), need: nil))
    a.apply(.reset)
    XCTAssertEqual(a, SessionActivity())
  }
}

final class SessionBucketTests: XCTestCase {

  private func bucket(_ state: SessionState, done: Bool = false, merged: Bool = false)
    -> SessionBucket
  {
    SessionBucket.bucket(state: state, isMarkedDone: done, prMerged: merged)
  }

  func testBucketsFollowState() {
    XCTAssertEqual(bucket(.needsAttention), .needsYou)
    XCTAssertEqual(bucket(.generating), .working)
    XCTAssertEqual(bucket(.thinking), .working)
    XCTAssertEqual(bucket(.userInput), .ready)
    XCTAssertEqual(bucket(.idle), .ready)
  }

  func testDoneNeedsAMarkOrAMergedPRAndYieldsToWork() {
    XCTAssertEqual(bucket(.userInput, done: true), .done)
    XCTAssertEqual(bucket(.idle, merged: true), .done)
    XCTAssertEqual(bucket(.generating, done: true), .working)
    XCTAssertEqual(bucket(.needsAttention, merged: true), .needsYou)
  }

  func testCountSummary() {
    XCTAssertEqual(
      SessionBucket.countSummary([.working, .needsYou, .ready, .needsYou, .done]),
      "2 needs you · 1 working · 1 ready")
    XCTAssertEqual(SessionBucket.countSummary([.done]), "")
    XCTAssertEqual(SessionBucket.countSummary([]), "")
  }
}

final class SessionSummaryTests: XCTestCase {

  func testStatusWords() {
    let question = SessionNeed(kind: .question, text: "?")
    XCTAssertEqual(
      SessionSummary.statusWord(bucket: .needsYou, state: .needsAttention, need: question),
      "Question")
    XCTAssertEqual(
      SessionSummary.statusWord(bucket: .needsYou, state: .needsAttention, need: nil),
      "Needs you")
    XCTAssertEqual(
      SessionSummary.statusWord(bucket: .working, state: .thinking, need: nil), "Working")
    XCTAssertEqual(
      SessionSummary.statusWord(bucket: .ready, state: .userInput, need: nil), "Ready")
    XCTAssertEqual(SessionSummary.statusWord(bucket: .ready, state: .idle, need: nil), "Idle")
    XCTAssertEqual(SessionSummary.statusWord(bucket: .done, state: .userInput, need: nil), "Done")
  }

  func testDetailPrefersTheStepThenTheActivity() {
    var a = SessionActivity()
    a.apply(.toolStarted(label: "Running tests", taskOp: nil, need: nil))
    XCTAssertEqual(
      SessionSummary.detail(bucket: .working, activity: a, latestAssistantText: nil),
      "Running tests")
    a.apply(
      .toolStarted(
        label: "Running tests",
        taskOp: .replace([TaskItem(id: "1", title: "Fix the snapshots", status: .inProgress)]),
        need: nil))
    XCTAssertEqual(
      SessionSummary.detail(bucket: .working, activity: a, latestAssistantText: nil),
      "Fix the snapshots")
  }

  func testDetailWhileWaitingAndWhenFinished() {
    var a = SessionActivity()
    a.need = SessionNeed(kind: .question, text: "Which one?")
    XCTAssertEqual(
      SessionSummary.detail(bucket: .needsYou, activity: a, latestAssistantText: nil),
      "Which one?")
    a = SessionActivity()
    XCTAssertEqual(
      SessionSummary.detail(
        bucket: .ready, activity: a, latestAssistantText: "From\nthe transcript"),
      "From the transcript")
    a.closingMessage = "From the hook"
    XCTAssertEqual(
      SessionSummary.detail(
        bucket: .ready, activity: a, latestAssistantText: "From the transcript"),
      "From the hook")
    XCTAssertNil(
      SessionSummary.detail(bucket: .ready, activity: SessionActivity(), latestAssistantText: nil))
  }

  func testElapsedText() {
    let now = Date()
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    XCTAssertEqual(
      SessionSummary.elapsedText(bucket: .working, since: ago(7 * 60 + 5), now: now), "for 7m")
    XCTAssertEqual(
      SessionSummary.elapsedText(bucket: .needsYou, since: ago(11 * 60), now: now), "waiting 11m")
    XCTAssertEqual(
      SessionSummary.elapsedText(bucket: .ready, since: ago(48 * 60), now: now), "48m ago")
    XCTAssertEqual(SessionSummary.elapsedText(bucket: .ready, since: ago(5), now: now), "just now")
    XCTAssertEqual(SessionSummary.elapsedText(bucket: .working, since: ago(5), now: now), "for <1m")
    XCTAssertEqual(SessionSummary.duration(2 * 3600 + 5 * 60), "2h 5m")
    XCTAssertEqual(SessionSummary.duration(3 * 3600), "3h")
    XCTAssertEqual(SessionSummary.duration(50 * 3600), "2d")
  }
}

@MainActor
final class SessionActivityBindingTests: XCTestCase {

  private func event(_ name: String, tab: UUID, _ extra: [String: Any] = [:]) -> HookEvent {
    var payload: [String: Any] = ["hook_event_name": name, "session_id": "sid-1"]
    payload.merge(extra) { $1 }
    let data = try! JSONSerialization.data(
      withJSONObject: ["tab": tab.uuidString, "event": payload])
    return HookEvent.parse(data)!
  }

  func testHookEventsDriveActivityAndBucket() {
    let s = Session(name: "t")
    s.applyHookEvent(event("SessionStart", tab: s.id, ["source": "startup"]))
    XCTAssertEqual(s.bucket, .ready)
    s.applyHookEvent(event("UserPromptSubmit", tab: s.id, ["prompt": "Fix it"]))
    XCTAssertEqual(s.bucket, .working)
    XCTAssertEqual(s.activity.lastPrompt, "Fix it")
    s.applyHookEvent(
      event(
        "PreToolUse", tab: s.id,
        ["tool_name": "Bash", "tool_input": ["command": "swift test"]]))
    XCTAssertEqual(s.activity.activityLabel, "Running tests")

    s.applyHookEvent(
      event(
        "PreToolUse", tab: s.id,
        [
          "tool_name": "AskUserQuestion",
          "tool_input": ["questions": [["question": "Ship it?"]]],
        ]))
    XCTAssertEqual(s.state, .needsAttention)
    XCTAssertEqual(s.bucket, .needsYou)
    XCTAssertEqual(s.activity.need?.text, "Ship it?")

    s.applyHookEvent(event("PostToolUse", tab: s.id, ["tool_name": "AskUserQuestion"]))
    XCTAssertEqual(s.bucket, .working)
    XCTAssertNil(s.activity.need)

    s.applyHookEvent(event("Stop", tab: s.id, ["last_assistant_message": "Shipped."]))
    XCTAssertEqual(s.bucket, .ready)
    XCTAssertEqual(s.closingMessage, "Shipped.")
  }

  func testAQuestionSurvivesOtherToolEvents() {
    let s = Session(name: "t")
    s.applyHookEvent(event("SessionStart", tab: s.id, ["source": "startup"]))
    s.applyHookEvent(event("UserPromptSubmit", tab: s.id, ["prompt": "Fix it"]))
    s.applyHookEvent(
      event(
        "PreToolUse", tab: s.id,
        ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["question": "Ship?"]]]]))
    s.applyHookEvent(event("PreToolUse", tab: s.id, ["tool_name": "Read"]))
    s.applyHookEvent(event("PostToolUse", tab: s.id, ["tool_name": "Read"]))
    XCTAssertEqual(s.state, .needsAttention)
    XCTAssertEqual(s.activity.need?.text, "Ship?")
  }

  func testADismissedQuestionIsClearedByTheRegistry() {
    let s = Session(name: "t")
    s.applyHookEvent(event("SessionStart", tab: s.id, ["source": "startup"]))
    s.applyHookEvent(event("UserPromptSubmit", tab: s.id, ["prompt": "Fix it"]))
    s.applyHookEvent(event("PreToolUse", tab: s.id, ["tool_name": "AskUserQuestion"]))
    XCTAssertEqual(s.bucket, .needsYou)
    // Esc: no hook fires, the pid file flips to idle.
    s.applyRegistryState(.userInput)
    XCTAssertEqual(s.bucket, .ready)
    XCTAssertNil(s.activity.need)
    XCTAssertNil(s.activity.activityLabel)
  }

  func testAnotherConversationInTheTabStartsClean() {
    let s = Session(name: "t")
    s.applyHookEvent(event("SessionStart", tab: s.id, ["source": "startup"]))
    s.applyHookEvent(event("UserPromptSubmit", tab: s.id, ["prompt": "Fix it"]))
    s.applyHookEvent(event("Stop", tab: s.id, ["last_assistant_message": "Done, PR opened"]))
    // Compaction under a new id keeps the record.
    s.applyHookEvent(
      event("SessionStart", tab: s.id, ["source": "compact", "session_id": "sid-2"]))
    XCTAssertEqual(s.activity.lastPrompt, "Fix it")
    // `/resume` to a different conversation does not.
    s.applyHookEvent(
      event("SessionStart", tab: s.id, ["source": "resume", "session_id": "sid-3"]))
    XCTAssertEqual(s.activity, SessionActivity())
  }

  func testDoneMarkMadeWhileWorkingSurvivesTheTurn() {
    let s = Session(name: "t")
    s.setState(.generating)
    s.setMarkedDone(true)
    s.setState(.thinking)
    s.setState(.generating)
    XCTAssertTrue(s.isMarkedDone)
    s.setState(.userInput)
    XCTAssertEqual(s.bucket, .done)
    // The next turn reopens it.
    s.setState(.generating)
    XCTAssertFalse(s.isMarkedDone)
  }

  func testDoneMarkIsClearedByNewWork() {
    let s = Session(name: "t")
    s.applyHookEvent(event("SessionStart", tab: s.id, ["source": "startup"]))
    s.setMarkedDone(true)
    XCTAssertEqual(s.bucket, .done)
    s.applyHookEvent(event("UserPromptSubmit", tab: s.id, ["prompt": "one more thing"]))
    XCTAssertFalse(s.isMarkedDone)
    XCTAssertEqual(s.bucket, .working)
  }
}

final class SessionActivityPersistenceTests: XCTestCase {

  func testOlderFilesDecodeWithDefaults() throws {
    let json = """
      {"projectDir": "/p", "activeSessionIndex": 0,
       "sessions": [{"name": "a", "worktreePath": "/p", "agent": "claude", "agentSessionId": "x"}]}
      """
    let file = try JSONDecoder().decode(
      SessionPersistence.SessionsFile.self, from: Data(json.utf8))
    XCTAssertNil(file.groupMode)
    XCTAssertNil(file.collapsedBuckets)
    XCTAssertNil(file.sessions[0].lastPrompt)
    XCTAssertNil(file.sessions[0].tasks)
    XCTAssertNil(file.sessions[0].done)
  }

  func testActivityRoundTrips() throws {
    var saved = SessionPersistence.SavedSession(
      name: "a", worktreePath: nil, agent: "claude", agentSessionId: "x")
    saved.lastPrompt = "Fix it"
    saved.tasks = [TaskItem(id: "1", title: "One", status: .inProgress)]
    saved.closingMessage = "Done."
    saved.done = true
    var file = SessionPersistence.SessionsFile(
      projectDir: "/p", sessions: [saved], activeSessionIndex: 0)
    file.groupMode = .status
    file.collapsedBuckets = [.done, .ready]
    let decoded = try JSONDecoder().decode(
      SessionPersistence.SessionsFile.self, from: JSONEncoder().encode(file))
    XCTAssertEqual(decoded.groupMode, .status)
    XCTAssertEqual(decoded.collapsedBuckets, [.done, .ready])
    XCTAssertEqual(decoded.sessions[0].lastPrompt, "Fix it")
    XCTAssertEqual(decoded.sessions[0].tasks, saved.tasks)
    XCTAssertEqual(decoded.sessions[0].closingMessage, "Done.")
    XCTAssertEqual(decoded.sessions[0].done, true)
  }
}
