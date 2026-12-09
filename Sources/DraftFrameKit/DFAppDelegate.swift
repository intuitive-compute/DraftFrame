import AppKit

@MainActor
public final class DFAppDelegate: NSObject, NSApplicationDelegate {
  var windowController: DFWindowController?

  /// How long after the first ⌘Q a second press still counts as confirming the
  /// quit. The confirmation HUD stays up for exactly this long.
  private static let quitConfirmWindow: TimeInterval = 2.0
  /// When the most recent unconfirmed ⌘Q happened, or nil if there's no pending
  /// quit request (none yet, or the window already lapsed).
  private var lastQuitRequest: Date?

  /// "Model for New Sessions" submenu — repopulated when the agent
  /// preference changes, since each agent offers its own model list.
  private var modelMenu: NSMenu?

  override public init() {
    super.init()
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)

    // Set dock icon from bundled image
    if let iconPath = findAppIcon(),
      let icon = NSImage(contentsOfFile: iconPath)
    {
      NSApp.applicationIconImage = icon
    }

    // Request notification permissions and start observing session state
    NotificationManager.shared.requestAuthorization()

    // Request voice transcription permissions
    VoiceManager.shared.requestAuthorization()

    // Touch singletons so they begin observing session changes.
    _ = WatchdogManager.shared
    _ = PRMonitor.shared

    buildMenuBar()

    let wc = DFWindowController()
    wc.showWindow(nil)
    wc.window?.makeKeyAndOrderFront(nil)
    windowController = wc

    // QA automation bridge — no-op unless DRAFTFRAME_QA_SOCKET is set.
    QABridge.startIfEnabled(appDelegate: self)

    // Claude Code hook events. The listener is always up; whether Claude
    // Code sends anything depends on the opt-in installation below.
    HookEventServer.shared.startForApp()
    ClaudeHooks.repairIfNeeded()
    if !AppSettings.claudeHooksPrompted, !AppSettings.claudeHooksEnabled, !QABridge.isQAMode {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
        self?.offerClaudeHooksInstall()
      }
    }

    // Check for updates in the background (throttled to once per day).
    // Deferred a few seconds past launch so the update modal can't blot
    // out the main window mid-startup — clicking "Download" while the
    // window was still being constructed used to leave the app in a
    // half-initialized state where nothing visible happened.
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
      UpdateManager.shared.checkOnLaunchIfNeeded()
    }
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    true
  }

  /// Quit handler for ⌘Q and the Quit menu item. Requires two presses within
  /// `quitConfirmWindow`: the first shows a hint, the second actually quits.
  /// Other quit paths (closing the window, an update relaunch) skip this and go
  /// straight through `applicationShouldTerminate`.
  @objc private func requestQuit() {
    if let last = lastQuitRequest, Date().timeIntervalSince(last) < Self.quitConfirmWindow {
      lastQuitRequest = nil
      QuitConfirmationHUD.shared.hide()
      NSApp.terminate(nil)
      return
    }
    lastQuitRequest = Date()
    QuitConfirmationHUD.shared.show(duration: Self.quitConfirmWindow)
  }

  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // Save session state before quitting — but never from a QA run, whose
    // throwaway sessions would overwrite the user's real saved sessions.
    if !QABridge.isQAMode {
      SessionPersistence.shared.saveSessions()
    }

    // Close all sessions cleanly
    let sessions = SessionManager.shared.sessions
    for i in (0..<sessions.count).reversed() {
      sessions[i].stopWatchers()
    }

    // QA runs quit unattended; the worktree-cleanup alert below would hang
    // them, and QA-created worktrees are cleaned up by the QA script itself.
    if QABridge.isQAMode {
      return .terminateNow
    }

    // Check if there are draftframe-managed worktrees to clean up.
    let worktrees = WorktreeManager.shared.listWorktrees()
    let managedWorktrees = worktrees.filter { wt in
      !wt.isBare && WorktreeManager.isManagedWorktree(wt.path)
    }

    if !managedWorktrees.isEmpty {
      let alert = NSAlert()
      alert.messageText = "Clean up worktrees?"
      alert.informativeText =
        "There are \(managedWorktrees.count) draftframe-managed worktree(s). Remove them before quitting?"
      alert.alertStyle = .informational
      alert.addButton(withTitle: "Remove Worktrees")
      alert.addButton(withTitle: "Keep Worktrees")

      let response = alert.runModal()
      if response == .alertFirstButtonReturn {
        if let root = WorktreeManager.shared.repoRoot {
          for wt in managedWorktrees {
            try? WorktreeManager.shared.removeWorktree(repoRoot: root, path: wt.path)
          }
        }
      }
    }

    return .terminateNow
  }

  // MARK: - Menu Bar

  private func buildMenuBar() {
    let mainMenu = NSMenu()

    // App menu
    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "About DraftFrame", action: #selector(showAbout), keyEquivalent: "")
    appMenu.addItem(
      withTitle: "Check for Updates\u{2026}", action: #selector(checkForUpdates),
      keyEquivalent: "")
    appMenu.addItem(NSMenuItem.separator())
    let settingsItem = NSMenuItem(
      title: "Settings\u{2026}", action: #selector(openSettings), keyEquivalent: ",")
    settingsItem.target = self
    appMenu.addItem(settingsItem)
    appMenu.addItem(NSMenuItem.separator())
    let quitItem = NSMenuItem(
      title: "Quit DraftFrame", action: #selector(requestQuit), keyEquivalent: "q")
    quitItem.target = self
    appMenu.addItem(quitItem)
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    // Edit menu (standard Cut/Copy/Paste/Select All)
    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    editMenu.addItem(NSMenuItem.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(
      withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    // Cmd+Shift+R. Sent up the responder chain; the focused session terminal
    // enables it only while it has a selection it can quote.
    let replyItem = editMenu.addItem(
      withTitle: "Reply to Selection",
      action: #selector(ClaudeTerminalView.replyToSelection(_:)), keyEquivalent: "R")
    replyItem.image = ClaudeTerminalView.replyMenuIcon
    editMenu.addItem(NSMenuItem.separator())
    editMenu.addItem(withTitle: "Find\u{2026}", action: #selector(menuFind), keyEquivalent: "f")
    editMenu.addItem(withTitle: "Find Next", action: #selector(menuFindNext), keyEquivalent: "g")
    editMenu.addItem(
      withTitle: "Find Previous", action: #selector(menuFindPrevious), keyEquivalent: "G")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    // File menu
    let fileMenuItem = NSMenuItem()
    let fileMenu = NSMenu(title: "File")
    fileMenu.addItem(
      withTitle: "Open Project…", action: #selector(menuOpenProject), keyEquivalent: "o")
    fileMenu.addItem(NSMenuItem.separator())
    fileMenu.addItem(
      withTitle: "New Session", action: #selector(menuNewSession), keyEquivalent: "t")
    fileMenu.addItem(
      withTitle: "New Session with Worktree", action: #selector(menuNewWorktreeSession),
      keyEquivalent: "n")
    fileMenu.addItem(NSMenuItem.separator())
    fileMenu.addItem(
      withTitle: "Close Session", action: #selector(menuCloseSession), keyEquivalent: "w")
    fileMenuItem.submenu = fileMenu
    mainMenu.addItem(fileMenuItem)

    // View menu
    let viewMenuItem = NSMenuItem()
    let viewMenu = NSMenu(title: "View")
    viewMenu.addItem(
      withTitle: "Toggle Dashboard", action: #selector(menuToggleDashboard), keyEquivalent: "d")
    let sidebarItem = NSMenuItem(
      title: "Toggle Sidebar", action: #selector(menuToggleSidebar), keyEquivalent: "\\")
    viewMenu.addItem(sidebarItem)
    let quickTermItem = NSMenuItem(
      title: "Toggle Quick Terminal", action: #selector(menuToggleQuickTerminal), keyEquivalent: "`"
    )
    viewMenu.addItem(quickTermItem)
    viewMenuItem.submenu = viewMenu
    mainMenu.addItem(viewMenuItem)

    // Session menu
    let sessionMenuItem = NSMenuItem()
    let sessionMenu = NSMenu(title: "Session")
    // Cmd+Shift+[ / Cmd+Shift+] ("{" and "}" carry the Shift).
    sessionMenu.addItem(
      withTitle: "Show Previous Session", action: #selector(menuPreviousSession),
      keyEquivalent: "{")
    sessionMenu.addItem(
      withTitle: "Show Next Session", action: #selector(menuNextSession), keyEquivalent: "}")
    sessionMenu.addItem(NSMenuItem.separator())
    sessionMenu.addItem(
      withTitle: "Rename Session", action: #selector(menuRenameSession), keyEquivalent: "")
    sessionMenu.addItem(
      withTitle: "Restart Session", action: #selector(menuRestartSession), keyEquivalent: "")
    sessionMenu.addItem(NSMenuItem.separator())

    // Agent submenu — chooses which agent CLI new sessions launch.
    let agentItem = NSMenuItem(title: "Agent for New Sessions", action: nil, keyEquivalent: "")
    let agentMenu = NSMenu(title: "Agent for New Sessions")
    let currentAgent = AgentPreference.current
    for agent in AgentKind.allCases {
      let item = NSMenuItem(
        title: agent.displayName, action: #selector(menuSelectAgent(_:)), keyEquivalent: "")
      item.representedObject = agent.rawValue
      item.state = (agent == currentAgent) ? .on : .off
      agentMenu.addItem(item)
    }
    agentItem.submenu = agentMenu
    sessionMenu.addItem(agentItem)

    // Model submenu — chooses which model new sessions launch with. The
    // entries come from the selected agent, so picking an agent repopulates it.
    let modelItem = NSMenuItem(title: "Model for New Sessions", action: nil, keyEquivalent: "")
    let menu = NSMenu(title: "Model for New Sessions")
    modelItem.submenu = menu
    modelMenu = menu
    populateModelMenu()
    sessionMenu.addItem(modelItem)

    sessionMenuItem.submenu = sessionMenu
    mainMenu.addItem(sessionMenuItem)

    // Help menu
    let helpMenuItem = NSMenuItem()
    let helpMenu = NSMenu(title: "Help")
    helpMenu.addItem(withTitle: "About DraftFrame", action: #selector(showAbout), keyEquivalent: "")
    helpMenu.addItem(
      withTitle: "Keyboard Shortcuts", action: #selector(showKeyboardShortcuts), keyEquivalent: "")
    helpMenu.addItem(NSMenuItem.separator())
    helpMenu.addItem(
      withTitle: "Claude Code Hooks Status\u{2026}", action: #selector(showClaudeHooksStatus),
      keyEquivalent: "")
    helpMenuItem.submenu = helpMenu
    mainMenu.addItem(helpMenuItem)

    NSApp.mainMenu = mainMenu
  }

  // MARK: - Menu Actions

  @objc private func menuOpenProject() {
    windowController?.promptOpenProject()
  }

  @objc private func menuNewSession() {
    let count = SessionManager.shared.sessions.count + 1
    windowController?.terminalPane.createNewSession(name: "session-\(count)")
  }

  @objc private func menuNewWorktreeSession() {
    ShortcutManager.shared.onNewSessionWithWorktree?()
  }

  @objc private func menuCloseSession() {
    let idx = SessionManager.shared.activeSessionIndex
    if idx >= 0 {
      SessionManager.shared.closeSession(at: idx)
    }
  }

  @objc private func menuToggleDashboard() {
    windowController?.dashboard.toggle()
  }

  @objc private func menuToggleSidebar() {
    windowController?.toggleSidebar()
  }

  @objc private func menuToggleQuickTerminal() {
    DFQuickTerminal.shared.toggle()
  }

  @objc private func menuFind() {
    windowController?.performFind(.open)
  }

  @objc private func menuFindNext() {
    windowController?.performFind(.next)
  }

  @objc private func menuFindPrevious() {
    windowController?.performFind(.previous)
  }

  @objc private func menuPreviousSession() {
    SessionManager.shared.switchToAdjacent(offset: -1)
  }

  @objc private func menuNextSession() {
    SessionManager.shared.switchToAdjacent(offset: 1)
  }

  @objc private func menuRenameSession() {
    let idx = SessionManager.shared.activeSessionIndex
    windowController?.terminalPane.promptRenameSession(at: idx)
  }

  @objc private func menuRestartSession() {
    guard let session = SessionManager.shared.activeSession else { return }
    SessionManager.shared.restartSession(id: session.id)
  }

  /// Fill the model submenu with the current agent's models, checking the
  /// persisted choice for that agent.
  private func populateModelMenu() {
    guard let menu = modelMenu else { return }
    menu.removeAllItems()
    let agent = AgentPreference.current
    let currentId = agent.preferredModelId
    for model in agent.models {
      let item = NSMenuItem(
        title: model.displayName, action: #selector(menuSelectModel(_:)), keyEquivalent: "")
      item.representedObject = model.id
      item.state = (model.id == currentId) ? .on : .off
      menu.addItem(item)
    }
  }

  @objc private func menuSelectAgent(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let agent = AgentKind(rawValue: raw)
    else { return }
    AgentPreference.current = agent
    if let parent = sender.menu {
      for item in parent.items {
        item.state = (item === sender) ? .on : .off
      }
    }
    populateModelMenu()
  }

  @objc private func menuSelectModel(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    AgentPreference.current.preferredModelId = id
    // Rebuilding derives the checkmark from the persisted choice.
    populateModelMenu()
  }

  private func findAppIcon() -> String? {
    // Look for AppIcon.png relative to the executable
    let execPath = CommandLine.arguments[0]
    let execDir = (execPath as NSString).deletingLastPathComponent

    // Check next to executable
    let beside = (execDir as NSString).appendingPathComponent("AppIcon.png")
    if FileManager.default.fileExists(atPath: beside) { return beside }

    // Check in Sources/DraftFrame/ (dev mode)
    var search = execDir
    for _ in 0..<10 {
      let candidate = (search as NSString).appendingPathComponent("Sources/DraftFrame/AppIcon.png")
      if FileManager.default.fileExists(atPath: candidate) { return candidate }
      search = (search as NSString).deletingLastPathComponent
      if search == "/" { break }
    }

    return nil
  }

  @objc private func checkForUpdates() {
    UpdateManager.shared.checkNow()
  }

  @objc private func openSettings() {
    DFSettingsWindow.shared.show()
  }

  @objc private func showKeyboardShortcuts() {
    DFShortcutsWindow.shared.show()
  }

  // MARK: - Claude Code hooks

  /// One-time first-launch offer. Installing edits `~/.claude/settings.json`,
  /// so it never happens silently.
  private func offerClaudeHooksInstall() {
    AppSettings.claudeHooksPrompted = true
    let alert = NSAlert()
    alert.messageText = "Use Claude Code hooks for session status?"
    alert.informativeText = ClaudeHooksSettings.explanation
    alert.alertStyle = .informational
    alert.addButton(withTitle: "Enable Hooks")
    alert.addButton(withTitle: "Not Now")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    if let error = ClaudeHooksSettings.setEnabled(true) {
      ClaudeHooksSettings.presentError(error)
    }
  }

  @objc private func showClaudeHooksStatus() {
    let alert = NSAlert()
    alert.messageText = "Claude Code Hooks"
    alert.informativeText = ClaudeHooksSettings.healthReport()
    alert.alertStyle = .informational
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Open Settings")
    if alert.runModal() == .alertSecondButtonReturn {
      DFSettingsWindow.shared.show()
    }
  }

  @objc private func showAbout() {
    let alert = NSAlert()
    alert.messageText = "DraftFrame"
    alert.informativeText =
      "Version \(UpdateManager.currentVersion)\n\n"
      + "A multi-session terminal for Claude Code and Codex.\n\n"
      + "Manage parallel agent sessions with worktree isolation, live status tracking, and a built-in toolkit."
    alert.alertStyle = .informational
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }
}
