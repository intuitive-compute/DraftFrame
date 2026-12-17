import AppKit

// MARK: - Watchdog Model

enum WatchdogTrigger {
  case needsAttention  // session enters .needsAttention state
  case idleAfterWork  // session goes from generating/thinking to userInput
  case periodic(seconds: Int)  // check every N seconds
}

enum WatchdogResponse {
  case notify  // just send macOS notification
  case autoAccept  // auto-type "y" to accept prompts
  case sendText(String)  // send custom text to the session
  case runCommand(String)  // run a shell command and send output
}

struct Watchdog: Identifiable {
  let id: UUID
  var name: String
  var isEnabled: Bool
  var sessionID: UUID?  // nil = watch all sessions
  var trigger: WatchdogTrigger
  var response: WatchdogResponse

  /// Human-readable "what this does" line, used as the sidebar row tooltip.
  var summary: String {
    let action: String
    switch response {
    case .notify:
      action = "Sends a macOS notification"
    case .autoAccept:
      action = "Types \"y\" to accept the pending prompt"
    case .sendText(let text):
      action = "Sends \"\(text)\" to the session"
    case .runCommand(let command):
      action = "Runs `\(command)` and sends the output to the session"
    }

    let condition: String
    switch trigger {
    case .needsAttention:
      condition = "when a session needs attention"
    case .idleAfterWork:
      condition = "when a session finishes working"
    case .periodic(let seconds):
      condition = "every \(seconds) seconds"
    }

    let scope = sessionID == nil ? "" : " Watches a single session."
    return "\(action) \(condition).\(scope)"
  }
}

// MARK: - WatchdogManager

/// Singleton that manages watchdogs — semi-autonomous monitors that watch
/// Claude sessions and auto-respond when certain conditions are met.
/// Main-actor isolated: driven by session events and main-runloop timers.
@MainActor
final class WatchdogManager {
  static let shared = WatchdogManager()

  private(set) var watchdogs: [Watchdog] = []

  /// Log of all watchdog actions: (timestamp, description).
  private(set) var watchdogLog: [(Date, String)] = []

  /// Timers for periodic watchdogs, keyed by watchdog ID.
  private var periodicTimers: [UUID: Timer] = [:]

  private init() {
    loadDefaults()

    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionStateChanged(_:)),
      name: .sessionStateDidChange, object: nil
    )
  }

  // No deinit: the shared singleton never deallocates, so observer removal
  // and timer invalidation there would be dead code (and deinit can't touch
  // main-actor state under strict concurrency).

  // MARK: - Default Watchdogs

  static let autoAcceptName = "Auto-accept tools"
  static let notifyOnFinishName = "Notify on finish"

  /// IDs of the built-in watchdogs mapped to the settings key used to
  /// persist their enabled state across launches.
  private var builtinSettingsNames: [UUID: String] = [:]

  private func loadDefaults() {
    let autoAcceptID = UUID()
    let notifyID = UUID()
    builtinSettingsNames = [
      autoAcceptID: Self.autoAcceptName,
      notifyID: Self.notifyOnFinishName,
    ]
    watchdogs = [
      Watchdog(
        id: autoAcceptID,
        name: Self.autoAcceptName,
        isEnabled: AppSettings.watchdogEnabled(name: Self.autoAcceptName, fallback: false),
        sessionID: nil,
        trigger: .needsAttention,
        response: .autoAccept
      ),
      Watchdog(
        id: notifyID,
        name: Self.notifyOnFinishName,
        isEnabled: AppSettings.watchdogEnabled(name: Self.notifyOnFinishName, fallback: true),
        sessionID: nil,
        trigger: .idleAfterWork,
        response: .notify
      ),
    ]
  }

  /// Built-in watchdogs remember their enabled state across launches.
  private func persistEnabledIfBuiltin(id: UUID, isEnabled: Bool) {
    guard let name = builtinSettingsNames[id] else { return }
    AppSettings.setWatchdogEnabled(name: name, isEnabled)
  }

  /// Set a built-in watchdog's enabled state by its settings name. Used by
  /// the settings window; persists even if the watchdog was removed.
  func setEnabled(_ enabled: Bool, builtinName: String) {
    AppSettings.setWatchdogEnabled(name: builtinName, enabled)
    guard let id = builtinSettingsNames.first(where: { $0.value == builtinName })?.key,
      let idx = watchdogs.firstIndex(where: { $0.id == id }),
      watchdogs[idx].isEnabled != enabled
    else { return }
    var updated = watchdogs[idx]
    updated.isEnabled = enabled
    updateWatchdog(updated)
  }

  /// Current enabled state for a built-in watchdog: the live watchdog if it
  /// still exists, otherwise the persisted setting.
  func isEnabled(builtinName: String, fallback: Bool) -> Bool {
    if let id = builtinSettingsNames.first(where: { $0.value == builtinName })?.key,
      let wd = watchdogs.first(where: { $0.id == id })
    {
      return wd.isEnabled
    }
    return AppSettings.watchdogEnabled(name: builtinName, fallback: fallback)
  }

  // MARK: - CRUD

  func addWatchdog(_ watchdog: Watchdog) {
    watchdogs.append(watchdog)
    if watchdog.isEnabled {
      startPeriodicTimerIfNeeded(for: watchdog)
    }
    NotificationCenter.default.post(name: .watchdogsDidChange, object: nil)
  }

  func removeWatchdog(id: UUID) {
    stopPeriodicTimer(for: id)
    watchdogs.removeAll { $0.id == id }
    NotificationCenter.default.post(name: .watchdogsDidChange, object: nil)
  }

  func updateWatchdog(_ updated: Watchdog) {
    guard let idx = watchdogs.firstIndex(where: { $0.id == updated.id }) else { return }
    let old = watchdogs[idx]
    watchdogs[idx] = updated

    // Handle periodic timer changes
    if !updated.isEnabled {
      stopPeriodicTimer(for: updated.id)
    } else {
      // Restart timer if trigger changed or was just enabled
      let triggerChanged: Bool
      switch (old.trigger, updated.trigger) {
      case (.periodic(let a), .periodic(let b)): triggerChanged = a != b
      case (.periodic, _), (_, .periodic): triggerChanged = true
      default: triggerChanged = false
      }
      if triggerChanged || (!old.isEnabled && updated.isEnabled) {
        stopPeriodicTimer(for: updated.id)
        startPeriodicTimerIfNeeded(for: updated)
      }
    }

    persistEnabledIfBuiltin(id: updated.id, isEnabled: updated.isEnabled)
    NotificationCenter.default.post(name: .watchdogsDidChange, object: nil)
  }

  func toggleWatchdog(id: UUID) {
    guard let idx = watchdogs.firstIndex(where: { $0.id == id }) else { return }
    watchdogs[idx].isEnabled.toggle()
    if watchdogs[idx].isEnabled {
      startPeriodicTimerIfNeeded(for: watchdogs[idx])
    } else {
      stopPeriodicTimer(for: id)
    }
    persistEnabledIfBuiltin(id: id, isEnabled: watchdogs[idx].isEnabled)
    NotificationCenter.default.post(name: .watchdogsDidChange, object: nil)
  }

  // MARK: - Session State Observation

  /// The typed event carries the transition, so there's no per-session state
  /// diffing (or its cleanup) here anymore.
  @objc private func sessionStateChanged(_ note: Notification) {
    guard let change = SessionEvents.stateChange(note),
      let session = SessionManager.shared.sessions.first(where: { $0.id == change.id })
    else { return }

    for watchdog in watchdogs where watchdog.isEnabled {
      // Check session scope
      if let targetID = watchdog.sessionID, targetID != change.id {
        continue
      }

      let shouldFire: Bool
      switch watchdog.trigger {
      case .needsAttention:
        shouldFire = change.new == .needsAttention

      case .idleAfterWork:
        let wasWorking = change.old == .generating || change.old == .thinking
        shouldFire = wasWorking && change.new == .userInput

      case .periodic:
        // Periodic triggers are handled by timers, not state transitions
        shouldFire = false
      }

      if shouldFire {
        executeResponse(watchdog.response, for: session, watchdog: watchdog)
      }
    }
  }

  // MARK: - Periodic Timers

  private func startPeriodicTimerIfNeeded(for watchdog: Watchdog) {
    guard case .periodic(let seconds) = watchdog.trigger, watchdog.isEnabled else { return }

    let interval = TimeInterval(max(seconds, 1))
    let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      // Scheduled on the main run loop, matching this class's isolation.
      MainActor.assumeIsolated {
        self?.firePeriodicWatchdog(id: watchdog.id)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    periodicTimers[watchdog.id] = timer
  }

  private func stopPeriodicTimer(for watchdogID: UUID) {
    periodicTimers[watchdogID]?.invalidate()
    periodicTimers.removeValue(forKey: watchdogID)
  }

  private func firePeriodicWatchdog(id: UUID) {
    guard let watchdog = watchdogs.first(where: { $0.id == id }),
      watchdog.isEnabled
    else { return }

    let sessions = SessionManager.shared.sessions
    for session in sessions {
      if let targetID = watchdog.sessionID, targetID != session.id {
        continue
      }
      executeResponse(watchdog.response, for: session, watchdog: watchdog)
    }
  }

  // MARK: - Response Execution

  private func executeResponse(
    _ response: WatchdogResponse, for session: Session, watchdog: Watchdog
  ) {
    let logPrefix = "[\(watchdog.name)] \(session.name)"

    switch response {
    case .notify:
      let msg = "\(logPrefix): sending notification"
      appendLog(msg)
      NotificationManager.shared.sendWatchdogNotification(
        title: "Watchdog: \(watchdog.name)",
        body: "Session \"\(session.name)\" triggered \(watchdog.name)"
      )

    case .autoAccept:
      // Auto-accept answers permission prompts. A question or a plan to
      // review is the agent asking for a decision; "y" is not an answer.
      if let kind = session.activity.need?.kind, kind != .permission {
        appendLog("\(logPrefix): not auto-accepting a \(kind.label.lowercased())")
        return
      }
      let msg = "\(logPrefix): auto-accepting (sending 'y')"
      appendLog(msg)
      session.terminalView?.send(txt: "y\r")

    case .sendText(let text):
      let msg = "\(logPrefix): sending text \"\(text)\""
      appendLog(msg)
      if let tv = session.terminalView {
        PromptSubmitter.typeThenEnter(text, write: { [weak tv] in tv?.send(txt: $0) })
      }

    case .runCommand(let cmd):
      let msg = "\(logPrefix): running command \"\(cmd)\""
      appendLog(msg)
      Self.runShellCommand(cmd) { [weak self] output in
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        self?.appendLog("\(logPrefix): command output: \(trimmed)")
        session.terminalView?.send(txt: trimmed + "\r")
      }
    }
  }

  /// Runs `command` in a login shell off the main thread and delivers its
  /// output back on the main actor.
  private nonisolated static func runShellCommand(
    _ command: String, completion: @escaping @MainActor @Sendable (String) -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      let proc = Process()
      let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
      proc.executableURL = URL(fileURLWithPath: shell)
      proc.arguments = ["-l", "-c", command]

      let pipe = Pipe.closeOnExec()
      proc.standardOutput = pipe
      proc.standardError = pipe

      let output: String
      do {
        try proc.run()
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        output = String(data: data, encoding: .utf8) ?? ""
      } catch {
        output = "Error: \(error.localizedDescription)"
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          completion(output)
        }
      }
    }
  }

  private func appendLog(_ message: String) {
    let entry = (Date(), message)
    watchdogLog.append(entry)
    NSLog("[Watchdog] %@", message)

    // Cap the log at 500 entries
    if watchdogLog.count > 500 {
      watchdogLog.removeFirst(watchdogLog.count - 500)
    }
  }
}

// MARK: - Notification Name

extension Notification.Name {
  static let watchdogsDidChange = Notification.Name("DFWatchdogsDidChange")
}
