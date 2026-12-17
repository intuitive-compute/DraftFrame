import AppKit

// What a session is doing, in a form safe to show and to save: the last
// prompt, a classified activity label, the task list, and whatever the agent
// is waiting on. Everything here is derived from Claude Code hook payloads at
// parse time (see `ActivityUpdate.from`), so raw shell commands and tool
// inputs never reach `Session`, the UI, or the saved state.

// MARK: - Task list

enum TaskStatus: String, Codable, Sendable {
  case pending
  case inProgress
  case completed

  /// Claude Code spells the middle state `in_progress`.
  init?(hookValue: String) {
    switch hookValue {
    case "pending": self = .pending
    case "in_progress": self = .inProgress
    case "completed": self = .completed
    default: return nil
    }
  }
}

struct TaskItem: Equatable, Codable, Sendable {
  var id: String
  var title: String
  var status: TaskStatus
}

/// One change to a session's task list, as read from a task tool call.
enum TaskListOp: Equatable, Sendable {
  /// `TodoWrite`: the whole list, restated.
  case replace([TaskItem])
  /// `TaskCreate` starting. The real id is only known once the tool returns.
  case create(title: String)
  /// `TaskCreate` finished: the id Claude Code gave the task titled `title`.
  case assignID(title: String, id: String)
  /// `TaskUpdate`.
  case update(id: String, status: TaskStatus?, title: String?, deleted: Bool)
}

/// The agent's plan for the current piece of work, in order.
struct TaskList: Equatable, Codable, Sendable {
  private(set) var items: [TaskItem] = []
  /// Ids of items added by `create` that `assignID` has not confirmed yet.
  private var provisional: Set<String> = []
  /// Real ids whose `assignID` arrived before the matching `create`, by
  /// title. Hook events are delivered by separate processes, so a tool's
  /// result can overtake its start.
  private var earlyIDs: [String: String] = [:]

  init(items: [TaskItem] = []) {
    self.items = items
  }

  var isEmpty: Bool { items.isEmpty }
  var total: Int { items.count }
  var completedCount: Int { items.filter { $0.status == .completed }.count }
  var isAllCompleted: Bool { !items.isEmpty && completedCount == items.count }
  /// The step being worked on: the first one in progress.
  var current: TaskItem? { items.first { $0.status == .inProgress } }
  /// "2/4" for the card.
  var countText: String { "\(completedCount)/\(total)" }

  mutating func apply(_ op: TaskListOp) {
    switch op {
    case .replace(let newItems):
      items = newItems
      provisional = []
      earlyIDs = [:]
    case .create(let title):
      if let id = earlyIDs.removeValue(forKey: title), !items.contains(where: { $0.id == id }) {
        items.append(TaskItem(id: id, title: title, status: .pending))
        return
      }
      // Claude Code numbers tasks from 1 in creation order, so the next
      // number is the best guess until the tool result names the id.
      var n = items.count + 1
      while items.contains(where: { $0.id == String(n) }) { n += 1 }
      items.append(TaskItem(id: String(n), title: title, status: .pending))
      provisional.insert(String(n))
    case .assignID(let title, let id):
      guard
        let idx = items.firstIndex(where: { provisional.contains($0.id) && $0.title == title })
      else {
        // The start event has not arrived yet; keep the id for it.
        if !items.contains(where: { $0.id == id }) { earlyIDs[title] = id }
        return
      }
      provisional.remove(items[idx].id)
      guard items[idx].id != id, !items.contains(where: { $0.id == id }) else { return }
      items[idx].id = id
    case .update(let id, let status, let title, let deleted):
      guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
      if deleted {
        provisional.remove(id)
        items.remove(at: idx)
        return
      }
      if let status { items[idx].status = status }
      if let title, !title.isEmpty { items[idx].title = title }
    }
  }

  // Only the items are saved; provisional ids matter within one turn only.
  private enum CodingKeys: String, CodingKey { case items }
}

// MARK: - What the agent is waiting on

struct SessionNeed: Equatable, Sendable {
  enum Kind: String, Sendable {
    case question
    case permission
    case planReview

    /// Status word shown in place of "Working" while this is pending.
    var label: String {
      switch self {
      case .question: return "Question"
      case .permission: return "Permission"
      case .planReview: return "Plan review"
      }
    }
  }
  var kind: Kind
  var text: String
}

// MARK: - Hook payload -> update

/// What one hook event says about the session's work, already reduced to
/// display-safe values.
enum ActivityUpdate: Equatable, Sendable {
  case prompt(String)
  /// `fromSubagent` is true when the payload names a subagent as the caller.
  case toolStarted(
    label: String, taskOp: TaskListOp?, need: SessionNeed?, fromSubagent: Bool = false)
  /// `resolves` is the kind of need this tool had raised, if any: the
  /// question tool returning answers the question.
  case toolFinished(taskOp: TaskListOp?, resolves: SessionNeed.Kind? = nil)
  case notification(message: String?)
  case stopped(closingMessage: String?)
  /// A new conversation in the tab (startup or `/clear`).
  case reset

  /// Reduce a Claude Code hook payload. Returns nil for events that say
  /// nothing about the work (compaction, session end, auth notices).
  static func from(event: [String: Any]) -> ActivityUpdate? {
    let toolName = event["tool_name"] as? String
    let input = event["tool_input"] as? [String: Any] ?? [:]
    switch event["hook_event_name"] as? String {
    case "SessionStart":
      let source = event["source"] as? String
      return source == "startup" || source == "clear" ? .reset : nil
    case "UserPromptSubmit":
      guard let prompt = event["prompt"] as? String else { return nil }
      return .prompt(ActivityText.trimmed(prompt, limit: ActivityText.promptLimit))
    case "PreToolUse":
      guard let toolName else { return nil }
      return .toolStarted(
        label: ActivityClassifier.label(toolName: toolName, input: input),
        taskOp: taskOp(startOf: toolName, input: input),
        need: need(toolName: toolName, input: input),
        fromSubagent: event["agent_id"] != nil)
    case "PostToolUse":
      guard let toolName else { return nil }
      return .toolFinished(
        taskOp: taskOp(endOf: toolName, input: input, response: event["tool_response"]),
        resolves: need(toolName: toolName, input: [:])?.kind)
    case "Notification":
      switch event["notification_type"] as? String {
      case "idle_prompt", "auth_success", "auth_failure", "auth_needed": return nil
      default:
        return .notification(
          message: (event["message"] as? String).map {
            ActivityText.trimmed($0, limit: ActivityText.needLimit)
          })
      }
    case "Stop":
      return .stopped(
        closingMessage: (event["last_assistant_message"] as? String).map {
          ActivityText.trimmed($0, limit: ActivityText.messageLimit)
        })
    default:
      return nil
    }
  }

  private static func taskOp(startOf toolName: String, input: [String: Any]) -> TaskListOp? {
    switch toolName {
    case "TodoWrite":
      guard let todos = input["todos"] as? [[String: Any]] else { return nil }
      let items = todos.enumerated().compactMap { i, todo -> TaskItem? in
        guard let title = taskTitle(todo["content"]) else { return nil }
        let status = (todo["status"] as? String).flatMap(TaskStatus.init(hookValue:)) ?? .pending
        return TaskItem(id: String(i + 1), title: title, status: status)
      }
      return .replace(items)
    case "TaskCreate":
      guard let title = taskTitle(input["subject"]) else { return nil }
      return .create(title: title)
    case "TaskUpdate":
      guard let id = taskID(input["taskId"]) else { return nil }
      let status = input["status"] as? String
      return .update(
        id: id, status: status.flatMap(TaskStatus.init(hookValue:)),
        title: taskTitle(input["subject"]), deleted: status == "deleted")
    default:
      return nil
    }
  }

  private static func taskOp(endOf toolName: String, input: [String: Any], response: Any?)
    -> TaskListOp?
  {
    guard toolName == "TaskCreate", let title = taskTitle(input["subject"]),
      let response = response as? [String: Any]
    else { return nil }
    let task = response["task"] as? [String: Any]
    guard let id = taskID(task?["id"]) ?? taskID(response["taskId"]) ?? taskID(response["id"])
    else { return nil }
    return .assignID(title: title, id: id)
  }

  private static func taskTitle(_ value: Any?) -> String? {
    guard let s = value as? String else { return nil }
    let title = ActivityText.trimmed(s, limit: ActivityText.taskLimit)
    return title.isEmpty ? nil : title
  }

  private static func taskID(_ value: Any?) -> String? {
    if let s = value as? String, !s.isEmpty { return s }
    if let n = value as? Int { return String(n) }
    return nil
  }

  private static func need(toolName: String, input: [String: Any]) -> SessionNeed? {
    switch toolName {
    case "AskUserQuestion":
      let first = (input["questions"] as? [[String: Any]])?.first?["question"] as? String
      let text = first.map { ActivityText.trimmed($0, limit: ActivityText.needLimit) } ?? ""
      return SessionNeed(kind: .question, text: text.isEmpty ? "Waiting for your answer" : text)
    case "ExitPlanMode":
      return SessionNeed(kind: .planReview, text: "Review the plan to continue")
    default:
      return nil
    }
  }
}

/// Length limits and whitespace handling for text taken from hook payloads.
enum ActivityText {
  static let promptLimit = 600
  static let messageLimit = 600
  static let needLimit = 300
  static let taskLimit = 160

  /// Collapse runs of whitespace (prompts and replies span lines) and cut to
  /// `limit` characters with an ellipsis.
  static func trimmed(_ text: String, limit: Int) -> String {
    let collapsed = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
      .joined(separator: " ")
    guard collapsed.count > limit else { return collapsed }
    return String(collapsed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
  }
}

// MARK: - Per-session activity

/// The display-safe record of a session's work, kept on `Session`.
struct SessionActivity: Equatable {
  var lastPrompt: String?
  /// Classified label of the tool in use ("Running tests"); nil between tools
  /// being unknown and once the turn ends.
  var activityLabel: String?
  var tasks = TaskList()
  var need: SessionNeed?
  /// The agent's last message of the finished turn.
  var closingMessage: String?
  /// When a question or plan review was raised, to tell tool calls sent
  /// alongside it from the agent moving on afterwards.
  private var needRaisedAt: Date?

  /// Tool calls in the same message as a question start within this long of
  /// it; a later one from the main agent means the question was dismissed.
  static let parallelCallWindow: TimeInterval = 2

  /// True while a question or plan review is waiting on the user. Unlike a
  /// permission prompt, only its own tool returning (or the turn ending)
  /// settles it, so other tool activity must not move the session on.
  var isBlockedOnUser: Bool { need.map { $0.kind != .permission } ?? false }

  /// Drop whatever the session was waiting on (the user dismissed it).
  mutating func clearNeed() {
    if need != nil { activityLabel = nil }
    need = nil
    needRaisedAt = nil
  }

  mutating func apply(_ update: ActivityUpdate, now: Date = Date()) {
    switch update {
    case .reset:
      self = SessionActivity()
    case .prompt(let prompt):
      lastPrompt = prompt
      activityLabel = nil
      need = nil
      needRaisedAt = nil
      closingMessage = nil
      // A finished plan belongs to the previous request.
      if tasks.isAllCompleted { tasks = TaskList() }
    case .toolStarted(let label, let taskOp, let newNeed, let fromSubagent):
      if let taskOp { tasks.apply(taskOp) }
      if newNeed == nil, isBlockedOnUser {
        // Another tool starting does not answer a question: it may have been
        // sent alongside it, or belong to a subagent. Only the main agent
        // starting something well after the question means it moved on.
        guard !fromSubagent, let raised = needRaisedAt,
          now.timeIntervalSince(raised) > Self.parallelCallWindow
        else { return }
      }
      activityLabel = label
      need = newNeed
      needRaisedAt = newNeed == nil ? nil : now
      closingMessage = nil
    case .toolFinished(let taskOp, let resolves):
      if let taskOp { tasks.apply(taskOp) }
      // A permission prompt is answered by any tool finishing; a question or
      // plan review only by its own tool returning. Either way "Asking a
      // question" stops being what the session is doing.
      guard let pending = need, pending.kind == .permission || pending.kind == resolves
      else { return }
      clearNeed()
    case .notification(let message):
      // A question or plan review already on record says more than the
      // generic notification text.
      if need == nil {
        need = SessionNeed(
          kind: .permission,
          text: message.flatMap { $0.isEmpty ? nil : $0 } ?? "Waiting for your approval")
      }
    case .stopped(let message):
      activityLabel = nil
      need = nil
      needRaisedAt = nil
      if let message, !message.isEmpty { closingMessage = message }
    }
  }
}

// MARK: - Activity classifier

/// Turns a tool call into a short label. Reads the tool input only to pick
/// the label (and a file's base name); nothing else of the input survives.
enum ActivityClassifier {

  static func label(toolName: String, input: [String: Any]) -> String {
    switch toolName {
    case "Bash":
      return bashLabel(command: input["command"] as? String ?? "")
    case "BashOutput", "KillShell", "KillBash":
      return "Checking a background command"
    case "Edit", "MultiEdit", "NotebookEdit":
      return withFileName("Editing", input, fallback: "Editing a file")
    case "Write":
      return withFileName("Writing", input, fallback: "Writing a file")
    case "Read":
      return withFileName("Reading", input, fallback: "Reading a file")
    case "Grep", "Glob", "LS":
      return "Searching the code"
    case "WebFetch":
      return "Fetching a web page"
    case "WebSearch":
      return "Searching the web"
    case "Task", "Agent":
      return "Running a subagent"
    case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet":
      return "Updating the plan"
    case "AskUserQuestion":
      return "Asking a question"
    case "ExitPlanMode":
      return "Presenting a plan"
    case "EnterPlanMode":
      return "Planning"
    case "Skill":
      return "Using a skill"
    case "ToolSearch":
      return "Looking up tools"
    default:
      if toolName.hasPrefix("mcp__") {
        let parts = toolName.dropFirst(5).components(separatedBy: "__")
        if let server = parts.first, !server.isEmpty { return "Using \(mcpServerName(server))" }
      }
      return "Using \(toolName)"
    }
  }

  private static func withFileName(_ verb: String, _ input: [String: Any], fallback: String)
    -> String
  {
    let path = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) ?? ""
    let name = (path as NSString).lastPathComponent
    guard !name.isEmpty, name != "/" else { return fallback }
    return "\(verb) \(name)"
  }

  private static func mcpServerName(_ raw: String) -> String {
    var name = raw
    for prefix in ["claude_ai_", "plugin_"] where name.hasPrefix(prefix) {
      name.removeFirst(prefix.count)
    }
    return name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
  }

  /// Label for a shell command. The command is split into its `&&`, `;` and
  /// `|` segments; the most telling segment wins (a push outranks the `cd`
  /// in front of it).
  static func bashLabel(command: String) -> String {
    let segments = splitSegments(command).map(tokens(ofSegment:)).filter { !$0.isEmpty }
    var best: (rank: Int, label: String)?
    for segment in segments {
      guard let match = classify(segment) else { continue }
      if best == nil || match.rank < best!.rank { best = match }
    }
    return best?.label ?? "Running a command"
  }

  private static func splitSegments(_ command: String) -> [String] {
    var segments: [String] = []
    var current = ""
    for ch in command {
      if ch == ";" || ch == "|" || ch == "&" || ch == "\n" {
        segments.append(current)
        current = ""
      } else {
        current.append(ch)
      }
    }
    segments.append(current)
    return segments
  }

  /// Lowercased words of one segment, minus leading `VAR=value` assignments
  /// and wrappers that only say how to run the real command.
  private static func tokens(ofSegment segment: String) -> [String] {
    var words = segment.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" })
      .map(String.init)
    let wrappers: Set<String> = ["sudo", "time", "nohup", "env", "command", "exec", "npx", "bunx"]
    while let first = words.first {
      let isAssignment = first.contains("=") && !first.hasPrefix("-") && !first.hasPrefix("=")
      guard isAssignment || wrappers.contains(first) else { break }
      words.removeFirst()
    }
    if let first = words.first { words[0] = (first as NSString).lastPathComponent }
    return words
  }

  /// Lower rank wins when several segments match.
  private static func classify(_ t: [String]) -> (rank: Int, label: String)? {
    var t = t
    let cmd = t[0]
    if cmd == "git" {
      // `git -C dir push`: step over the global options to the subcommand.
      while t.count > 1, t[1].hasPrefix("-") {
        t.removeSubrange(1..<min(t.count, t[1] == "-c" || t[1] == "-C" ? 3 : 2))
      }
    }
    let sub = t.count > 1 ? t[1] : ""
    let rest = t.dropFirst()

    switch cmd {
    case "git":
      switch sub {
      case "push": return (0, "Pushing")
      case "commit": return (1, "Committing")
      case "pull", "fetch": return (4, "Pulling")
      case "rebase": return (4, "Rebasing")
      case "merge", "cherry-pick": return (4, "Merging")
      case "checkout", "switch", "branch", "worktree": return (6, "Switching branches")
      case "add", "restore", "reset", "stash", "rm", "mv": return (7, "Staging changes")
      case "status", "diff", "log", "show", "blame", "rev-parse", "ls-files":
        return (8, "Checking git state")
      default: return (8, "Running git")
      }
    case "gh":
      let third = t.count > 2 ? t[2] : ""
      switch sub {
      case "pr":
        if third == "create" { return (0, "Opening a pull request") }
        if third == "merge" { return (0, "Merging the pull request") }
        if third == "comment" || third == "review" { return (2, "Commenting on the pull request") }
        if third == "checks" { return (5, "Checking CI") }
        if rest.contains(where: { $0.contains("comment") }) { return (5, "Reading PR comments") }
        return (5, "Checking the pull request")
      case "issue": return (5, "Reading an issue")
      case "run", "workflow": return (5, "Checking CI")
      case "api":
        if rest.contains(where: { $0.contains("comments") || $0.contains("reviews") }) {
          return (5, "Reading PR comments")
        }
        return (5, "Calling the GitHub API")
      default: return (6, "Using GitHub")
      }
    case "swift":
      switch sub {
      case "test": return (2, "Running tests")
      case "build": return (3, "Building")
      case "format": return (4, "Formatting")
      case "package": return (5, "Installing dependencies")
      case "run": return (5, "Running the app")
      default: return (8, "Running Swift")
      }
    case "xcodebuild":
      return rest.contains("test") ? (2, "Running tests") : (3, "Building")
    case "npm", "yarn", "pnpm", "bun":
      let script = sub == "run" ? (t.count > 2 ? t[2] : "") : sub
      if script.hasPrefix("test") { return (2, "Running tests") }
      if script.hasPrefix("build") { return (3, "Building") }
      if script.hasPrefix("lint") || script.hasPrefix("format") { return (4, "Linting") }
      if ["install", "ci", "add", "i"].contains(script) { return (5, "Installing dependencies") }
      if ["start", "dev", "serve"].contains(script) { return (5, "Running the app") }
      return (8, "Running a script")
    case "pytest", "jest", "vitest", "rspec", "phpunit", "tox":
      return (2, "Running tests")
    case "go", "cargo", "make", "gradle", "./gradlew", "gradlew", "mvn", "dotnet", "bazel":
      if rest.contains(where: { $0 == "test" || $0 == "check" }) { return (2, "Running tests") }
      if rest.contains("install") || sub == "get" { return (5, "Installing dependencies") }
      if rest.contains("run") { return (5, "Running the app") }
      return (3, "Building")
    case "tsc":
      return (3, "Building")
    case "python", "python3", "node", "ruby", "deno":
      if rest.contains(where: { $0 == "pytest" || $0 == "unittest" }) {
        return (2, "Running tests")
      }
      return (7, "Running a script")
    case "eslint", "swiftlint", "swift-format", "prettier", "ruff", "rubocop", "black", "biome":
      return (4, "Linting")
    case "pip", "pip3", "brew", "bundle", "pod", "apt", "apt-get", "uv", "poetry":
      return (5, "Installing dependencies")
    case "rg", "grep", "find", "fd", "ag":
      return (9, "Searching the code")
    case "ls", "cat", "head", "tail", "wc", "tree", "stat", "file", "less", "jq":
      return (10, "Reading files")
    case "sed", "awk":
      return rest.contains(where: { $0.hasPrefix("-i") })
        ? (7, "Editing files") : (10, "Reading files")
    case "curl", "wget":
      return (7, "Fetching a URL")
    case "mkdir", "rm", "cp", "mv", "touch", "chmod", "ln":
      return (9, "Managing files")
    case "docker", "docker-compose", "kubectl":
      return (6, "Running containers")
    case "cd", "echo", "export", "pwd", "true", "sleep", "source", ".", "printf", "test", "[":
      return nil
    default:
      return nil
    }
  }
}

// MARK: - Buckets

/// The four piles a session falls into by what it needs from the user. Shared
/// by the session bar's Status grouping and the dashboard's Board.
enum SessionBucket: String, CaseIterable, Codable, Sendable {
  case needsYou
  case working
  case ready
  case done

  var title: String {
    switch self {
    case .needsYou: return "Needs you"
    case .working: return "Working"
    case .ready: return "Ready"
    case .done: return "Done"
    }
  }

  /// Lowercase form for the header count summary ("2 needs you").
  var summaryWord: String { title.lowercased() }

  /// The one color this bucket uses everywhere: dot, status word, progress.
  var color: NSColor {
    switch self {
    case .needsYou: return Theme.red
    case .working: return Theme.green
    case .ready: return Theme.cyan
    case .done: return Theme.text3
    }
  }

  /// Where a session belongs. Done is a judgement the app can't make from
  /// the agent alone, so it comes from the user marking the session, or from
  /// its pull request having merged; work in flight always outranks it.
  static func bucket(state: SessionState, isMarkedDone: Bool, prMerged: Bool) -> SessionBucket {
    switch state {
    case .needsAttention: return .needsYou
    case .generating, .thinking: return .working
    case .userInput, .idle: return isMarkedDone || prMerged ? .done : .ready
    }
  }

  /// "2 needs you · 2 working · 2 ready": non-empty buckets in order. Done
  /// is left out; it is the pile that needs no one.
  static func countSummary(_ buckets: [SessionBucket]) -> String {
    SessionBucket.allCases.filter { $0 != .done }.compactMap { bucket in
      let n = buckets.filter { $0 == bucket }.count
      return n == 0 ? nil : "\(n) \(bucket.summaryWord)"
    }.joined(separator: " · ")
  }
}

/// How the session bar lays its cards out.
enum SessionGroupMode: String, Codable, Sendable {
  /// User-made groups, dragged by hand.
  case manual
  /// The four `SessionBucket`s, derived.
  case status
}

// MARK: - Summary text

/// The words on a card: pure so the wording can be tested without views.
enum SessionSummary {

  /// Status word for the summary line.
  static func statusWord(bucket: SessionBucket, state: SessionState, need: SessionNeed?)
    -> String
  {
    switch bucket {
    case .needsYou: return need?.kind.label ?? "Needs you"
    case .working: return "Working"
    case .ready: return state == .idle ? "Idle" : "Ready"
    case .done: return "Done"
    }
  }

  /// What follows the status word: the question while waiting, the step or
  /// activity while working, the closing message once finished.
  static func detail(
    bucket: SessionBucket, activity: SessionActivity, latestAssistantText: String?
  ) -> String? {
    switch bucket {
    case .needsYou:
      return activity.need?.text ?? "Waiting for your approval"
    case .working:
      return activity.tasks.current?.title ?? activity.activityLabel
    case .ready, .done:
      return closingMessage(activity: activity, latestAssistantText: latestAssistantText)
    }
  }

  /// The finished turn's last message: from the `Stop` hook when it carried
  /// one, otherwise the latest assistant text read from the transcript.
  static func closingMessage(activity: SessionActivity, latestAssistantText: String?) -> String? {
    if let message = activity.closingMessage, !message.isEmpty { return message }
    guard let text = latestAssistantText, !text.isEmpty else { return nil }
    return ActivityText.trimmed(text, limit: ActivityText.messageLimit)
  }

  /// "for 7m", "waiting 11m", "48m ago".
  static func elapsedText(bucket: SessionBucket, since: Date, now: Date = Date()) -> String {
    let span = duration(now.timeIntervalSince(since))
    switch bucket {
    case .working: return "for \(span)"
    case .needsYou: return "waiting \(span)"
    case .ready, .done: return span == "<1m" ? "just now" : "\(span) ago"
    }
  }

  static func duration(_ interval: TimeInterval) -> String {
    let minutes = Int(max(0, interval) / 60)
    if minutes < 1 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 {
      let rem = minutes % 60
      return rem == 0 ? "\(hours)h" : "\(hours)h \(rem)m"
    }
    return "\(hours / 24)d"
  }
}
