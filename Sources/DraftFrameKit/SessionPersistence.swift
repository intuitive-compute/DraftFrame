import Foundation

/// Saves and restores the working state — open project, sessions, and their
/// Claude session ids — across app launches. Persists to
/// ~/.config/draftframe/sessions.json. State is written on quit and
/// periodically while running (so a crash loses at most one interval), and
/// restored sessions relaunch with `claude --resume` when the original
/// conversation's transcript still exists.
/// Main-actor isolated: reads and mutates SessionManager state.
@MainActor
final class SessionPersistence {
  static let shared = SessionPersistence()

  private static let configDir = NSHomeDirectory() + "/.config/draftframe"
  private static let sessionsPath = configDir + "/sessions.json"

  /// How often the running state is snapshotted to disk between the
  /// event-driven saves. Only exists to bound crash loss.
  private static let autoSaveInterval: TimeInterval = 30

  private var autoSaveTimer: Timer?

  private init() {}

  // MARK: - Data Model

  struct SavedSession: Codable {
    let name: String
    let worktreePath: String?
    /// AgentKind raw value. Optional so files written before agent support
    /// still decode; those sessions were always Claude.
    let agent: String?
    /// The agent CLI's own session id (what `claude --resume` takes).
    /// Optional: unknown until the agent writes its transcript, and absent
    /// in files written by older app versions.
    let agentSessionId: String?
    /// `SessionGroup.id` this session sits in; nil/absent = ungrouped.
    var groupID: UUID? = nil
    /// Emoji tags on the session card. Optional so files written before
    /// tags existed still decode; nil/absent = untagged.
    var tags: [String]? = nil
    /// Whether the session had finished work the user had not looked at.
    /// Optional so older files still decode; nil/absent = read.
    var unread: Bool? = nil
    /// The last prompt, task list, and closing message shown on the card,
    /// so a relaunch does not blank them. Only classified, display-safe text
    /// is saved (see `SessionActivity`). Optional for older files.
    var lastPrompt: String? = nil
    var tasks: [TaskItem]? = nil
    var closingMessage: String? = nil
    /// The "Mark as Done" flag. Optional for older files; nil/absent = not done.
    var done: Bool? = nil
  }

  struct SavedGroup: Codable {
    let id: UUID
    let name: String
    /// `#RRGGBB`.
    let color: String
    let isCollapsed: Bool
  }

  struct SessionsFile: Codable {
    let projectDir: String
    let sessions: [SavedSession]
    /// Which session was selected at save time. Optional for old files.
    let activeSessionIndex: Int?
    /// Session groups in display order. Optional for old files.
    var groups: [SavedGroup]? = nil
    /// The session bar's grouping mode. Optional for old files (= manual).
    var groupMode: SessionGroupMode? = nil
    /// Status buckets left collapsed. Optional for old files (= Done only).
    var collapsedBuckets: [SessionBucket]? = nil
  }

  // MARK: - Save

  /// Save current sessions to disk. Called on quit and by the autosave
  /// timer/observer. An empty session list clears the file — restoring
  /// sessions the user deliberately closed would be worse than nothing.
  func saveSessions() {
    // QA runs share this file with real launches; never let their throwaway
    // sessions overwrite the user's real saved state.
    if QABridge.isQAMode { return }
    // Nothing open yet (startup, before a project is chosen) — don't touch
    // the saved state the launch flow is about to restore.
    guard let projectDir = SessionManager.shared.projectDir else { return }

    let sessions = SessionManager.shared.sessions
    guard !sessions.isEmpty else {
      clearSavedSessions()
      return
    }

    let saved = Self.dedupingResumeIds(
      sessions.map { session in
        SavedSession(
          name: session.name, worktreePath: session.worktreePath,
          agent: session.agent.rawValue,
          agentSessionId: session.agentSessionId,
          groupID: session.groupID,
          tags: session.tags.isEmpty ? nil : session.tags,
          unread: session.isUnread ? true : nil,
          lastPrompt: session.activity.lastPrompt,
          tasks: session.activity.tasks.isEmpty ? nil : session.activity.tasks.items,
          closingMessage: session.activity.closingMessage,
          done: session.isMarkedDone ? true : nil)
      })
    let groups = SessionManager.shared.groups.map { g in
      SavedGroup(
        id: g.id, name: g.name, color: SessionGrouping.hexString(g.color),
        isCollapsed: g.isCollapsed)
    }

    let file = SessionsFile(
      projectDir: projectDir, sessions: saved,
      activeSessionIndex: SessionManager.shared.activeSessionIndex,
      groups: groups,
      groupMode: SessionManager.shared.groupMode,
      collapsedBuckets: SessionBucket.allCases.filter {
        SessionManager.shared.collapsedBuckets.contains($0)
      })

    let fm = FileManager.default
    let dir = SessionPersistence.configDir
    if !fm.fileExists(atPath: dir) {
      try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    if let data = try? encoder.encode(file) {
      fm.createFile(atPath: SessionPersistence.sessionsPath, contents: data)
    }
  }

  /// Begin saving state periodically and on session-list changes, so a crash
  /// or force-quit loses at most `autoSaveInterval` of state. Idempotent;
  /// started once the initial project is open (starting earlier would let a
  /// save of the empty startup state clear the file before restore runs).
  func startAutoSave() {
    guard autoSaveTimer == nil, !QABridge.isQAMode else { return }

    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionListChanged),
      name: .sessionListDidChange, object: nil)
    // The unread flag is part of the saved state but changes without a list
    // change (a background session finishing, the user switching to it).
    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionListChanged),
      name: .sessionUnreadDidChange, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionListChanged),
      name: .sessionGroupModeDidChange, object: nil)

    let timer = Timer.scheduledTimer(
      withTimeInterval: Self.autoSaveInterval, repeats: true
    ) { _ in
      // The timer fires on the main run loop; the hop makes that
      // main-actor guarantee explicit for the compiler.
      DispatchQueue.main.async {
        SessionPersistence.shared.saveSessions()
      }
    }
    timer.tolerance = 5
    autoSaveTimer = timer
  }

  @objc private func sessionListChanged() {
    saveSessions()
  }

  /// Drop duplicate resume ids, keeping the first occurrence. Two tabs
  /// sharing a working directory can converge on the same newest transcript;
  /// resuming one conversation from two sessions would put two claude
  /// processes on one transcript, so later duplicates restore fresh instead.
  nonisolated static func dedupingResumeIds(_ sessions: [SavedSession]) -> [SavedSession] {
    var seen = Set<String>()
    return sessions.map { s in
      guard let id = s.agentSessionId, !seen.insert(id).inserted else { return s }
      var copy = SavedSession(
        name: s.name, worktreePath: s.worktreePath, agent: s.agent, agentSessionId: nil,
        groupID: s.groupID, tags: s.tags, unread: s.unread)
      // The duplicate restores as a fresh conversation, so the prompt and
      // steps of the one it lost do not describe it.
      copy.done = s.done
      return copy
    }
  }

  // MARK: - Restore

  /// The project directory the last saved state belongs to, or nil when
  /// there is no saved state. Used at launch to reopen where the user
  /// left off.
  var lastProjectDir: String? {
    loadSessionsFile()?.projectDir
  }

  /// Check if there are saved sessions for the given project directory.
  func hasSavedSessions(for projectDir: String) -> Bool {
    guard let file = loadSessionsFile() else { return false }
    return file.projectDir == projectDir && !file.sessions.isEmpty
  }

  /// Load saved sessions from disk. Returns nil if no file or wrong project.
  func loadSavedSessions(for projectDir: String) -> [SavedSession]? {
    guard let file = loadSessionsFile() else { return nil }
    guard file.projectDir == projectDir, !file.sessions.isEmpty else { return nil }
    return file.sessions
  }

  /// Restore saved sessions by creating them in SessionManager, resuming
  /// each Claude conversation whose transcript still exists. Returns whether
  /// any session was restored, so the caller can fall back to a fresh one.
  @discardableResult
  func restoreSessions(for projectDir: String) -> Bool {
    guard let file = loadSessionsFile(),
      file.projectDir == projectDir, !file.sessions.isEmpty
    else { return false }

    // The saved active index is relative to the saved list; sessions may
    // already exist (another project's tabs), so offset by where the
    // restored block begins.
    let firstRestoredIndex = SessionManager.shared.sessions.count
    // Never hand the same conversation to two sessions — two claude
    // processes appending to one transcript corrupt it. Files written by
    // current code are already deduped at save time; this covers older or
    // hand-edited files.
    var usedResumeIds = Set<String>()

    // Groups come back first so restored sessions can be slotted into them.
    // Merged with any groups already present (another project's tabs).
    let existingIDs = Set(SessionManager.shared.groups.map(\.id))
    let restoredGroups = (file.groups ?? []).compactMap { g -> SessionGroup? in
      guard !existingIDs.contains(g.id), let color = SessionGrouping.color(fromHex: g.color)
      else { return nil }
      return SessionGroup(id: g.id, name: g.name, color: color, isCollapsed: g.isCollapsed)
    }

    var restoredUnread: [Session] = []

    for entry in file.sessions {
      // Verify worktree path still exists if specified
      var wtPath = entry.worktreePath
      if let path = wtPath, !FileManager.default.fileExists(atPath: path) {
        wtPath = nil
      }

      let agent = entry.agent.flatMap(AgentKind.init(rawValue:)) ?? .claude
      let workDir = wtPath ?? projectDir

      // Resume the previous conversation only when its transcript is still
      // on disk for the directory the session will actually launch in —
      // `claude --resume` with a stale id fails outright, which would leave
      // the restored tab sitting on an error.
      var resumeId: String?
      if agent == .claude, let sid = entry.agentSessionId, !usedResumeIds.contains(sid),
        SessionJSONLWatcher.transcriptExists(sessionId: sid, workingDirectory: workDir)
      {
        resumeId = sid
        usedResumeIds.insert(sid)
      }

      let session = SessionManager.shared.createSession(
        name: entry.name, worktreePath: workDir, agent: agent,
        resumeSessionId: resumeId)
      session.groupID = entry.groupID
      session.tags = SessionTags.sanitized(entry.tags ?? [])
      if entry.unread == true { restoredUnread.append(session) }
      // A conversation that is not being resumed starts over; what the old
      // one was doing would be wrong on its card.
      if resumeId != nil {
        var activity = SessionActivity()
        activity.lastPrompt = entry.lastPrompt
        activity.tasks = TaskList(items: entry.tasks ?? [])
        activity.closingMessage = entry.closingMessage
        session.setActivity(activity)
      }
      if entry.done == true { session.setMarkedDone(true) }
      // Codex reports no state until a real turn runs, so only Claude's
      // relaunch can pass through a working state on its way up.
      session.isSettlingAfterRestore = agent == .claude
    }

    // Installing the groups re-sorts sessions into their blocks. The saved
    // list was already in that order, so this only fixes hand-edited files.
    SessionManager.shared.restoreGroups(SessionManager.shared.groups + restoredGroups)

    SessionManager.shared.restoreGroupMode(
      file.groupMode ?? .manual,
      collapsedBuckets: file.collapsedBuckets.map(Set.init) ?? [.done])

    // Reselect the session that was active at save time.
    let count = SessionManager.shared.sessions.count
    if let idx = file.activeSessionIndex, idx >= 0, firstRestoredIndex + idx < count {
      SessionManager.shared.switchTo(index: firstRestoredIndex + idx)
    }

    // Unread flags go on last: creating and reselecting sessions above makes
    // each one active for a moment, which would read it. The session the
    // user ends up looking at is read by being in front of them.
    for session in restoredUnread where !SessionManager.shared.isViewing(session) {
      session.setUnread(true)
    }

    // Rewrite the file from the live state (each restored session keeps its
    // resume id via `resumedFromSessionId`), so a crash right after restore
    // still finds the same workspace next launch.
    saveSessions()
    return true
  }

  /// Remove the saved sessions file.
  func clearSavedSessions() {
    try? FileManager.default.removeItem(atPath: SessionPersistence.sessionsPath)
  }

  // MARK: - Private

  private func loadSessionsFile() -> SessionsFile? {
    guard let data = FileManager.default.contents(atPath: SessionPersistence.sessionsPath) else {
      return nil
    }
    return try? JSONDecoder().decode(SessionsFile.self, from: data)
  }
}
