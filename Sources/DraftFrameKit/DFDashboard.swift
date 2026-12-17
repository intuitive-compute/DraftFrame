import AppKit

/// Dashboard overlay showing all sessions as a grid of cards.
/// Toggled with Cmd+D.
final class DFDashboard: NSView {

  private let scrollView = NSScrollView()
  private let gridContainer = NSView()
  private var cardViews: [DashboardCard] = []
  private let graphCanvas = DFGraphCanvas()
  /// Picks which session the Graph mode shows. Follows the active session
  /// until the user chooses one explicitly.
  private let graphSessionPicker = NSPopUpButton(frame: .zero, pullsDown: false)
  private var pinnedGraphSessionID: UUID?
  private let modeSelector = NSSegmentedControl(
    labels: ["Grid", "Summary", "Graph", "Board"], trackingMode: .selectOne, target: nil,
    action: nil)

  enum Mode: Int {
    case grid = 0
    case summary = 1
    /// Live graph of projects, sessions, PRs, and watchdogs.
    /// See docs/graph-engineering.md.
    case graph = 2
    /// One column per status bucket (see `SessionBucket`).
    case board = 3

    /// Name used by the QA bridge.
    var name: String {
      switch self {
      case .grid: return "grid"
      case .summary: return "summary"
      case .graph: return "graph"
      case .board: return "board"
      }
    }
  }
  private let subtitle = NSTextField(labelWithString: "")
  private static let defaultSubtitle = "All sessions at a glance. Press Cmd+D to close."
  /// The open session detail panel, if any.
  private var detailPopover: NSPopover?
  private(set) var mode: Mode = .board

  /// Switch modes programmatically (QA bridge, tests). Refreshes if visible.
  func setMode(_ newMode: Mode) {
    mode = newMode
    boardNeedsScrollToTop = true
    modeSelector.selectedSegment = newMode.rawValue
    if !isHidden { refresh() } else { needsRefresh = true }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.backgroundColor = Theme.bg.cgColor
    isHidden = true
    setupUI()

    // The dashboard renders list, state, and usage, so it subscribes to all
    // three — but its handler is already a no-op while hidden.
    for name: Notification.Name in [
      .sessionListDidChange, .sessionStateDidChange, .sessionUsageDidChange,
      .prStatusDidChange, .activeSessionDidChange, .sessionGraphDidChange,
      .sessionActivityDidChange, .sessionGroupModeDidChange, .sessionUnreadDidChange,
    ] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(sessionsChanged),
        name: name, object: nil
      )
    }

    // The board shows how long each session has been in its state, which
    // moves on without any session event.
    let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.isHidden, self.mode == .board else { return }
        self.refresh()
      }
    }
    timer.tolerance = 5
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  func toggle() {
    isHidden = !isHidden
    if !isHidden {
      boardNeedsScrollToTop = true
      needsRefresh = true
      needsLayout = true
      layoutSubtreeIfNeeded()
      refresh()
      needsRefresh = false
    }
  }

  @objc private func sessionsChanged() {
    needsRefresh = true
    if !isHidden {
      refresh()
      needsRefresh = false
    }
  }

  private func setupUI() {
    // Title
    let title = NSTextField(labelWithString: "DASHBOARD")
    title.font = Theme.mono(14, weight: .bold)
    title.textColor = Theme.text1
    title.translatesAutoresizingMaskIntoConstraints = false
    addSubview(title)

    subtitle.stringValue = Self.defaultSubtitle
    subtitle.font = Theme.mono(11)
    subtitle.textColor = Theme.text3
    subtitle.translatesAutoresizingMaskIntoConstraints = false
    addSubview(subtitle)

    // Mode selector; the board is the default view
    modeSelector.selectedSegment = Mode.board.rawValue
    modeSelector.target = self
    modeSelector.action = #selector(modeChanged)
    modeSelector.translatesAutoresizingMaskIntoConstraints = false
    addSubview(modeSelector)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.hasVerticalScroller = true
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    addSubview(scrollView)

    scrollView.documentView = gridContainer

    graphCanvas.onSelectNode = { [weak self] node in
      self?.graphNodeClicked(node)
    }

    graphSessionPicker.font = Theme.mono(11)
    graphSessionPicker.isHidden = true
    graphSessionPicker.target = self
    graphSessionPicker.action = #selector(graphSessionPicked)
    graphSessionPicker.translatesAutoresizingMaskIntoConstraints = false
    addSubview(graphSessionPicker)
    NSLayoutConstraint.activate([
      graphSessionPicker.centerYAnchor.constraint(equalTo: modeSelector.centerYAnchor),
      graphSessionPicker.trailingAnchor.constraint(
        equalTo: modeSelector.leadingAnchor, constant: -12),
      graphSessionPicker.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
    ])

    NSLayoutConstraint.activate([
      title.topAnchor.constraint(equalTo: topAnchor, constant: 40),
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),

      subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
      subtitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),

      modeSelector.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      modeSelector.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),

      scrollView.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 20),
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -30),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -30),
    ])
  }

  @objc private func modeChanged(_ sender: NSSegmentedControl) {
    mode = Mode(rawValue: sender.selectedSegment) ?? .board
    boardNeedsScrollToTop = true
    refresh()
  }

  private func refresh() {
    // Remove all subviews from grid (cards + any empty-state labels)
    for sub in gridContainer.subviews { sub.removeFromSuperview() }
    cardViews.removeAll()

    graphSessionPicker.isHidden = mode != .graph
    let counts = SessionManager.shared.bucketCountSummary
    subtitle.stringValue = mode == .board && !counts.isEmpty ? counts : Self.defaultSubtitle
    if mode == .graph {
      if scrollView.documentView !== graphCanvas {
        scrollView.documentView = graphCanvas
        scrollView.hasHorizontalScroller = true
      }
      let visible = CGSize(
        width: max(scrollView.bounds.width, bounds.width - 60),
        height: max(scrollView.bounds.height, bounds.height - 100))
      let session = graphSession()
      rebuildGraphSessionPicker(selected: session)
      if let session {
        SessionGraphSource.shared.refresh(session: session)
        graphCanvas.update(model: GraphModelBuilder.liveModel(for: session), minimumSize: visible)
      } else {
        graphCanvas.update(model: GraphModel(), minimumSize: visible)
      }
      return
    }
    if scrollView.documentView !== gridContainer {
      scrollView.documentView = gridContainer
      scrollView.hasHorizontalScroller = false
    }

    if mode != .board { scrollView.hasHorizontalScroller = false }

    let sessions = SessionManager.shared.sessions
    if sessions.isEmpty {
      let empty = NSTextField(labelWithString: "No active sessions. Press Cmd+T to create one.")
      empty.font = Theme.mono(12)
      empty.textColor = Theme.text3
      empty.translatesAutoresizingMaskIntoConstraints = false
      gridContainer.addSubview(empty)
      NSLayoutConstraint.activate([
        empty.centerXAnchor.constraint(equalTo: gridContainer.centerXAnchor),
        empty.topAnchor.constraint(equalTo: gridContainer.topAnchor, constant: 40),
      ])
      return
    }

    switch mode {
    case .grid: layoutGrid(sessions: sessions)
    case .summary: layoutSummary(sessions: sessions)
    case .graph: break  // handled above
    case .board: layoutBoard()
    }
  }

  // MARK: - Board mode

  /// One column per status bucket, each a header with a count over its
  /// sessions' cards. A collapsed bucket (Done, by default) keeps its header
  /// and gives its width to the others.
  private func layoutBoard() {
    let manager = SessionManager.shared
    let spacing: CGFloat = 14
    let collapsedWidth: CGFloat = 130
    let containerWidth = max(scrollView.bounds.width, bounds.width - 60)
    let buckets = SessionBucket.allCases
    let collapsed = buckets.filter { manager.collapsedBuckets.contains($0) }
    let openCount = CGFloat(buckets.count - collapsed.count)
    let free =
      containerWidth - 36 - CGFloat(collapsed.count) * collapsedWidth
      - spacing * CGFloat(buckets.count - 1)
    let columnWidth = openCount > 0 ? min(420, max(230, free / openCount)) : collapsedWidth

    // Where the view sits now, measured from the top-left, so a rebuild
    // (cards change height all the time) keeps showing the same cards. The
    // container is not flipped, so its own origin is the bottom edge.
    let oldVisible = scrollView.contentView.bounds
    let topOffset = max(0, gridContainer.frame.height - oldVisible.maxY)
    let leftOffset = max(0, oldVisible.minX)

    var x: CGFloat = 10
    var tallest: CGFloat = 0
    for bucket in buckets {
      let members = manager.sessions(in: bucket)
      let isCollapsed = collapsed.contains(bucket)
      let width = isCollapsed ? collapsedWidth : columnWidth

      let column = NSStackView()
      column.orientation = .vertical
      column.alignment = .leading
      column.spacing = 8
      let header = BucketHeaderView(
        bucket: bucket, count: members.count, isCollapsed: isCollapsed)
      header.widthAnchor.constraint(equalToConstant: width).isActive = true
      column.addArrangedSubview(header)
      if !isCollapsed {
        if members.isEmpty {
          let empty = NSTextField(labelWithString: "Nothing here")
          empty.font = Theme.mono(10)
          empty.textColor = Theme.text3
          column.addArrangedSubview(empty)
        }
        for session in members {
          let card = BoardCard(session: session, width: width, dashboard: self)
          column.addArrangedSubview(card)
        }
      }
      // The container is frame-based (it sizes the scroll area), so each
      // column is measured and placed by hand, top-aligned.
      let size = column.fittingSize
      column.frame = NSRect(x: x, y: 0, width: width, height: size.height)
      gridContainer.addSubview(column)
      tallest = max(tallest, size.height)
      x += width + spacing
    }

    // Exactly the visible height when everything fits, so the column
    // headers sit at the top edge instead of scrolled out above it.
    let clipHeight = scrollView.contentView.bounds.height
    let visibleHeight = clipHeight > 0 ? clipHeight : bounds.height - 125
    let height = max(tallest + 20, visibleHeight)
    // Columns never shrink below their minimum, so a narrow window scrolls
    // sideways rather than cutting the last columns off.
    let columnsWidth = x - spacing + 26
    let width = max(containerWidth, columnsWidth)
    scrollView.hasHorizontalScroller = columnsWidth > containerWidth
    gridContainer.frame = NSRect(x: 0, y: 0, width: width, height: height)
    for column in gridContainer.subviews {
      column.frame.origin.y = height - 10 - column.frame.height
    }
    // A fresh board starts at the top-left; a rebuilt one stays put.
    let fresh = boardNeedsScrollToTop
    boardNeedsScrollToTop = false
    let top = fresh ? 0 : min(topOffset, max(0, height - visibleHeight))
    let left = fresh ? 0 : min(leftOffset, max(0, width - containerWidth))
    gridContainer.scroll(NSPoint(x: left, y: max(0, height - visibleHeight - top)))
  }

  /// Set when the board is switched to or reopened, so it starts at the top.
  private var boardNeedsScrollToTop = true

  /// Open the detail panel for a board card. Anchored to the dashboard
  /// rather than the card, since cards are rebuilt underneath it.
  func presentDetail(for session: Session, from card: NSView) {
    detailPopover?.close()
    let sessionID = session.id
    detailPopover = SessionDetailController.present(
      for: session, relativeTo: card.convert(card.bounds, to: self), of: self,
      preferredEdge: .maxX
    ) { [weak self] in
      self?.openTerminal(for: sessionID)
    }
  }

  /// Switch to a session's terminal and get the dashboard out of the way.
  func openTerminal(for sessionID: UUID) {
    guard let idx = SessionManager.shared.sessions.firstIndex(where: { $0.id == sessionID })
    else { return }
    detailPopover?.close()
    detailPopover = nil
    SessionManager.shared.switchTo(index: idx)
    if !isHidden { toggle() }
  }

  /// Open the detail panel for a session's board card (QA bridge).
  func presentBoardDetail(for sessionID: UUID) -> Bool {
    for column in gridContainer.subviews {
      for case let card as BoardCard in column.subviews where card.sessionID == sessionID {
        presentDetail(for: card.session, from: card)
        return true
      }
    }
    return false
  }

  private func layoutGrid(sessions: [Session]) {
    let cardWidth: CGFloat = 360
    let cardHeight: CGFloat = 230
    let spacing: CGFloat = 16
    // Use the scroll view's visible width; fall back to our own bounds minus padding.
    let containerWidth = max(scrollView.bounds.width, bounds.width - 60)
    let cols = max(1, Int((containerWidth + spacing) / (cardWidth + spacing)))

    for (i, session) in sessions.enumerated() {
      let card = DashboardCard(session: session)
      card.translatesAutoresizingMaskIntoConstraints = false
      gridContainer.addSubview(card)
      cardViews.append(card)

      let row = i / cols
      let col = i % cols

      NSLayoutConstraint.activate([
        card.widthAnchor.constraint(equalToConstant: cardWidth),
        card.heightAnchor.constraint(equalToConstant: cardHeight),
        card.leadingAnchor.constraint(
          equalTo: gridContainer.leadingAnchor,
          constant: CGFloat(col) * (cardWidth + spacing) + 10),
        card.topAnchor.constraint(
          equalTo: gridContainer.topAnchor,
          constant: CGFloat(row) * (cardHeight + spacing) + 10),
      ])
    }

    // Set grid container size for scrolling
    let rows = (sessions.count + cols - 1) / cols
    let totalHeight = CGFloat(rows) * (cardHeight + spacing) + 20
    let visibleHeight = max(scrollView.bounds.height, bounds.height - 100)
    gridContainer.frame = NSRect(
      x: 0, y: 0,
      width: containerWidth,
      height: max(totalHeight, visibleHeight))
  }

  private func layoutSummary(sessions: [Session]) {
    let spacing: CGFloat = 12
    let cardHeight: CGFloat = 140
    let containerWidth = max(scrollView.bounds.width, bounds.width - 60)
    let cardWidth = containerWidth - 20

    for (i, session) in sessions.enumerated() {
      let card = SummaryCard(session: session)
      card.translatesAutoresizingMaskIntoConstraints = false
      gridContainer.addSubview(card)

      NSLayoutConstraint.activate([
        card.widthAnchor.constraint(equalToConstant: cardWidth),
        card.heightAnchor.constraint(equalToConstant: cardHeight),
        card.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor, constant: 10),
        card.topAnchor.constraint(
          equalTo: gridContainer.topAnchor,
          constant: CGFloat(i) * (cardHeight + spacing) + 10),
      ])
    }

    let totalHeight = CGFloat(sessions.count) * (cardHeight + spacing) + 20
    let visibleHeight = max(scrollView.bounds.height, bounds.height - 100)
    gridContainer.frame = NSRect(
      x: 0, y: 0,
      width: containerWidth,
      height: max(totalHeight, visibleHeight))
  }

  // MARK: - Graph mode

  /// The session the graph shows: the pinned one if it still exists,
  /// otherwise the active session.
  private func graphSession() -> Session? {
    let sessions = SessionManager.shared.sessions
    if let pinned = pinnedGraphSessionID, let s = sessions.first(where: { $0.id == pinned }) {
      return s
    }
    pinnedGraphSessionID = nil
    return SessionManager.shared.activeSession
  }

  private func rebuildGraphSessionPicker(selected: Session?) {
    let sessions = SessionManager.shared.sessions
    graphSessionPicker.removeAllItems()
    for session in sessions {
      let item = NSMenuItem(title: session.displayName, action: nil, keyEquivalent: "")
      item.representedObject = session.id
      graphSessionPicker.menu?.addItem(item)
    }
    graphSessionPicker.isEnabled = !sessions.isEmpty
    if let selected, let idx = sessions.firstIndex(where: { $0.id == selected.id }) {
      graphSessionPicker.selectItem(at: idx)
    }
  }

  @objc private func graphSessionPicked(_ sender: NSPopUpButton) {
    pinnedGraphSessionID = sender.selectedItem?.representedObject as? UUID
    refresh()
  }

  /// Show the graph for a specific session (QA bridge, future sidebar hook).
  func showGraph(for sessionID: UUID) {
    pinnedGraphSessionID = sessionID
    setMode(.graph)
    if isHidden { toggle() }
  }

  private func graphNodeClicked(_ node: GraphNode) {
    if let sessionID = node.sessionID,
      let idx = SessionManager.shared.sessions.firstIndex(where: { $0.id == sessionID })
    {
      SessionManager.shared.switchTo(index: idx)
      toggle()
      return
    }
    if let path = node.filePath,
      let wc = (NSApp.delegate as? DFAppDelegate)?.windowController
    {
      wc.showEditor()
      wc.codeEditor.openFile(at: path)
    }
  }

  /// Tracks whether a refresh is actually needed — prevents redundant full
  /// rebuilds on every layout pass (which fires during window drag/resize).
  private var needsRefresh = false

  override func layout() {
    super.layout()
    if !isHidden && needsRefresh {
      needsRefresh = false
      refresh()
    }
  }
}

// MARK: - Dashboard Card

final class DashboardCard: NSView {
  private let session: Session

  init(session: Session) {
    self.session = session
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = Theme.surface2.cgColor
    layer?.cornerRadius = 10
    layer?.borderColor = Theme.surface3.cgColor
    layer?.borderWidth = 1
    buildUI()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func buildUI() {
    // Avatar
    let avatar = GenerativeAvatar(seed: session.avatarSeed)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    addSubview(avatar)

    // Name — truncate so it doesn't collide with cost/tokens. NSTextField
    // labels need maximumNumberOfLines=1 plus lowered compression
    // resistance for the trailing <= cost constraint to actually pinch
    // the field instead of letting it wrap or push past.
    let nameLabel = NSTextField(labelWithString: session.displayName)
    nameLabel.font = Theme.mono(14, weight: .bold)
    nameLabel.textColor = Theme.text1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.maximumNumberOfLines = 1
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(nameLabel)

    // Status
    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = session.state.color.cgColor
    dot.layer?.cornerRadius = 4
    dot.translatesAutoresizingMaskIntoConstraints = false
    addSubview(dot)

    let statusLabel = NSTextField(labelWithString: session.state.label)
    statusLabel.font = Theme.mono(11, weight: .medium)
    statusLabel.textColor = session.state.color
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(statusLabel)

    // Branch — show the actual branch name. For main/master sessions the
    // top label already shows the project repo name, so this stays
    // informative instead of duplicating it.
    let branchLabel = NSTextField(labelWithString: session.name)
    branchLabel.font = Theme.mono(10)
    branchLabel.textColor = Theme.text2
    branchLabel.lineBreakMode = .byTruncatingTail
    branchLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(branchLabel)

    // Model
    let modelLabel = NSTextField(labelWithString: "Model: \(session.model)")
    modelLabel.font = Theme.mono(10)
    modelLabel.textColor = Theme.text2
    modelLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(modelLabel)

    // Cost & Tokens. Shown figure is the current run (matches /usage); the
    // tooltip surfaces this tab's lifetime spend across all runs.
    let costLabel = NSTextField(labelWithString: String(format: "Cost: $%.2f", session.cost))
    costLabel.font = Theme.mono(11)
    costLabel.textColor = Theme.text1
    costLabel.toolTip = String(
      format: "This run: $%.2f (matches /usage)\nThis tab, all runs: $%.2f",
      session.cost, session.lifetimeCost)
    costLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(costLabel)

    let tokenStr = formatTokens(session.tokensIn)
    let tokensLabel = NSTextField(labelWithString: "Tokens: \(tokenStr)")
    tokensLabel.font = Theme.mono(10)
    tokensLabel.textColor = Theme.text2
    tokensLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(tokensLabel)

    // Action buttons
    let terminateBtn = makeButton(title: "Terminate", color: Theme.red)
    terminateBtn.target = self
    terminateBtn.action = #selector(terminateSession(_:))
    addSubview(terminateBtn)

    let restartBtn = makeButton(title: "Restart", color: Theme.accent)
    restartBtn.target = self
    restartBtn.action = #selector(restartSession(_:))
    addSubview(restartBtn)

    // PR / CI section — only shown for sessions with a worktree.
    let prHeader = NSTextField(labelWithAttributedString: prSectionHeaderAttributed())
    prHeader.lineBreakMode = .byTruncatingTail
    if let description = PRMonitor.shared.status(for: session.id)?.statusDescription {
      prHeader.toolTip = description
      prHeader.setAccessibilityLabel(description)
    }
    prHeader.translatesAutoresizingMaskIntoConstraints = false
    addSubview(prHeader)

    let autoFixBox = makeToggle(title: "Auto-fix", action: #selector(toggleAutoFix(_:)))
    let autoMergeBox = makeToggle(title: "Auto-merge", action: #selector(toggleAutoMerge(_:)))
    let autoArchiveBox = makeToggle(title: "Auto-archive", action: #selector(toggleAutoArchive(_:)))

    let effectivePath = PRMonitor.effectivePath(for: session)
    let config = PRMonitor.shared.config(for: effectivePath)
    autoFixBox.state = config.autoFix ? .on : .off
    autoMergeBox.state = config.autoMerge ? .on : .off
    autoArchiveBox.state = config.autoArchive ? .on : .off

    // Only enable toggles when we have a directory to key config by.
    let canConfigure = effectivePath != nil
    autoFixBox.isEnabled = canConfigure
    autoMergeBox.isEnabled = canConfigure
    autoArchiveBox.isEnabled = canConfigure

    addSubview(autoFixBox)
    addSubview(autoMergeBox)
    addSubview(autoArchiveBox)

    NSLayoutConstraint.activate([
      // Avatar
      avatar.topAnchor.constraint(equalTo: topAnchor, constant: 24),
      avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      avatar.widthAnchor.constraint(equalToConstant: 52),
      avatar.heightAnchor.constraint(equalToConstant: 52),

      // Name + status centered vertically against avatar
      nameLabel.topAnchor.constraint(equalTo: avatar.topAnchor, constant: 2),
      nameLabel.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
      nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: costLabel.leadingAnchor, constant: -8),

      dot.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 4),
      dot.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
      dot.widthAnchor.constraint(equalToConstant: 8),
      dot.heightAnchor.constraint(equalToConstant: 8),

      statusLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
      statusLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),

      // Cost + tokens aligned to top-right
      costLabel.topAnchor.constraint(equalTo: avatar.topAnchor, constant: 2),
      costLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

      tokensLabel.topAnchor.constraint(equalTo: costLabel.bottomAnchor, constant: 3),
      tokensLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

      // Branch + model in middle section
      branchLabel.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 12),
      branchLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      branchLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

      modelLabel.topAnchor.constraint(equalTo: branchLabel.bottomAnchor, constant: 4),
      modelLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),

      // PR header + toggles between model row and action buttons
      prHeader.topAnchor.constraint(equalTo: modelLabel.bottomAnchor, constant: 12),
      prHeader.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      prHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

      autoFixBox.topAnchor.constraint(equalTo: prHeader.bottomAnchor, constant: 4),
      autoFixBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),

      autoMergeBox.centerYAnchor.constraint(equalTo: autoFixBox.centerYAnchor),
      autoMergeBox.leadingAnchor.constraint(equalTo: autoFixBox.trailingAnchor, constant: 4),

      autoArchiveBox.centerYAnchor.constraint(equalTo: autoFixBox.centerYAnchor),
      autoArchiveBox.leadingAnchor.constraint(equalTo: autoMergeBox.trailingAnchor, constant: 4),

      // Action buttons pinned to bottom-right
      terminateBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      terminateBtn.trailingAnchor.constraint(equalTo: restartBtn.leadingAnchor, constant: -8),
      terminateBtn.heightAnchor.constraint(equalToConstant: 24),
      terminateBtn.widthAnchor.constraint(equalToConstant: 80),

      restartBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      restartBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      restartBtn.heightAnchor.constraint(equalToConstant: 24),
      restartBtn.widthAnchor.constraint(equalToConstant: 70),
    ])
  }

  // MARK: - PR section helpers

  /// Fallback line when there is no PR to show.
  private func prSectionPlaceholder() -> String {
    guard PRMonitor.effectivePath(for: session) != nil else {
      return "No project dir — PR tracking unavailable"
    }
    return "No PR for this branch · auto actions save to config"
  }

  /// State icon and PR number, then the check icon with its passed count and
  /// the review icon, each in its own color. The words are in the tooltip.
  private func prSectionHeaderAttributed() -> NSAttributedString {
    let font = Theme.mono(10, weight: .medium)
    func plain(_ string: String, _ color: NSColor) -> NSAttributedString {
      NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
    }
    guard PRMonitor.effectivePath(for: session) != nil,
      let status = PRMonitor.shared.status(for: session.id)
    else { return plain(prSectionPlaceholder(), prHeaderColor()) }

    let iconSize: CGFloat = 12
    let text = NSMutableAttributedString()
    text.append(status.stateBadge.attributedIcon(size: iconSize, font: font))
    text.append(plain(" PR\(status.numberText)", status.displayColor))
    if let checks = status.checksBadge {
      text.append(plain("  ", Theme.text3))
      text.append(checks.attributedIcon(size: iconSize, font: font))
      text.append(plain(" \(status.passingCount)/\(status.checks.count)", checks.color))
    }
    if let review = status.review?.badge {
      text.append(plain("  ", Theme.text3))
      text.append(review.attributedIcon(size: iconSize, font: font))
    }
    return text
  }

  private func prHeaderColor() -> NSColor {
    guard PRMonitor.effectivePath(for: session) != nil else { return Theme.text2 }
    guard let status = PRMonitor.shared.status(for: session.id) else { return Theme.text2 }
    return status.displayColor
  }

  private func makeToggle(title: String, action: Selector) -> NSButton {
    let btn = NSButton(checkboxWithTitle: title, target: self, action: action)
    btn.translatesAutoresizingMaskIntoConstraints = false
    btn.font = Theme.mono(10)
    btn.contentTintColor = Theme.text1
    // Checkbox titles ignore contentTintColor; color them explicitly
    btn.attributedTitle = NSAttributedString(
      string: title,
      attributes: [.font: Theme.mono(10), .foregroundColor: Theme.text1])
    return btn
  }

  private func writeConfig(mutate: (inout PRMonitorConfig) -> Void) {
    guard let path = PRMonitor.effectivePath(for: session) else { return }
    var config = PRMonitor.shared.config(for: path)
    mutate(&config)
    PRMonitor.shared.setConfig(config, for: path)
    PRMonitor.shared.refreshNow(sessionID: session.id)
  }

  @objc private func toggleAutoFix(_ sender: NSButton) {
    writeConfig { $0.autoFix = (sender.state == .on) }
  }

  @objc private func toggleAutoMerge(_ sender: NSButton) {
    writeConfig { $0.autoMerge = (sender.state == .on) }
  }

  @objc private func toggleAutoArchive(_ sender: NSButton) {
    writeConfig { $0.autoArchive = (sender.state == .on) }
  }

  private func makeButton(title: String, color: NSColor) -> NSButton {
    let btn = NSButton(title: title, target: nil, action: nil)
    btn.translatesAutoresizingMaskIntoConstraints = false
    btn.isBordered = false
    btn.wantsLayer = true
    btn.layer?.backgroundColor = color.withAlphaComponent(0.15).cgColor
    btn.layer?.cornerRadius = 4
    btn.font = Theme.mono(10, weight: .medium)
    btn.contentTintColor = color
    return btn
  }

  @objc private func terminateSession(_ sender: NSButton) {
    flashButton(sender, color: Theme.red)
    // Slight delay so the user sees the flash before the card disappears
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      SessionManager.shared.closeSession(id: self.session.id)
    }
  }

  @objc private func restartSession(_ sender: NSButton) {
    flashButton(sender, color: Theme.accent)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      SessionManager.shared.restartSession(id: self.session.id)
    }
  }

  private func flashButton(_ button: NSButton, color: NSColor) {
    let original = button.layer?.backgroundColor
    button.layer?.backgroundColor = color.withAlphaComponent(0.5).cgColor
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      button.layer?.backgroundColor = original
    }
  }

  private func formatTokens(_ count: Int) -> String {
    if count >= 1000 {
      return String(format: "%.1fK", Double(count) / 1000.0)
    }
    return "\(count)"
  }
}

// MARK: - Summary Card

/// Row in the dashboard's Summary view: session header + preview of
/// Claude's most recent assistant response, sourced from the JSONL stream.
final class SummaryCard: NSView {
  private let session: Session

  init(session: Session) {
    self.session = session
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = Theme.surface2.cgColor
    layer?.cornerRadius = 10
    layer?.borderColor = Theme.surface3.cgColor
    layer?.borderWidth = 1
    buildUI()

    // Click the card to switch to that session in the terminal pane.
    let click = NSClickGestureRecognizer(target: self, action: #selector(cardClicked))
    addGestureRecognizer(click)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  @objc private func cardClicked() {
    if let idx = SessionManager.shared.sessions.firstIndex(where: { $0.id == session.id }) {
      SessionManager.shared.switchTo(index: idx)
    }
  }

  private func buildUI() {
    let avatar = GenerativeAvatar(seed: session.avatarSeed)
    avatar.translatesAutoresizingMaskIntoConstraints = false
    addSubview(avatar)

    let nameLabel = NSTextField(labelWithString: session.displayName)
    nameLabel.font = Theme.mono(13, weight: .bold)
    nameLabel.textColor = Theme.text1
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.maximumNumberOfLines = 1
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(nameLabel)

    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = session.state.color.cgColor
    dot.layer?.cornerRadius = 3.5
    dot.translatesAutoresizingMaskIntoConstraints = false
    addSubview(dot)

    let statusLabel = NSTextField(labelWithString: session.state.label)
    statusLabel.font = Theme.mono(10, weight: .medium)
    statusLabel.textColor = session.state.color
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(statusLabel)

    let timestamp = NSTextField(labelWithString: formatTimestamp())
    timestamp.font = Theme.mono(10)
    timestamp.textColor = Theme.text2
    timestamp.translatesAutoresizingMaskIntoConstraints = false
    addSubview(timestamp)

    // Message preview — wraps on words, caps at 4 lines. We leave
    // lineBreakMode at the default .byWordWrapping; setting it to a
    // truncating mode here would collapse the whole label to one line.
    let messageField = NSTextField(wrappingLabelWithString: previewText())
    messageField.font = Theme.mono(11)
    messageField.textColor = Theme.text2
    messageField.maximumNumberOfLines = 4
    messageField.translatesAutoresizingMaskIntoConstraints = false
    addSubview(messageField)

    NSLayoutConstraint.activate([
      avatar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      avatar.widthAnchor.constraint(equalToConstant: 40),
      avatar.heightAnchor.constraint(equalToConstant: 40),

      nameLabel.topAnchor.constraint(equalTo: avatar.topAnchor),
      nameLabel.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
      nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: timestamp.leadingAnchor, constant: -8),

      dot.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 5),
      dot.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
      dot.widthAnchor.constraint(equalToConstant: 7),
      dot.heightAnchor.constraint(equalToConstant: 7),

      statusLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
      statusLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),

      timestamp.topAnchor.constraint(equalTo: avatar.topAnchor),
      timestamp.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

      messageField.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 14),
      messageField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      messageField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      messageField.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),
    ])
  }

  private func previewText() -> String {
    if let text = session.usageWatcher?.latestAssistantText, !text.isEmpty {
      return text
    }
    return "No assistant response yet for this session."
  }

  private func formatTimestamp() -> String {
    guard let date = session.usageWatcher?.latestAssistantAt else { return "" }
    let interval = Date().timeIntervalSince(date)
    if interval < 60 { return "just now" }
    if interval < 3600 { return "\(Int(interval / 60))m ago" }
    if interval < 86400 { return "\(Int(interval / 3600))h ago" }
    return "\(Int(interval / 86400))d ago"
  }
}

// MARK: - Board Card

/// A session on the dashboard board: name, summary line, step progress, and
/// the muted secondary details. Click for the detail panel, double-click to
/// jump to the terminal.
final class BoardCard: NSView, NSGestureRecognizerDelegate {
  let session: Session
  private weak var dashboard: DFDashboard?
  var sessionID: UUID { session.id }
  private lazy var doubleClick = NSClickGestureRecognizer(
    target: self, action: #selector(doubleClicked))

  func gestureRecognizer(
    _ gestureRecognizer: NSGestureRecognizer,
    shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer
  ) -> Bool {
    otherGestureRecognizer === doubleClick
  }

  init(session: Session, width: CGFloat, dashboard: DFDashboard) {
    self.session = session
    self.dashboard = dashboard
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    layer?.backgroundColor = Theme.surface2.cgColor
    layer?.cornerRadius = 8
    let isActive = SessionManager.shared.activeSession === session
    layer?.borderWidth = 1
    layer?.borderColor = (isActive ? session.bucket.color : Theme.surface3).cgColor
    build(width: width)

    let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
    // Waits for the double-click to fail, so jumping to the terminal does
    // not flash the detail panel first.
    click.delegate = self
    addGestureRecognizer(click)
    doubleClick.numberOfClicksRequired = 2
    addGestureRecognizer(doubleClick)

    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(
      "\(session.displayName), \(SessionStatusText.plainSummary(for: session))")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func build(width: CGFloat) {
    let bucket = session.bucket
    let inner = width - 24

    let avatar = GenerativeAvatar(seed: session.avatarSeed)
    let name = NSTextField(labelWithString: session.displayName)
    name.font = Theme.mono(12, weight: session.isUnread ? .bold : .semibold)
    name.textColor = Theme.text1
    name.lineBreakMode = .byTruncatingTail
    name.maximumNumberOfLines = 1
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let elapsed = NSTextField(labelWithString: SessionStatusText.elapsed(for: session))
    elapsed.font = Theme.mono(9)
    elapsed.textColor = Theme.text3
    elapsed.setContentCompressionResistancePriority(.required, for: .horizontal)

    // The board has the room the bar lacks, so the summary runs to three lines.
    let summary = NSTextField(wrappingLabelWithString: "")
    summary.attributedStringValue = SessionStatusText.summaryLine(
      for: session, size: 11, truncates: false)
    summary.maximumNumberOfLines = 3
    summary.isSelectable = false
    summary.preferredMaxLayoutWidth = inner
    summary.toolTip = SessionStatusText.plainSummary(for: session)

    var metaParts: [String] = []
    if let pr = PRMonitor.shared.status(for: session.id) { metaParts.append("PR\(pr.numberText)") }
    let meta = SessionStatusText.metaLine(for: session)
    if !meta.isEmpty { metaParts.append(meta) }
    if let repo = session.repoName { metaParts.append(repo) }
    let metaLabel = NSTextField(labelWithString: metaParts.joined(separator: " · "))
    metaLabel.font = Theme.mono(9)
    metaLabel.textColor = Theme.text3
    metaLabel.lineBreakMode = .byTruncatingTail
    metaLabel.maximumNumberOfLines = 1
    metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    for v in [avatar, name, elapsed, summary, metaLabel] as [NSView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      addSubview(v)
    }
    var constraints = [
      widthAnchor.constraint(equalToConstant: width),
      avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      avatar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      avatar.widthAnchor.constraint(equalToConstant: 20),
      avatar.heightAnchor.constraint(equalToConstant: 20),
      name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 8),
      name.centerYAnchor.constraint(equalTo: avatar.centerYAnchor),
      name.trailingAnchor.constraint(lessThanOrEqualTo: elapsed.leadingAnchor, constant: -8),
      elapsed.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      elapsed.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
      summary.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 9),
      summary.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      summary.widthAnchor.constraint(equalToConstant: inner),
      metaLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
      metaLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
    ]
    let tasks = session.activity.tasks
    if tasks.isEmpty {
      constraints.append(metaLabel.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 9))
    } else {
      let bar = TaskProgressBar()
      bar.update(tasks: tasks, color: bucket == .done ? Theme.text2 : bucket.color)
      let count = NSTextField(labelWithString: tasks.countText)
      count.font = Theme.mono(9, weight: .medium)
      count.textColor = Theme.text2
      count.setContentCompressionResistancePriority(.required, for: .horizontal)
      count.setContentHuggingPriority(.required, for: .horizontal)
      for v in [bar, count] as [NSView] {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
      }
      constraints.append(contentsOf: [
        bar.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 10),
        bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        bar.heightAnchor.constraint(equalToConstant: 4),
        count.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 8),
        count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        count.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        metaLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 9),
      ])
    }
    NSLayoutConstraint.activate(constraints)
  }

  @objc private func clicked() {
    dashboard?.presentDetail(for: session, from: self)
  }

  @objc private func doubleClicked() {
    dashboard?.openTerminal(for: session.id)
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .pointingHand)
  }
}
