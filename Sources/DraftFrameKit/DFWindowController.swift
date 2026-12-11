import AppKit

final class DFWindowController: NSWindowController {

  let sidebar = DFSidebar()
  let terminalPane = DFTerminalPane()
  let codeEditor = DFCodeEditor()
  let sessionBar = DFSessionBar()
  let statusBar = DFStatusBar()
  let dashboard = DFDashboard()
  let diffOverlay = DFDiffOverlay()
  /// Find bar for the active session's terminal, floating top-right.
  let terminalSearch = DFTerminalSearchBar()

  private var editorVisible = false

  /// Width constraint for the sidebar — mutated by the resize handle.
  private var sidebarWidthConstraint: NSLayoutConstraint?

  /// Bounds for the sidebar's resizable width.
  private let sidebarMinWidth: CGFloat = 160
  private let sidebarMaxWidth: CGFloat = 500

  /// UserDefaults key for persisting the sidebar width across launches.
  private let sidebarWidthKey = "DFSidebarWidth"

  init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1400, height: 860),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "DraftFrame"
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.backgroundColor = Theme.bg
    window.minSize = NSSize(width: 800, height: 400)
    window.center()

    super.init(window: window)
    buildLayout()
    setupShortcuts()

    // Reopen where the user left off; prompt only when there's nothing
    // to reopen.
    DispatchQueue.main.async { [weak self] in
      self?.openInitialProject()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func buildLayout() {
    guard let contentView = window?.contentView else { return }
    contentView.wantsLayer = true

    // Main horizontal stack: sidebar | terminal | editor | session bar
    codeEditor.isHidden = true
    let hStack = NSStackView(views: [sidebar, terminalPane, codeEditor, sessionBar])
    hStack.orientation = .horizontal
    hStack.spacing = 1
    hStack.distribution = .fill
    hStack.translatesAutoresizingMaskIntoConstraints = false

    // Vertical: hStack on top, status bar on bottom
    let vStack = NSStackView(views: [hStack, statusBar])
    vStack.orientation = .vertical
    vStack.spacing = 0
    vStack.translatesAutoresizingMaskIntoConstraints = false

    contentView.addSubview(vStack)

    // Terminal find bar, floating in the window's top-right corner. Added
    // before the dashboard and diff overlays so those still cover it.
    contentView.addSubview(terminalSearch)

    // Dashboard overlay (on top of everything)
    dashboard.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(dashboard)

    // Per-file diff overlay, layered above the dashboard so a clicked file's
    // diff always lands on top.
    diffOverlay.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(diffOverlay)

    NSLayoutConstraint.activate([
      vStack.topAnchor.constraint(equalTo: contentView.topAnchor),
      vStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      vStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      vStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      statusBar.heightAnchor.constraint(equalToConstant: 28),

      terminalSearch.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
      terminalSearch.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),

      // Dashboard fills the entire content area
      dashboard.topAnchor.constraint(equalTo: contentView.topAnchor),
      dashboard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      dashboard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      dashboard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      // Diff overlay fills the entire content area
      diffOverlay.topAnchor.constraint(equalTo: contentView.topAnchor),
      diffOverlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      diffOverlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      diffOverlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])

    // Sidebar width is user-resizable (persisted). Editor and session bar stay
    // fixed. Terminal fills the rest.
    let savedWidth = UserDefaults.standard.object(forKey: sidebarWidthKey) as? Double
    let initialWidth =
      savedWidth.map { CGFloat($0) }
      .map { min(max($0, sidebarMinWidth), sidebarMaxWidth) } ?? 220
    let widthConstraint = sidebar.widthAnchor.constraint(equalToConstant: initialWidth)
    sidebarWidthConstraint = widthConstraint
    NSLayoutConstraint.activate([
      widthConstraint,
      codeEditor.widthAnchor.constraint(equalToConstant: 400),
      sessionBar.widthAnchor.constraint(equalToConstant: 300),
    ])

    // Drag handle on the sidebar's right edge — overlays the border so the
    // user can grab a few pixels either side of the divider to resize.
    let handle = DFSidebarResizeHandle { [weak self] delta in
      self?.adjustSidebarWidth(by: delta)
    }
    handle.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(handle)
    NSLayoutConstraint.activate([
      handle.topAnchor.constraint(equalTo: hStack.topAnchor),
      handle.bottomAnchor.constraint(equalTo: hStack.bottomAnchor),
      handle.centerXAnchor.constraint(equalTo: sidebar.trailingAnchor),
      handle.widthAnchor.constraint(equalToConstant: 6),
    ])

    // Listen for editor toggle
    NotificationCenter.default.addObserver(
      self, selector: #selector(handleToggleEditor),
      name: .toggleEditorPane, object: nil
    )

    // Listen for a CHANGES file click to show its diff overlay.
    NotificationCenter.default.addObserver(
      self, selector: #selector(handleShowFileDiff(_:)),
      name: .showFileDiff, object: nil
    )

    // Keep an open find bar pointed at the active session's terminal.
    NotificationCenter.default.addObserver(
      self, selector: #selector(retargetTerminalSearch),
      name: .activeSessionDidChange, object: nil
    )
    NotificationCenter.default.addObserver(
      self, selector: #selector(retargetTerminalSearch),
      name: .sessionListDidChange, object: nil
    )

    // A session only counts as seen while this window is key; tell the
    // session manager so it can keep the unread flags right.
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowKeyStatusChanged),
      name: NSWindow.didBecomeKeyNotification, object: window
    )
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowKeyStatusChanged),
      name: NSWindow.didResignKeyNotification, object: window
    )
    windowKeyStatusChanged()
  }

  @objc private func windowKeyStatusChanged() {
    SessionManager.shared.setMainWindowKey(window?.isKeyWindow ?? false)
  }

  // MARK: - Terminal search

  @objc private func retargetTerminalSearch() {
    terminalSearch.target = SessionManager.shared.activeSession?.terminalView
  }

  /// Route a find request to whichever search owns the focus: the quick
  /// terminal's bar when that window is key, the code editor's own search
  /// when the editor has focus, otherwise the main terminal's bar.
  func performFind(_ action: DFTerminalSearchBar.Action) {
    if DFQuickTerminal.shared.isFocused {
      DFQuickTerminal.shared.performFind(action)
      return
    }
    guard let win = window, win.isKeyWindow else { return }
    if !codeEditor.isHidden, let responder = win.firstResponder as? NSView,
      responder.isDescendant(of: codeEditor)
    {
      // The editor keeps its own Cmd+F; it has no next/previous shortcuts.
      if action == .open { codeEditor.toggleSearch() }
      return
    }
    // Full-window overlays cover the bar; don't open it (or steal focus)
    // underneath them.
    guard dashboard.isHidden, diffOverlay.isHidden else { return }
    findInTerminal(action)
  }

  /// Apply a find request to the main terminal's bar, pointed at the active
  /// session. Skips the focus routing above — used once that has resolved,
  /// and by QABridge, which drives the bar without a key window.
  func findInTerminal(_ action: DFTerminalSearchBar.Action) {
    retargetTerminalSearch()
    terminalSearch.perform(action)
  }

  @objc private func handleShowFileDiff(_ notification: Notification) {
    guard
      let info = notification.userInfo,
      let files = info["files"] as? [DFDiffOverlay.DiffFileRef],
      let index = info["index"] as? Int
    else { return }
    diffOverlay.show(files: files, index: index)
  }

  // MARK: - NSSplitViewDelegate

  // No NSSplitView delegate needed — using NSStackView with fixed widths

  // MARK: - Editor Toggle

  @objc private func handleToggleEditor(_ notification: Notification) {
    // If "show" key is true, only show (don't toggle off)
    if let show = notification.userInfo?["show"] as? Bool, show {
      showEditor()
    } else {
      toggleEditor()
    }
  }

  func toggleEditor() {
    editorVisible = !editorVisible
    codeEditor.isHidden = !editorVisible
  }

  func showEditor() {
    if !editorVisible { toggleEditor() }
  }

  // MARK: - Sidebar Toggle

  /// Inset applied to the terminal pane's tab bar when the sidebar is
  /// collapsed, so the first tab clears the macOS traffic-light buttons
  /// (the window uses `.fullSizeContentView`). The terminal *content* still
  /// fills the full pane width — only the tab bar is shifted.
  private let tabBarTrafficLightInset: CGFloat = 78
  private let tabBarDefaultInset: CGFloat = 4

  func toggleSidebar() {
    sidebar.isHidden = !sidebar.isHidden
    terminalPane.setLeadingTabInset(
      sidebar.isHidden ? tabBarTrafficLightInset : tabBarDefaultInset)
  }

  private func setupShortcuts() {
    let shortcuts = ShortcutManager.shared

    shortcuts.onNewSession = { [weak self] in
      let count = SessionManager.shared.sessions.count + 1
      self?.terminalPane.createNewSession(name: "session-\(count)")
    }

    shortcuts.onCloseSession = {
      let idx = SessionManager.shared.activeSessionIndex
      if idx >= 0 {
        SessionManager.shared.closeSession(at: idx)
      }
    }

    shortcuts.onSwitchSession = { index in
      SessionManager.shared.switchTo(index: index)
    }

    shortcuts.onSwitchAdjacentSession = { offset in
      SessionManager.shared.switchToAdjacent(offset: offset)
    }

    shortcuts.onToggleDashboard = { [weak self] in
      self?.dashboard.toggle()
    }

    shortcuts.onNewSessionWithWorktree = { [weak self] in
      self?.promptNewWorktreeSession()
    }

    shortcuts.onToggleSidebar = { [weak self] in
      self?.toggleSidebar()
    }

    shortcuts.onToggleEditor = { [weak self] in
      self?.toggleEditor()
    }

    shortcuts.onToggleQuickTerminal = {
      DFQuickTerminal.shared.toggle()
    }

    shortcuts.onQuickTerminalNewTab = {
      DFQuickTerminal.shared.addTab()
    }

    shortcuts.onQuickTerminalSplitVertical = {
      DFQuickTerminal.shared.splitFocusedPane(.vertical)
    }

    shortcuts.onQuickTerminalSplitHorizontal = {
      DFQuickTerminal.shared.splitFocusedPane(.horizontal)
    }

    shortcuts.onQuickTerminalCloseFocusedPane = {
      DFQuickTerminal.shared.closeFocusedPane()
    }

    shortcuts.onQuickTerminalCloseTab = {
      DFQuickTerminal.shared.closeActiveTab()
    }

    shortcuts.onQuickTerminalJumpTo = { index in
      DFQuickTerminal.shared.jumpTo(index: index)
    }

    shortcuts.onFind = { [weak self] action in
      self?.performFind(action)
    }

    shortcuts.install()
  }

  private func promptNewWorktreeSession() {
    guard let win = window else { return }
    NewWorktreeDialog.present(
      on: win, title: "New Session with Worktree",
      message: "Create a worktree for the new session."
    ) { result in
      switch result {
      case .newBranch(let name, let ticket):
        guard
          let path = NewWorktreeDialog.createWorktreeReportingErrors(
            repoRoot: nil, name: name)
        else { return }
        self.terminalPane.createNewSession(
          name: name, worktreePath: path,
          initialPrompt: ticket.map(TicketLink.kickoffPrompt))
      case .existingBranch(let branch):
        // Session with no kickoff prompt — the worktree is set up but no
        // work starts until the user says so.
        guard
          let path = NewWorktreeDialog.checkoutWorktreeReportingErrors(
            repoRoot: nil, branch: branch)
        else { return }
        self.terminalPane.createNewSession(name: branch, worktreePath: path)
        self.sidebar.refreshWorktrees()
      }
    }
  }

  // MARK: - Open Project

  /// Launch-time project selection: reopen the last workspace so quitting
  /// and relaunching needs no manual re-setup. Falls back to the most
  /// recently used project, and only prompts when nothing has ever been
  /// opened. QA runs never prompt: the QA script opens its own throwaway
  /// project through the bridge, must never land in the user's real one,
  /// and the open panel would otherwise flash on the user's screen at
  /// every QA launch.
  func openInitialProject() {
    if QABridge.isQAMode {
      return
    }
    let fm = FileManager.default
    if let last = SessionPersistence.shared.lastProjectDir, fm.fileExists(atPath: last) {
      openProject(at: last, restoreWithoutAsking: true)
      return
    }
    if let recent = ProjectManager.shared.projects.first?.path, fm.fileExists(atPath: recent) {
      openProject(at: recent)
      return
    }
    promptOpenProject()
  }

  func promptOpenProject() {
    let panel = NSOpenPanel()
    panel.title = "Open Project"
    panel.message = "Choose a project directory to open"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false

    guard let win = window else { return }
    panel.beginSheetModal(for: win) { [weak self] response in
      guard response == .OK, let url = panel.url else {
        // User cancelled — if no projects open yet, use home as fallback
        if ProjectManager.shared.projects.isEmpty {
          self?.openProject(at: NSHomeDirectory())
        }
        return
      }
      self?.openProject(at: url.path)
    }
  }

  /// Open a project directory. With `restoreWithoutAsking` (the launch
  /// path), saved sessions come back silently — the whole point of
  /// persistence is that relaunching needs no clicks. A manual mid-session
  /// open keeps the restore-or-fresh prompt.
  func openProject(at path: String, restoreWithoutAsking: Bool = false) {
    // Re-opening the project that's already open must skip the restore/
    // create flow below: autosave keeps sessions.json present for the open
    // project, so falling through would re-offer the Restore prompt and
    // duplicate every live session (each resuming a conversation another
    // tab is still attached to).
    let alreadyOpen =
      SessionManager.shared.projectDir == path && !SessionManager.shared.sessions.isEmpty

    // Set the project directory
    SessionManager.shared.projectDir = path
    FileManager.default.changeCurrentDirectoryPath(path)

    // Add to persistent project list
    ProjectManager.shared.addProject(path: path)

    // Detect git repo for worktree support
    WorktreeManager.shared.detectRepoRoot(from: path)

    // Update window title
    let dirName = (path as NSString).lastPathComponent
    window?.title = "DraftFrame — \(dirName)"

    if alreadyOpen { return }

    // Check for saved sessions to restore. QA runs skip the prompt and
    // always start fresh, without clearing the user's saved sessions.
    if QABridge.isQAMode {
      DispatchQueue.main.async { [weak self] in
        self?.terminalPane.createNewSession(name: dirName, worktreePath: path)
      }
      return
    }
    var shouldRestore = false
    if SessionPersistence.shared.hasSavedSessions(for: path) {
      if restoreWithoutAsking {
        shouldRestore = true
      } else {
        let alert = NSAlert()
        alert.messageText = "Restore previous sessions?"
        alert.informativeText =
          "Saved sessions were found for this project. Would you like to restore them?"
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Start Fresh")
        shouldRestore = alert.runModal() == .alertFirstButtonReturn
      }
    }

    // Create sessions AFTER modal returns so the run loop is free
    DispatchQueue.main.async { [weak self] in
      if shouldRestore {
        // Every saved entry can be stale (worktrees removed, transcripts
        // gone); if nothing comes back, fall through to a fresh session so
        // the project never opens empty.
        if !SessionPersistence.shared.restoreSessions(for: path) {
          self?.terminalPane.createNewSession(name: dirName, worktreePath: path)
        }
      } else {
        SessionPersistence.shared.clearSavedSessions()
        self?.terminalPane.createNewSession(name: dirName, worktreePath: path)
      }
      // Safe to begin autosaving now that the saved state has been consumed.
      SessionPersistence.shared.startAutoSave()
    }
  }

  // MARK: - Sidebar Resizing

  /// Called by the resize handle on every drag delta. Clamps to the allowed
  /// range and persists the final width.
  fileprivate func adjustSidebarWidth(by delta: CGFloat) {
    guard let c = sidebarWidthConstraint else { return }
    let newWidth = min(max(c.constant + delta, sidebarMinWidth), sidebarMaxWidth)
    c.constant = newWidth
    UserDefaults.standard.set(Double(newWidth), forKey: sidebarWidthKey)
  }
}

// MARK: - Sidebar Resize Handle

/// Thin draggable strip sitting over the sidebar's right edge. Reports drag
/// deltas (positive = widen sidebar) to a callback and shows a
/// horizontal-resize cursor on hover.
private final class DFSidebarResizeHandle: NSView {
  private let onDrag: (CGFloat) -> Void
  private var lastX: CGFloat = 0

  init(onDrag: @escaping (CGFloat) -> Void) {
    self.onDrag = onDrag
    super.init(frame: .zero)
    // Transparent — we only want hit-testing and cursor behavior.
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .resizeLeftRight)
  }

  override func mouseDown(with event: NSEvent) {
    lastX = event.locationInWindow.x
  }

  override func mouseDragged(with event: NSEvent) {
    let x = event.locationInWindow.x
    let delta = x - lastX
    lastX = x
    if delta != 0 { onDrag(delta) }
  }
}
