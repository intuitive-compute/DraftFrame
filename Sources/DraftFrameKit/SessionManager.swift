import AppKit
import SwiftTerm

/// Typed per-session notifications. Consumers subscribe only to the events
/// that affect what they render, replacing the old catch-all
/// `.sessionsDidChange` that woke every observer for every cost tick.
extension Notification.Name {
  /// Membership, order, naming, or tagging of the session list changed
  /// (create, close, move, rename, worktree rename, tag).
  static let sessionListDidChange = Notification.Name("DFSessionListDidChange")
  /// One session's `SessionState` changed. Payload via `SessionEvents`.
  static let sessionStateDidChange = Notification.Name("DFSessionStateDidChange")
  /// One session's cost/token/model/context figures changed.
  /// Payload via `SessionEvents`.
  static let sessionUsageDidChange = Notification.Name("DFSessionUsageDidChange")
  static let activeSessionDidChange = Notification.Name("DFActiveSessionDidChange")
  /// One session's unread flag changed. Payload via `SessionEvents`.
  static let sessionUnreadDidChange = Notification.Name("DFSessionUnreadDidChange")
  /// One session's activity (prompt, step, task list, pending question) or
  /// its done mark changed. Payload via `SessionEvents`.
  static let sessionActivityDidChange = Notification.Name("DFSessionActivityDidChange")
  /// The session bar's grouping mode or a status bucket's collapsed state
  /// changed.
  static let sessionGroupModeDidChange = Notification.Name("DFSessionGroupModeDidChange")
}

/// Posting and payload parsing for the typed session notifications, so the
/// userInfo keys live in exactly one place.
enum SessionEvents {
  static let sessionIDKey = "sessionID"
  static let oldStateKey = "oldState"
  static let newStateKey = "newState"

  static func postListChanged() {
    NotificationCenter.default.post(name: .sessionListDidChange, object: nil)
  }

  static func postStateChanged(id: UUID, old: SessionState, new: SessionState) {
    NotificationCenter.default.post(
      name: .sessionStateDidChange, object: nil,
      userInfo: [sessionIDKey: id, oldStateKey: old, newStateKey: new])
  }

  static func postUsageChanged(id: UUID) {
    NotificationCenter.default.post(
      name: .sessionUsageDidChange, object: nil, userInfo: [sessionIDKey: id])
  }

  static func postUnreadChanged(id: UUID) {
    NotificationCenter.default.post(
      name: .sessionUnreadDidChange, object: nil, userInfo: [sessionIDKey: id])
  }

  static func postActivityChanged(id: UUID) {
    NotificationCenter.default.post(
      name: .sessionActivityDidChange, object: nil, userInfo: [sessionIDKey: id])
  }

  static func stateChange(_ note: Notification)
    -> (id: UUID, old: SessionState, new: SessionState)?
  {
    guard let id = note.userInfo?[sessionIDKey] as? UUID,
      let old = note.userInfo?[oldStateKey] as? SessionState,
      let new = note.userInfo?[newStateKey] as? SessionState
    else { return nil }
    return (id, old, new)
  }
}

/// State of an agent session, detected from its status file or terminal output.
enum SessionState: String {
  case generating
  case thinking
  case userInput
  case idle
  case needsAttention

  var color: NSColor {
    switch self {
    case .generating: return Theme.green
    case .thinking: return Theme.yellow
    case .userInput: return Theme.cyan
    case .needsAttention: return Theme.red
    case .idle: return Theme.cyan
    }
  }

  var label: String {
    switch self {
    case .generating: return "Generating"
    case .thinking: return "Thinking"
    case .userInput: return "Idle"
    case .needsAttention: return "Attention"
    case .idle: return "Idle"
    }
  }
}

/// When a session counts as unread: its turn finished while the user was not
/// looking at it. Pure so the rules can be tested without a window.
enum UnreadPolicy {
  /// The unread flag after a state transition. `isViewed` is whether the
  /// session is the active one in the key main window right now.
  static func unread(
    after old: SessionState, to new: SessionState, wasUnread: Bool, isViewed: Bool
  ) -> Bool {
    switch new {
    case .generating, .thinking:
      // A new turn started; whatever was unread is being superseded. This
      // also drops the badge left by a brief idle flicker mid-turn.
      return false
    case .userInput, .idle, .needsAttention:
      // Only the end of a turn sets the flag. Moves between the resting
      // states (a late idle prompt, the process exiting) say nothing new.
      let turnEnded = old == .generating || old == .thinking
      return wasUnread || (turnEnded && !isViewed)
    }
  }
}

/// A single terminal session. Main-actor isolated: every field here feeds
/// the UI directly, and the watcher pipelines already deliver their updates
/// on the main queue — the annotation makes that contract compiler-checked
/// instead of conventional.
@MainActor
final class Session {
  let id: UUID
  var name: String
  /// Which agent CLI this session runs (Claude Code or Codex).
  let agent: AgentKind
  var state: SessionState
  var model: String
  /// Cost/tokens for the current claude run, matching Claude Code's `/usage`
  /// "Session" total. A tab can span many runs; these reset per run.
  var cost: Double
  var tokensIn: Int
  var tokensOut: Int
  /// Cumulative cost/tokens across every claude run in this tab. Surfaced
  /// alongside the per-run figure (e.g. in the cost label's tooltip).
  var lifetimeCost: Double = 0
  var lifetimeTokensIn: Int = 0
  var lifetimeTokensOut: Int = 0
  /// Tokens fed to the model on the most recent assistant turn.
  /// Reflects the live context window usage, not a cumulative sum.
  var contextTokens: Int
  /// Maximum context window for the model in use (200K standard, 1M for
  /// `[1m]` variants). Resolved from Claude Code's startup banner via
  /// `PTYStreamAnalyzer.onContextWindowChange`.
  var maxContextTokens: Int
  var worktreePath: String? {
    didSet { if worktreePath != oldValue { cachedRepoRoot = nil } }
  }
  /// The session group this session sits in, or nil when ungrouped. Set
  /// through `SessionManager` so the display-order invariant holds.
  var groupID: UUID?
  /// Emoji tags shown on the session card, in the order they were added.
  /// Cosmetic only. Set through `SessionManager` so the `SessionTags` rules
  /// hold and the card and saved state follow.
  var tags: [String] = []
  /// True when the session finished a turn the user has not looked at yet
  /// (see `UnreadPolicy`), or was marked unread by hand. Changed through
  /// `setUnread` so the card, tab, and saved state follow.
  private(set) var isUnread = false
  /// What the session is doing, as reported by Claude Code hooks: the last
  /// prompt, the tool in use, the task list, and anything it is waiting on.
  /// Empty for agents that report no hook events (Codex).
  private(set) var activity = SessionActivity()
  /// Set by the user ("Mark as Done"): the work is finished and the session
  /// is only being kept around. Cleared when a new turn starts.
  private(set) var isMarkedDone = false
  /// When the session entered its current bucket, for "for 7m" on the card.
  private(set) var bucketSince = Date()

  /// Which of the four status piles the session is in.
  var bucket: SessionBucket {
    SessionBucket.bucket(state: state, isMarkedDone: isMarkedDone, prMerged: isDoneByMerge)
  }

  /// The merged pull request the session went back to work after (or was
  /// marked not done after), so that merge stops filing it under Done.
  private var reopenedMergedPR: Int?

  private var mergedPRNumber: Int? {
    guard let pr = PRMonitor.shared.status(for: id), pr.state == .merged else { return nil }
    return pr.number
  }

  private var isDoneByMerge: Bool {
    guard let number = mergedPRNumber else { return false }
    return number != reopenedMergedPR
  }

  /// Filed as done, by hand or by its pull request merging. What the
  /// "Mark as Done" / "Mark as Not Done" menu item toggles.
  var isDone: Bool { isMarkedDone || isDoneByMerge }

  /// The finished turn's last message, for the card and the detail panel.
  var closingMessage: String? {
    SessionSummary.closingMessage(
      activity: activity, latestAssistantText: usageWatcher?.latestAssistantText)
  }

  /// Replace the activity record and notify observers. No-op when unchanged.
  func setActivity(_ newValue: SessionActivity) {
    guard activity != newValue else { return }
    activity = newValue
    SessionEvents.postActivityChanged(id: id)
  }

  /// Set the done mark and notify observers. No-op when unchanged.
  func setMarkedDone(_ done: Bool) {
    guard isDone != done else { return }
    let before = bucket
    isMarkedDone = done
    // "Not done" also has to undo a merge having filed the session.
    if !done { reopenedMergedPR = mergedPRNumber }
    if bucket != before { bucketSince = Date() }
    SessionEvents.postActivityChanged(id: id)
  }
  /// Set on a session restored from saved state until its agent has come up
  /// at the input prompt. Relaunching can pass through a working state, and
  /// that must neither clear a saved unread flag nor raise a new one.
  var isSettlingAfterRestore = false
  var terminalView: ClaudeTerminalView?

  /// Label shown in the UI. When the session is on `main`/`master`, the bare
  /// branch name is indistinguishable across projects, so we substitute the
  /// project repo name (derived from `worktreePath`). Other branches show
  /// `name` unchanged.
  var displayName: String {
    guard name == "main" || name == "master" else { return name }
    guard let path = worktreePath else { return name }
    if let projectRoot = WorktreeManager.managedRepoRoot(forWorktreePath: path) {
      return (projectRoot as NSString).lastPathComponent
    }
    return (path as NSString).lastPathComponent
  }

  /// Memoized `repoRoot`. `.some(nil)` records a lookup that found no repo so
  /// the git spawn is not repeated every card rebuild; reset whenever
  /// `worktreePath` changes.
  private var cachedRepoRoot: String??

  /// Root of the git repository that owns `worktreePath`, or nil when the
  /// session has no worktree or the path is outside any repo. Managed
  /// worktrees resolve by path alone; anything else asks git once and caches
  /// the answer, so the once-a-second card refresh never spawns a process.
  var repoRoot: String? {
    if let cached = cachedRepoRoot { return cached }
    let resolved: String? = {
      guard let path = worktreePath else { return nil }
      if let managed = WorktreeManager.managedRepoRoot(forWorktreePath: path) {
        return managed
      }
      return WorktreeManager.repoRoot(at: path)
    }()
    cachedRepoRoot = .some(resolved)
    return resolved
  }

  /// Folder name of `repoRoot` (e.g. `DraftFrame`), matching the project name
  /// shown in the sidebar. Nil when there is no repo.
  var repoName: String? {
    guard let root = repoRoot else { return nil }
    let name = (root as NSString).lastPathComponent
    return name.isEmpty ? nil : name
  }

  /// Stable, unique-per-session seed for the generated avatar. Prefers the
  /// worktree path so two sessions sharing a branch name (e.g. `main` in two
  /// different projects) still get distinct marks, and so the mark survives a
  /// rename. Falls back to the name for sessions without a worktree.
  var avatarSeed: String { worktreePath ?? name }

  /// PTY stream analyzer — used for the 1M-context banner detection.
  /// State detection now comes from `SessionStatusWatcher` instead, since
  /// the per-pid status file Claude Code maintains is authoritative whereas
  /// PTY parsing was racy with the TUI redraw loop.
  let ptyAnalyzer = PTYStreamAnalyzer()

  /// Watches the agent's transcript (Claude Code project JSONL or Codex
  /// rollout JSONL) for cost/token updates.
  var usageWatcher: UsageWatcher?

  /// The agent CLI's own session id. Saved across app restarts so the
  /// session can relaunch with `claude --resume` instead of starting a fresh
  /// conversation. A Claude Code hook event names it exactly; otherwise it
  /// is whatever the transcript watcher has read, and until then the id this
  /// session was itself resumed from, so back-to-back restarts don't lose
  /// the thread.
  var agentSessionId: String? {
    hookSessionId ?? usageWatcher?.agentSessionId ?? resumedFromSessionId
  }

  /// Live binding to the Claude Code session reporting through hooks.
  /// Present from the first hook event for this tab until `SessionEnd` or
  /// the process is found dead; while present, hook events own the status
  /// transitions and the pid-file watcher is demoted (see `startWatchers`).
  struct HookBinding {
    var sessionId: String
    var transcriptPath: String?
    /// Parent pid reported by the bridge, trusted for liveness probing only
    /// once two events agree on it (hook spawning may interpose a shell).
    var pid: Int32?
    var pidSightings = 0
    var lastEventAt: Date
    var trustedPid: Int32? { pidSightings >= 2 ? pid : nil }
  }
  private(set) var hookBinding: HookBinding?
  /// Last session id learned from hooks. Outlives the binding so persistence
  /// can still resume a conversation whose process has already exited.
  private(set) var hookSessionId: String?
  var isHookDriven: Bool { hookBinding != nil }

  /// The id passed to `--resume` when this session was restored, if any.
  var resumedFromSessionId: String?

  /// True when the user has put text into the agent's input box (typed,
  /// pasted, dictated, dropped, or quoted) since a turn last started from
  /// it. There is no way to read the input box itself, so this errs toward
  /// true: deleting the text again does not clear it. Automated prompts
  /// consult it so they never append to, or submit, the user's own text.
  var hasUnsentDraft = false

  /// Record user input headed for the agent's input box. Keys pressed while
  /// the agent is asking something answer that prompt instead.
  func noteUserInput() {
    guard state != .needsAttention else { return }
    hasUnsentDraft = true
  }

  /// Whether the session can take a prompt right now.
  var promptReadiness: PromptReadiness {
    switch state {
    case .generating, .thinking, .needsAttention:
      return .busy
    case .userInput:
      return hasUnsentDraft ? .draftInInput : .ready
    case .idle:
      // Also covers a Codex session that has not run a turn yet: Codex
      // reports turn state only from its rollout, and guessing from the
      // screen is not safe. Its update, trust, and session-picker screens
      // take typed characters as menu choices.
      return .notRunning
    }
  }

  /// Watches `~/.claude/sessions/<pid>.json` for authoritative session state.
  /// Claude sessions only — Codex has no equivalent, so its state comes from
  /// the PTY stream analyzer instead.
  var statusWatcher: SessionStatusWatcher?

  /// `launchModelId` is the model the session's CLI is launched with
  /// (empty = the CLI default); it seeds the card's model label until the
  /// agent's transcript confirms or corrects it.
  init(
    name: String, worktreePath: String? = nil, agent: AgentKind = .claude,
    launchModelId: String = ""
  ) {
    self.id = UUID()
    self.name = name
    self.agent = agent
    self.state = .idle
    self.model = agent.initialCardModel(forLaunchModelId: launchModelId)
    self.cost = 0.0
    self.tokensIn = 0
    self.tokensOut = 0
    self.contextTokens = 0
    self.maxContextTokens = 200_000
    self.worktreePath = worktreePath

    ptyAnalyzer.agent = agent
    ptyAnalyzer.onContextWindowChange = { [weak self] maxTokens in
      guard let self = self else { return }
      self.maxContextTokens = maxTokens
      let id = self.id
      DispatchQueue.main.async {
        SessionEvents.postUsageChanged(id: id)
      }
    }
  }

  /// Start monitoring the agent's transcript (cost/tokens) and status for
  /// the given working directory.
  func startWatchers(directory: String) {
    let applyUsage: SessionJSONLWatcher.UpdateCallback = {
      [weak self]
      cost, tokensIn, tokensOut, model, contextTokens, maxContextTokens,
      lifetimeCost, lifetimeTokensIn, lifetimeTokensOut in
      guard let self = self else { return }
      self.cost = cost
      self.tokensIn = tokensIn
      self.tokensOut = tokensOut
      self.lifetimeCost = lifetimeCost
      self.lifetimeTokensIn = lifetimeTokensIn
      self.lifetimeTokensOut = lifetimeTokensOut
      // Empty means the transcript hasn't named the model yet — keep what
      // the launch preference or startup banner already put on the card.
      if !model.isEmpty {
        self.model = model
      }
      self.contextTokens = contextTokens
      // 0 means "no JSONL signal yet" — leave the value the PTY banner set.
      if maxContextTokens > 0 {
        self.maxContextTokens = maxContextTokens
      }
      SessionEvents.postUsageChanged(id: self.id)
    }

    let applyState: @MainActor @Sendable (SessionState) -> Void = { [weak self] newState in
      self?.setState(newState)
    }

    switch agent {
    case .claude:
      let jsonl = SessionJSONLWatcher(workingDirectory: directory, onUpdate: applyUsage)
      jsonl.pinnedTranscriptPath = hookBinding?.transcriptPath
      usageWatcher = jsonl
      statusWatcher = SessionStatusWatcher(cwd: directory) { [weak self] newState in
        self?.applyRegistryState(newState)
      }
    case .codex:
      // Codex writes no per-pid status file. Working/idle comes from the
      // rollout's persisted turn lifecycle events; the PTY stream covers
      // only what the rollout can't see — approval prompts (never
      // persisted), process exit, and the startup banner's model line.
      usageWatcher = CodexUsageWatcher(
        workingDirectory: directory,
        onTurnState: applyState,
        onUpdate: applyUsage)
      ptyAnalyzer.onStateChange = { [weak self] newState in
        guard let self = self else { return }
        switch newState {
        case .needsAttention, .idle:
          break
        case .generating, .thinking:
          // Only to clear an answered approval prompt — the turn events
          // own the regular working/idle transitions.
          guard self.state == .needsAttention else { return }
        case .userInput:
          return
        }
        applyState(newState)
      }
      ptyAnalyzer.onModelDetected = { [weak self] model in
        guard let self = self, self.model != model else { return }
        self.model = model
        SessionEvents.postUsageChanged(id: self.id)
      }
    }
  }

  /// Stop every watcher `startWatchers` installed. Counterpart kept next to
  /// it so the set of per-agent watchers is owned in one place.
  func stopWatchers() {
    usageWatcher?.stop()
    statusWatcher?.stop()
    ptyAnalyzer.onStateChange = nil
    ptyAnalyzer.onModelDetected = nil
  }

  /// Record a state change and notify observers. No-op when unchanged.
  /// Apply a verdict from the pid-file registry. While hooks own the tab
  /// the registry is demoted to the two things hooks cannot report: the
  /// process is gone (until hooks have confirmed a pid the sweep probes
  /// directly), and a turn ended without a `Stop` event. Claude Code fires
  /// no `Stop` when the user interrupts with Esc, and local slash commands
  /// fire `UserPromptSubmit` with no `Stop` at all, so "generating" would
  /// otherwise stick until the next prompt.
  func applyRegistryState(_ newState: SessionState) {
    if let binding = hookBinding {
      switch newState {
      case .idle:
        guard binding.trustedPid == nil else { return }
        hookBinding = nil
      case .userInput:
        // A question or plan review dismissed with Esc fires no hook either.
        let dismissed = state == .needsAttention && activity.isBlockedOnUser
        guard state == .generating || dismissed else { return }
        if dismissed {
          var next = activity
          next.clearNeed()
          setActivity(next)
        }
      default:
        return
      }
    }
    setState(newState)
  }

  func setState(_ newState: SessionState) {
    let old = state
    guard old != newState else { return }
    let oldBucket = bucket
    state = newState
    let working = newState == .generating || newState == .thinking
    // A new turn reopens a session filed as done, by hand or by its pull
    // request merging. Only a turn starting from the prompt counts: the
    // state also flips between working states inside one turn, and a mark
    // made while the session works is meant for when it finishes.
    if working, old == .userInput || old == .idle, !isSettlingAfterRestore {
      isMarkedDone = false
      reopenedMergedPR = mergedPRNumber
    }
    if bucket != oldBucket { bucketSince = Date() }
    // An agent with no hook events still leaves the "waiting on" record
    // behind once it moves on.
    if newState != .needsAttention, activity.need != nil, !isHookDriven {
      activity.need = nil
    }
    // A turn starting from the input prompt means the input box was
    // submitted, so whatever the user had typed is no longer sitting in it.
    if (old == .userInput || old == .idle) && (newState == .generating || newState == .thinking) {
      hasUnsentDraft = false
    }
    if isSettlingAfterRestore {
      if newState == .userInput || newState == .needsAttention {
        isSettlingAfterRestore = false
      }
    } else {
      setUnread(
        UnreadPolicy.unread(
          after: old, to: newState, wasUnread: isUnread,
          isViewed: SessionManager.shared.isViewing(self)))
    }
    SessionEvents.postStateChanged(id: id, old: old, new: newState)
  }

  /// Set the unread flag and notify observers. No-op when unchanged.
  func setUnread(_ unread: Bool) {
    guard isUnread != unread else { return }
    isUnread = unread
    SessionEvents.postUnreadChanged(id: id)
  }

  // MARK: - Claude Code hooks

  /// Apply a hook event forwarded for this tab. The first event binds the
  /// tab to Claude Code's session id and transcript; a later event carrying
  /// a different id (after `/clear`, a resume, or a fork in the same
  /// terminal) rebinds so cost and status follow the conversation the tab
  /// is actually showing. `SessionEnd` releases the binding.
  func applyHookEvent(_ event: HookEvent) {
    guard agent == .claude else { return }
    let now = Date()
    if var binding = hookBinding, binding.sessionId == event.sessionId {
      binding.lastEventAt = now
      if let ppid = event.ppid {
        if ppid == binding.pid {
          binding.pidSightings += 1
        } else {
          binding.pid = ppid
          binding.pidSightings = 1
        }
      }
      if binding.transcriptPath == nil, let path = event.transcriptPath {
        binding.transcriptPath = path
        pinTranscript(path)
      }
      hookBinding = binding
    } else if event.name != "SessionEnd" {
      hookBinding = HookBinding(
        sessionId: event.sessionId, transcriptPath: event.transcriptPath,
        pid: event.ppid, pidSightings: event.ppid == nil ? 0 : 1, lastEventAt: now)
      // A different conversation in the tab (`/resume`, a fork) starts with
      // a clean record; compaction and a relaunch's first event do not.
      if let previous = hookSessionId, previous != event.sessionId, event.source != "compact" {
        setActivity(SessionActivity())
      }
      hookSessionId = event.sessionId
      if let path = event.transcriptPath { pinTranscript(path) }
    } else {
      // The end of a session this tab never tracked (or already released).
      return
    }

    if event.name == "SessionEnd" {
      // `/clear` ends the conversation but not the process; the following
      // `SessionStart` rebinds. Releasing here would flash the tab to idle
      // and raise a spurious "session finished" notification.
      if event.reason == "clear" { return }
      hookBinding = nil
    }
    // Activity first, so observers of the state change (the card, the
    // auto-accept watchdog) already see what the session is waiting on.
    if let update = event.activity {
      var next = activity
      next.apply(update)
      setActivity(next)
    }
    if let next = event.stateTransition {
      // Tool activity from a parallel call or a subagent must not pull the
      // session out of "needs you" while a question is still on screen.
      if next == .generating, activity.isBlockedOnUser { return }
      setState(next)
    }
  }

  private func pinTranscript(_ path: String) {
    (usageWatcher as? SessionJSONLWatcher)?.pinnedTranscriptPath = path
  }

  /// Periodic liveness check for sessions whose `SessionEnd` never fired
  /// (process killed, machine slept through it). Releases the binding and
  /// reports idle when the hook-confirmed process is gone.
  func sweepHookProcess() {
    guard let pid = hookBinding?.trustedPid, kill(pid, 0) != 0 else { return }
    hookBinding = nil
    setState(.idle)
  }
}

/// Singleton managing all terminal sessions. Main-actor isolated; the few
/// helpers that background queues legitimately call are marked `nonisolated`.
@MainActor
final class SessionManager {
  static let shared = SessionManager()

  private(set) var sessions: [Session] = []
  private(set) var activeSessionIndex: Int = -1
  var projectDir: String?

  /// Session groups in display order. `sessions` is kept sorted to match
  /// (each group's members contiguous, groups in this order, ungrouped
  /// sessions last) so the Cmd+N index of a card equals its visual position.
  private(set) var groups: [SessionGroup] = []

  var activeSession: Session? {
    guard activeSessionIndex >= 0, activeSessionIndex < sessions.count else { return nil }
    return sessions[activeSessionIndex]
  }

  /// Whether the main window is the key window, kept current by
  /// `DFWindowController`. A session only counts as seen while it is.
  private(set) var isMainWindowKey = false

  /// True when the user is looking at `session`: it is the active session
  /// and the main window is key.
  func isViewing(_ session: Session) -> Bool {
    isMainWindowKey && activeSession === session
  }

  /// Record the main window gaining or losing key status. Gaining it reads
  /// the active session, which is now in front of the user.
  func setMainWindowKey(_ isKey: Bool) {
    guard isMainWindowKey != isKey else { return }
    isMainWindowKey = isKey
    markActiveSessionReadIfViewed()
  }

  private func markActiveSessionReadIfViewed() {
    guard isMainWindowKey else { return }
    activeSession?.setUnread(false)
  }

  /// Announce a change of active session. The session now in front of the
  /// user is read first, so observers rebuilding for the switch see it clear.
  private func postActiveSessionChanged() {
    markActiveSessionReadIfViewed()
    NotificationCenter.default.post(name: .activeSessionDidChange, object: nil)
  }

  /// Mark a session unread or read by hand (the card menu). Unlike the
  /// automatic flag this applies to the session being viewed too; it then
  /// stays until the session is next switched to or starts a new turn.
  func setUnread(_ unread: Bool, sessionID: UUID) {
    sessions.first { $0.id == sessionID }?.setUnread(unread)
  }

  /// Mark a session done or not done by hand (the card menu).
  func setMarkedDone(_ done: Bool, sessionID: UUID) {
    sessions.first { $0.id == sessionID }?.setMarkedDone(done)
  }

  // MARK: - Group mode

  /// How the session bar lays out its cards. Manual groups are kept intact
  /// while Status is showing and come back when the user switches.
  private(set) var groupMode: SessionGroupMode = .manual
  /// Status buckets shown as a header only. Done starts collapsed.
  private(set) var collapsedBuckets: Set<SessionBucket> = [.done]

  func setGroupMode(_ mode: SessionGroupMode) {
    guard groupMode != mode else { return }
    groupMode = mode
    NotificationCenter.default.post(name: .sessionGroupModeDidChange, object: nil)
  }

  func setBucket(_ bucket: SessionBucket, collapsed: Bool) {
    guard collapsedBuckets.contains(bucket) != collapsed else { return }
    if collapsed { collapsedBuckets.insert(bucket) } else { collapsedBuckets.remove(bucket) }
    NotificationCenter.default.post(name: .sessionGroupModeDidChange, object: nil)
  }

  /// Restore the saved grouping view state without notifying per field.
  func restoreGroupMode(_ mode: SessionGroupMode, collapsedBuckets: Set<SessionBucket>) {
    groupMode = mode
    self.collapsedBuckets = collapsedBuckets
    NotificationCenter.default.post(name: .sessionGroupModeDidChange, object: nil)
  }

  /// Sessions in `bucket`, in display order.
  func sessions(in bucket: SessionBucket) -> [Session] {
    sessions.filter { $0.bucket == bucket }
  }

  /// "2 needs you · 2 working · 2 ready" for the bar and board headers.
  var bucketCountSummary: String {
    SessionBucket.countSummary(sessions.map(\.bucket))
  }

  var totalCost: Double {
    sessions.reduce(0) { $0 + $1.cost }
  }

  /// Cumulative cost across every session's full run history this app
  /// session, summing each session's lifetime figure.
  var lifetimeTotalCost: Double {
    sessions.reduce(0) { $0 + $1.lifetimeCost }
  }

  var totalTokensIn: Int {
    sessions.reduce(0) { $0 + $1.tokensIn }
  }

  var totalTokensOut: Int {
    sessions.reduce(0) { $0 + $1.tokensOut }
  }

  private init() {}

  /// Resolve an absolute path to the user's preferred shell. Prefers an
  /// absolute $SHELL, otherwise searches standard locations for zsh/bash.
  static func resolveShellPath(parentEnv: [String: String]) -> String {
    let fm = FileManager.default
    if let s = parentEnv["SHELL"], s.hasPrefix("/"), fm.isExecutableFile(atPath: s) {
      return s
    }
    // $SHELL is missing or a bare name — search common locations.
    let name = parentEnv["SHELL"].map { ($0 as NSString).lastPathComponent } ?? "zsh"
    let searchDirs = ["/bin", "/usr/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    for dir in searchDirs {
      let candidate = (dir as NSString).appendingPathComponent(name)
      if fm.isExecutableFile(atPath: candidate) { return candidate }
    }
    return "/bin/zsh"
  }

  /// Resolved binary path per agent. Install locations don't move during an
  /// app run, and a cache miss can cost a synchronous login-shell spawn on
  /// the main thread — restoring N sessions would otherwise pay it N times.
  private static var resolvedAgentPaths: [AgentKind: String] = [:]

  /// Find an absolute path to the agent's CLI binary. Falls back to the bare
  /// binary name so the shell's own PATH lookup is used as a last resort.
  static func resolveAgentPath(agent: AgentKind, augmentedPath: String) -> String {
    if let cached = resolvedAgentPaths[agent] { return cached }
    let resolved = uncachedResolveAgentPath(agent: agent, augmentedPath: augmentedPath)
    resolvedAgentPaths[agent] = resolved
    return resolved
  }

  private static func uncachedResolveAgentPath(agent: AgentKind, augmentedPath: String) -> String {
    let fm = FileManager.default
    let binary = agent.binaryName

    // 1) Search the caller-provided PATH first.
    for dir in augmentedPath.split(separator: ":").map(String.init) {
      let candidate = (dir as NSString).appendingPathComponent(binary)
      if fm.isExecutableFile(atPath: candidate) { return candidate }
    }

    // 2) Check common install locations the GUI-launched app PATH misses.
    for candidate in agent.fallbackBinaryPaths where fm.isExecutableFile(atPath: candidate) {
      return candidate
    }

    // 3) Ask an interactive login shell to resolve it. This picks up any
    // PATH the user configures in .zprofile/.zshrc even if we don't know
    // about the install location.
    if let resolved = runLoginShellCommand("command -v \(binary)"),
      !resolved.isEmpty,
      fm.isExecutableFile(atPath: resolved)
    {
      return resolved
    }

    // 4) Give up and let the shell try its own PATH.
    return binary
  }

  /// Synchronously runs `command` inside a login zsh and returns its trimmed
  /// stdout, or nil on failure. Used only for discovery at session creation.
  private static func runLoginShellCommand(_ command: String) -> String? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
    proc.arguments = ["-l", "-c", command]
    let out = Pipe.closeOnExec()
    proc.standardOutput = out
    proc.standardError = Pipe.closeOnExec()
    do {
      try proc.run()
      proc.waitUntilExit()
      let data = out.fileHandleForReading.readDataToEndOfFile()
      return String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    } catch {
      return nil
    }
  }

  /// Create a new session and return it. `agent` defaults to the persisted
  /// agent preference; pass one explicitly to restore or restart a session
  /// with the agent it originally launched with. `initialPrompt` is handed
  /// to the agent CLI as a positional argument so the session starts working
  /// on it immediately (used for ticket-linked worktrees).
  /// `resumeSessionId` relaunches the agent into a previous conversation
  /// (`claude --resume`) — used when restoring saved sessions.
  @discardableResult
  func createSession(
    name: String? = nil, command: String? = nil, worktreePath: String? = nil,
    agent: AgentKind? = nil, initialPrompt: String? = nil, resumeSessionId: String? = nil
  )
    -> Session
  {
    let agent = agent ?? AgentPreference.current
    // Read the model preference once so the card label and the launched CLI
    // can't disagree.
    let modelId = agent.preferredModelId
    let sessionName = name ?? "session-\(sessions.count + 1)"
    let session = Session(
      name: sessionName, worktreePath: worktreePath, agent: agent, launchModelId: modelId)
    session.resumedFromSessionId = resumeSessionId

    // Create the terminal view (ClaudeTerminalView intercepts PTY data).
    // Use a zero frame — autolayout will resize to the real visible area
    // once the view is parented in `terminalContainer`. Forking the child
    // process before that resize would bake a stale `cols`/`rows` into the
    // PTY's initial winsize, which makes Claude Code's TUI wrap and
    // cursor-position at a column count that doesn't match what's drawn.
    let tv = ClaudeTerminalView(frame: .zero)
    tv.nativeForegroundColor = Theme.text1
    tv.nativeBackgroundColor = Theme.bg
    tv.selectedTextBackgroundColor = Theme.selected
    tv.caretColor = Theme.accent
    tv.font = Theme.terminalMono(13)
    // The copy re-wrap heuristic models Claude Code's Ink renderer; Codex
    // draws its own full-screen TUI and gets SwiftTerm's plain copy.
    tv.joinsWrappedRowsOnCopy = agent == .claude
    // Both agents take a quoted reply into their input. Codex gets it as one
    // bracketed paste; Claude Code would collapse that into a placeholder.
    tv.supportsReply = true
    tv.sendsReplyAsTypedLines = agent == .claude
    session.terminalView = tv
    tv.onUserInput = { [weak session] in session?.noteUserInput() }

    // Wire PTY data stream to the analyzer for real-time state detection
    tv.onPtyData = { [weak session] bytes in
      session?.ptyAnalyzer.feed(bytes)
    }

    // Build the child env up front so we only start the process once the
    // view has settled into its final on-screen size below.
    let parentEnv = ProcessInfo.processInfo.environment
    // Resolve the shell to an absolute path. $SHELL may be unset or set to
    // a bare name like "zsh" (some setups do this), and execve requires an
    // absolute path — passing a bare name causes the child to exit 127.
    let shell = SessionManager.resolveShellPath(parentEnv: parentEnv)

    // Build a minimal, sanitized env for the child. Passing the full
    // ProcessInfo environment can make `execve` fail (exit code 127)
    // because it contains macOS-internal variables like DYLD_* and
    // __CF_USER_TEXT_ENCODING that can trip up exec on Apple Silicon.
    // Instead, we include only the handful of vars a shell actually
    // needs and compose PATH ourselves so Homebrew-installed tools
    // (like `claude` at /opt/homebrew/bin) are findable.
    let homebrewPaths = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
    let inheritedPath = parentEnv["PATH"] ?? ""
    let inheritedParts = inheritedPath.split(separator: ":").map(String.init)
    let composedPath = (homebrewPaths.filter { !inheritedParts.contains($0) } + inheritedParts)
      .joined(separator: ":")

    var envDict: [String: String] = [
      "TERM": "xterm-256color",
      "COLORTERM": "truecolor",
      "LANG": parentEnv["LANG"] ?? "en_US.UTF-8",
      "PATH": composedPath,
      "SHELL": shell,
      "HOME": parentEnv["HOME"] ?? NSHomeDirectory(),
      "USER": parentEnv["USER"] ?? NSUserName(),
      "LOGNAME": parentEnv["LOGNAME"] ?? NSUserName(),
    ]
    // Pass through a few more useful vars if the parent has them, but
    // skip anything DYLD_*, __CF*, XPC_*, or similarly system-internal.
    for key in ["LC_ALL", "LC_CTYPE", "TMPDIR", "TZ", "DISPLAY"] {
      if let v = parentEnv[key] { envDict[key] = v }
    }
    // Tag the shell so Claude Code hooks (which inherit the agent's
    // environment) can name this tab, and point the bridge at whichever
    // socket this app instance is listening on. Inert when hooks aren't
    // installed; the bridge script also exits early without the tag.
    envDict[ClaudeHooks.tabEnvVar] = session.id.uuidString
    if let socketPath = HookEventServer.shared.socketPath {
      envDict[ClaudeHooks.socketEnvVar] = socketPath
    }
    let env: [String] = envDict.map { "\($0.key)=\($0.value)" }

    // Resolve the agent command to an absolute path so we don't depend
    // on the spawned login shell re-sourcing PATH correctly.
    let agentBin = SessionManager.resolveAgentPath(agent: agent, augmentedPath: composedPath)
    let agentCmd = agent.launchCommand(
      binPath: agentBin, modelId: modelId, initialPrompt: initialPrompt,
      resumeSessionId: resumeSessionId)

    // Start transcript/status watchers for cost/token/state tracking.
    let watchDir = worktreePath ?? projectDir ?? FileManager.default.currentDirectoryPath
    session.startWatchers(directory: watchDir)

    // Register and broadcast the session first. The notification synchronously
    // drives DFTerminalPane to parent `tv` in its terminal container with the
    // real layout constraints; forcing layout immediately after gives the view
    // its final frame before we fork the child process.
    sessions.append(session)
    activeSessionIndex = sessions.count - 1

    SessionEvents.postListChanged()
    postActiveSessionChanged()

    tv.window?.layoutIfNeeded()
    tv.superview?.layoutSubtreeIfNeeded()

    if let cmd = command {
      SpawnGate.withLock {
        tv.startProcess(
          executable: shell,
          args: ["-l", "-c", cmd],
          environment: env,
          execName: nil)
      }
    } else {
      SpawnGate.withLock {
        tv.startProcess(
          executable: shell,
          args: ["--login"],
          environment: env,
          execName: nil)
      }
    }

    // The PTY's initial winsize now matches the visible area, so the shell
    // (and the agent once it launches) wrap at the same column count we
    // render. The kernel buffers the bytes until the shell calls read(), so
    // we don't need a delay before sending.
    if let wtPath = worktreePath {
      tv.send(txt: "cd \(shellSingleQuote(wtPath)) && clear && \(agentCmd)\r")
    } else {
      tv.send(txt: "clear && \(agentCmd)\r")
    }

    return session
  }

  /// Switch to session at index.
  func switchTo(index: Int) {
    guard index >= 0, index < sessions.count else { return }
    activeSessionIndex = index
    postActiveSessionChanged()
  }

  /// Switch to the session `offset` tabs away from the active one (-1 =
  /// previous, +1 = next), wrapping around at either end of the tab strip.
  func switchToAdjacent(offset: Int) {
    guard
      let index = SessionGrouping.adjacentIndex(
        from: activeSessionIndex, offset: offset, count: sessions.count),
      index != activeSessionIndex
    else { return }
    switchTo(index: index)
  }

  /// Close session at index.
  func closeSession(at index: Int) {
    guard index >= 0, index < sessions.count else { return }
    sessions[index].stopWatchers()
    sessions.remove(at: index)

    if sessions.isEmpty {
      activeSessionIndex = -1
    } else if activeSessionIndex >= sessions.count {
      activeSessionIndex = sessions.count - 1
    }

    SessionEvents.postListChanged()
    postActiveSessionChanged()
  }

  /// Update the session bound to a worktree after the worktree was renamed
  /// on disk: adopt the new name and path, and re-point the transcript and
  /// status watchers at the new directory.
  func worktreeRenamed(from oldPath: String, to newPath: String, newName: String) {
    // Match on symlink-resolved paths: callers pass git's realpath spelling
    // (e.g. /private/var) while the session may hold the unresolved one.
    let resolvedOld = URL(fileURLWithPath: oldPath).resolvingSymlinksInPath().path
    guard
      let session = sessions.first(where: { s in
        guard let p = s.worktreePath else { return false }
        return p == oldPath
          || URL(fileURLWithPath: p).resolvingSymlinksInPath().path == resolvedOld
      })
    else { return }
    session.name = newName
    // Carry the resume id across the watcher swap: the replacement watcher
    // starts blank, and the autosave triggered by the list change below
    // would otherwise persist nil for this session. Read before
    // stopWatchers() while the old watcher still holds the id.
    session.resumedFromSessionId = session.agentSessionId
    session.worktreePath = newPath
    session.stopWatchers()
    session.startWatchers(directory: newPath)
    SessionEvents.postListChanged()
  }

  /// Close session by ID.
  func closeSession(id: UUID) {
    if let idx = sessions.firstIndex(where: { $0.id == id }) {
      closeSession(at: idx)
    }
  }

  /// Move the session at `from` to `to`. Preserves which session is active.
  func moveSession(from: Int, to: Int) {
    guard from >= 0, from < sessions.count else { return }
    guard to >= 0, to <= sessions.count, to != from else { return }

    let activeID = activeSession?.id
    let priorActiveIndex = activeSessionIndex
    let moved = sessions.remove(at: from)
    // After removal, an insertion index past `from` shifts down by one.
    let insertAt = to > from ? to - 1 : to
    sessions.insert(moved, at: insertAt)

    // A plain reorder can't move a session across a group boundary; snap it
    // back into its group's block.
    normalizeOrder()

    if let id = activeID, let newIdx = sessions.firstIndex(where: { $0.id == id }) {
      activeSessionIndex = newIdx
    }

    SessionEvents.postListChanged()
    if activeSessionIndex != priorActiveIndex {
      postActiveSessionChanged()
    }
  }

  /// Restart session by ID — closes and re-creates with the same agent.
  func restartSession(id: UUID) {
    guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
    let old = sessions[idx]
    let groupID = old.groupID
    closeSession(at: idx)
    let fresh = createSession(name: old.name, worktreePath: old.worktreePath, agent: old.agent)
    fresh.tags = old.tags
    // Keep the restarted session where it was in the bar.
    if let g = groupID, groups.contains(where: { $0.id == g }) {
      move(sessionID: fresh.id, toGroup: g, at: idx)
    } else {
      move(sessionID: fresh.id, toGroup: nil, at: idx)
    }
  }

  // MARK: - Tags

  /// Toggle an emoji tag on a session: removes it when present, adds it
  /// otherwise. Returns false when nothing changed (not a single emoji, the
  /// session is at `SessionTags.maxTags`, or there is no such session).
  @discardableResult
  func toggleTag(_ emoji: String, sessionID: UUID) -> Bool {
    guard let session = sessions.first(where: { $0.id == sessionID }),
      let tags = SessionTags.toggling(emoji, in: session.tags)
    else { return false }
    let added = tags.count > session.tags.count
    session.tags = tags
    // QA runs share UserDefaults with real launches; keep their throwaway
    // tags out of the user's recents.
    if added, let emoji = tags.last, !QABridge.isQAMode {
      AppSettings.recentTagEmojis = SessionTags.recording(
        emoji, in: AppSettings.recentTagEmojis)
    }
    SessionEvents.postListChanged()
    return true
  }

  /// Remove every tag from a session.
  func clearTags(sessionID: UUID) {
    guard let session = sessions.first(where: { $0.id == sessionID }), !session.tags.isEmpty
    else { return }
    session.tags = []
    SessionEvents.postListChanged()
  }

  // MARK: - Claude Code hooks

  private var hookSweepTimer: Timer?

  /// Deliver a hook event to the tab it names. Events for tabs that no
  /// longer exist (closed before the agent exited) are dropped.
  func routeHookEvent(_ event: HookEvent) {
    guard let session = sessions.first(where: { $0.id == event.tabID }) else { return }
    session.applyHookEvent(event)
    startHookSweepIfNeeded()
  }

  /// A 5s sweep catches hook-bound sessions whose process died without a
  /// `SessionEnd`. Started on the first hook event; idle otherwise.
  private func startHookSweepIfNeeded() {
    guard hookSweepTimer == nil else { return }
    hookSweepTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
      MainActor.assumeIsolated {
        for session in SessionManager.shared.sessions { session.sweepHookProcess() }
      }
    }
  }

  // MARK: - Session groups

  func group(withID id: UUID) -> SessionGroup? {
    groups.first { $0.id == id }
  }

  /// Members of `group`, in display order.
  func sessions(in group: SessionGroup) -> [Session] {
    sessions.filter { $0.groupID == group.id }
  }

  /// Sessions that belong to no group, in display order.
  var ungroupedSessions: [Session] {
    sessions.filter { s in
      guard let g = s.groupID else { return true }
      return !groups.contains { $0.id == g }
    }
  }

  /// Create an empty group at the end of the group list.
  @discardableResult
  func createGroup(name: String, color: NSColor, id: UUID = UUID(), isCollapsed: Bool = false)
    -> SessionGroup
  {
    let group = SessionGroup(id: id, name: name, color: color, isCollapsed: isCollapsed)
    groups.append(group)
    SessionEvents.postListChanged()
    return group
  }

  func updateGroup(id: UUID, name: String, color: NSColor) {
    guard let group = group(withID: id) else { return }
    group.name = name
    group.color = color
    SessionEvents.postListChanged()
  }

  func setGroup(id: UUID, collapsed: Bool) {
    guard let group = group(withID: id), group.isCollapsed != collapsed else { return }
    group.isCollapsed = collapsed
    SessionEvents.postListChanged()
  }

  /// Delete a group. Its sessions stay open and become ungrouped, keeping
  /// their relative order.
  func deleteGroup(id: UUID) {
    guard groups.contains(where: { $0.id == id }) else { return }
    groups.removeAll { $0.id == id }
    for s in sessions where s.groupID == id { s.groupID = nil }
    reorderPreservingActive { normalizeOrder() }
  }

  /// Move the group at `from` so it sits at insertion index `to` of the
  /// current group list (0 = first, `groups.count` = last, the same
  /// convention as `moveSession`). The group's sessions travel with it in
  /// their existing order, and the active session stays active. Ungrouped
  /// sessions always render after every group, so a group can't be placed
  /// below them.
  func moveGroup(from: Int, to: Int) {
    guard let reordered = SessionGrouping.moving(groups, from: from, to: to) else { return }
    groups = reordered
    reorderPreservingActive { normalizeOrder() }
  }

  /// `moveGroup(from:to:)` addressed by group ID.
  func moveGroup(id: UUID, to: Int) {
    guard let from = groups.firstIndex(where: { $0.id == id }) else { return }
    moveGroup(from: from, to: to)
  }

  /// Move a session into `groupID` (nil = ungrouped), inserting at global
  /// index `index` (the position in the display order, before removal).
  /// The order is then normalized so the session lands inside its group's
  /// block even if `index` pointed elsewhere.
  func move(sessionID: UUID, toGroup groupID: UUID?, at index: Int) {
    guard let from = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
    reorderPreservingActive {
      let moved = sessions.remove(at: from)
      let clamped = min(max(index, 0), sessions.count + 1)
      let insertAt = min(clamped > from ? clamped - 1 : clamped, sessions.count)
      sessions.insert(moved, at: insertAt)
      moved.groupID = groupID
      normalizeOrder()
    }
  }

  /// Move a session to the end of a group (or of the ungrouped block).
  func move(sessionID: UUID, toGroup groupID: UUID?) {
    move(sessionID: sessionID, toGroup: groupID, at: sessions.count)
  }

  /// The Status preset: three lifecycle groups with random colors. Sessions
  /// are left where they are for the user to sort.
  func applyStatusPreset() {
    let colors = SessionGrouping.randomColors(
      count: SessionGrouping.statusPresetNames.count, avoiding: groups.map(\.color))
    for (name, color) in zip(SessionGrouping.statusPresetNames, colors) {
      groups.append(SessionGroup(name: name, color: color))
    }
    SessionEvents.postListChanged()
  }

  /// The Project preset: one group per repository, holding every session
  /// that lives in it. Sessions outside any repo are grouped by their name.
  /// Reuses an existing group with the same name rather than duplicating it.
  func applyProjectPreset() {
    var byName: [String: [Session]] = [:]
    var nameOrder: [String] = []
    for s in sessions {
      let key = s.repoName ?? s.displayName
      if byName[key] == nil { nameOrder.append(key) }
      byName[key, default: []].append(s)
    }
    let newNames = nameOrder.filter { name in !groups.contains { $0.name == name } }
    let colors = SessionGrouping.randomColors(count: newNames.count, avoiding: groups.map(\.color))
    for (name, color) in zip(newNames, colors) {
      groups.append(SessionGroup(name: name, color: color))
    }
    reorderPreservingActive {
      for name in nameOrder {
        guard let group = groups.first(where: { $0.name == name }) else { continue }
        for s in byName[name] ?? [] { s.groupID = group.id }
      }
      normalizeOrder()
    }
  }

  /// Replace the whole group list (used by session restore). Sessions
  /// pointing at unknown groups are left ungrouped by `normalizeOrder`.
  func restoreGroups(_ restored: [SessionGroup]) {
    groups = restored
    reorderPreservingActive { normalizeOrder() }
  }

  /// Re-sort `sessions` into the group display order without touching
  /// `activeSessionIndex`; callers wrap in `reorderPreservingActive`.
  private func normalizeOrder() {
    let order = SessionGrouping.displayOrder(
      groupIDs: sessions.map(\.groupID), groupOrder: groups.map(\.id))
    sessions = order.map { sessions[$0] }
  }

  /// Run a reorder, then re-point `activeSessionIndex` at the same session
  /// and post the list (and, if the index moved, active) notifications.
  private func reorderPreservingActive(_ body: () -> Void) {
    let activeID = activeSession?.id
    let priorActiveIndex = activeSessionIndex
    body()
    if let id = activeID, let newIdx = sessions.firstIndex(where: { $0.id == id }) {
      activeSessionIndex = newIdx
    }
    SessionEvents.postListChanged()
    if activeSessionIndex != priorActiveIndex {
      postActiveSessionChanged()
    }
  }

  /// Directory whose git branch the status bar should show. Read on the
  /// main thread; the actual `git` spawn happens off-main via
  /// `currentBranch(inDirectory:)`.
  var branchLookupDirectory: String {
    activeSession?.worktreePath ?? FileManager.default.currentDirectoryPath
  }

  /// Get the current git branch for `dir`. Spawns git and blocks until it
  /// exits, so call from a background queue (hence static + nonisolated:
  /// callers need no reference to the main-actor singleton).
  nonisolated static func currentBranch(inDirectory dir: String) -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    proc.arguments = ["-C", dir, "rev-parse", "--abbrev-ref", "HEAD"]
    proc.environment = WorktreeManager.gitEnvironment()
    let pipe = Pipe.closeOnExec()
    proc.standardOutput = pipe
    proc.standardError = Pipe.closeOnExec()
    do {
      try proc.run()
      proc.waitUntilExit()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        ?? "main"
    } catch {
      return "main"
    }
  }
}
