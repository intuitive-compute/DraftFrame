import AppKit

// Views shared by the session bar and the dashboard board for showing what a
// session is doing: the summary line, the step progress bar, the quiet bucket
// header, and the detail panel.

@MainActor
enum SessionStatusText {

  /// "Working · Fix the failing visual snapshots": the status word in its
  /// bucket color, the rest in the body color.
  /// `truncates` is for single-line labels: an attributed string carries
  /// its own paragraph style, so the label's line break mode alone would
  /// clip at a word with no ellipsis.
  static func summaryLine(for session: Session, size: CGFloat = 10, truncates: Bool = true)
    -> NSAttributedString
  {
    let bucket = session.bucket
    let word = SessionSummary.statusWord(
      bucket: bucket, state: session.state, need: session.activity.need)
    let line = NSMutableAttributedString(
      string: word,
      attributes: [
        .font: Theme.mono(size, weight: .semibold),
        .foregroundColor: bucket == .done ? Theme.text2 : bucket.color,
      ])
    if let detail = detail(for: session), !detail.isEmpty {
      line.append(
        NSAttributedString(
          string: " · " + detail,
          attributes: [.font: Theme.mono(size), .foregroundColor: Theme.text2]))
    }
    if truncates {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      line.addAttribute(
        .paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
    }
    return line
  }

  static func detail(for session: Session) -> String? {
    SessionSummary.detail(
      bucket: session.bucket, activity: session.activity,
      latestAssistantText: session.usageWatcher?.latestAssistantText)
  }

  static func elapsed(for session: Session) -> String {
    SessionSummary.elapsedText(bucket: session.bucket, since: session.bucketSince)
  }

  /// Plain-text summary for tooltips and accessibility.
  static func plainSummary(for session: Session) -> String {
    summaryLine(for: session).string
  }

  /// Secondary details in one muted line: model and context use.
  static func metaLine(for session: Session) -> String {
    var parts = [session.model]
    if session.contextTokens > 0 {
      parts.append(
        "\(TokenFormat.short(session.contextTokens)) / \(TokenFormat.short(session.maxContextTokens))"
      )
    }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

// MARK: - Step progress

/// One segment per step: completed in the bucket color, the step in progress
/// in a lighter shade of it, pending ones in the surface color.
final class TaskProgressBar: NSView {
  private var statuses: [TaskStatus] = []
  private var color: NSColor = Theme.green
  private var currentColor: NSColor?
  private var trackColor: NSColor = Theme.surface3

  override var isFlipped: Bool { true }

  /// `currentColor` paints the step in progress in its own color rather
  /// than a lighter shade of `color`; `trackColor` is for pending steps.
  func update(
    tasks: TaskList, color: NSColor, currentColor: NSColor? = nil,
    trackColor: NSColor = Theme.surface3
  ) {
    let next = tasks.items.map(\.status)
    guard
      next != statuses || color != self.color || currentColor != self.currentColor
        || trackColor != self.trackColor
    else { return }
    statuses = next
    self.color = color
    self.currentColor = currentColor
    self.trackColor = trackColor
    needsDisplay = true
    setAccessibilityLabel("\(tasks.completedCount) of \(tasks.total) steps done")
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !statuses.isEmpty else { return }
    // Past a couple of dozen steps the gaps would eat the bar; draw them
    // as one continuous strip instead.
    let gap: CGFloat = statuses.count > 24 ? 0 : 2
    let count = CGFloat(statuses.count)
    let width = (bounds.width - gap * (count - 1)) / count
    for (i, status) in statuses.enumerated() {
      let rect = NSRect(
        x: CGFloat(i) * (width + gap), y: 0, width: max(width, 1), height: bounds.height)
      switch status {
      case .completed: color.setFill()
      case .inProgress: (currentColor ?? color.withAlphaComponent(0.45)).setFill()
      case .pending: trackColor.setFill()
      }
      NSBezierPath(roundedRect: rect, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
  }
}

// MARK: - Bucket header

/// Section header for a status bucket: chevron, dot, title, and a count
/// badge on a transparent row, lighter than a group header. Click toggles
/// the bucket's collapsed state.
final class BucketHeaderView: NSView {
  private let bucket: SessionBucket

  init(bucket: SessionBucket, count: Int, isCollapsed: Bool, hasUnread: Bool = false) {
    self.bucket = bucket
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    let chevron = NSImageView(
      image: NSImage(
        systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
        accessibilityDescription: nil) ?? NSImage())
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
    chevron.contentTintColor = Theme.text3

    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = bucket.color.cgColor
    dot.layer?.cornerRadius = 3

    let title = NSTextField(labelWithString: bucket.title.uppercased())
    title.font = Theme.mono(9, weight: .semibold)
    title.textColor = Theme.text2

    let badge = NSTextField(labelWithString: "\(count)")
    badge.font = Theme.mono(9, weight: .medium)
    badge.textColor = hasUnread ? Theme.accent : Theme.text3
    badge.alignment = .center
    badge.wantsLayer = true
    badge.layer?.backgroundColor = Theme.surface3.cgColor
    badge.layer?.cornerRadius = 3

    for v in [chevron, dot, title, badge] as [NSView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      addSubview(v)
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 20),
      chevron.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
      chevron.widthAnchor.constraint(equalToConstant: 10),
      dot.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 5),
      dot.centerYAnchor.constraint(equalTo: centerYAnchor),
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
      title.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      badge.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 6),
      badge.centerYAnchor.constraint(equalTo: centerYAnchor),
      badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 16),
      badge.heightAnchor.constraint(equalToConstant: 13),
      badge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(
      "\(bucket.title), \(count) session\(count == 1 ? "" : "s"), "
        + (isCollapsed ? "collapsed" : "expanded"))
    addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  @objc private func clicked() {
    let manager = SessionManager.shared
    manager.setBucket(bucket, collapsed: !manager.collapsedBuckets.contains(bucket))
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

// MARK: - Detail panel

/// The compact breakdown of one session shown in a popover: what was asked,
/// what the agent is doing or said last, the steps, and what it needs.
/// Rebuilds itself while open as the session changes.
final class SessionDetailController: NSViewController {
  private let session: Session
  private let onOpenTerminal: () -> Void
  private let stack = NSStackView()
  private static let contentWidth: CGFloat = 300
  private static let maxVisibleSteps = 12

  init(session: Session, onOpenTerminal: @escaping () -> Void) {
    self.session = session
    self.onOpenTerminal = onOpenTerminal
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  /// Show the panel for `session` beside `rect` of `view`.
  @discardableResult
  static func present(
    for session: Session, relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge,
    onOpenTerminal: @escaping () -> Void
  ) -> NSPopover {
    let popover = NSPopover()
    popover.behavior = .transient
    // The panel uses the app's dark palette; on the system's light popover
    // material the status colors lose their contrast.
    popover.appearance = NSAppearance(named: .darkAqua)
    popover.contentViewController = SessionDetailController(session: session) {
      [weak popover] in
      popover?.close()
      onOpenTerminal()
    }
    popover.show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    return popover
  }

  override func loadView() {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false
    // Opaque, in the app's own surface color: the status colors are tuned
    // for it, not for whatever shows through the popover material.
    let container = NSView()
    container.wantsLayer = true
    container.layer?.backgroundColor = Theme.surface1.cgColor
    container.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
      stack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
    ])
    view = container
    rebuild()

    for name: Notification.Name in [
      .sessionActivityDidChange, .sessionStateDidChange, .prStatusDidChange,
    ] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(sessionChanged), name: name, object: nil)
    }
  }

  @objc private func sessionChanged() {
    rebuild()
  }

  private func rebuild() {
    for v in stack.arrangedSubviews {
      stack.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    let activity = session.activity
    let bucket = session.bucket

    // Header: name, then status word and how long it has held.
    let name = label(session.displayName, font: Theme.mono(13, weight: .bold), color: Theme.text1)
    name.lineBreakMode = .byTruncatingTail
    name.maximumNumberOfLines = 1
    add(name)
    let status = NSMutableAttributedString(
      string: SessionSummary.statusWord(bucket: bucket, state: session.state, need: activity.need),
      attributes: [
        .font: Theme.mono(10, weight: .semibold),
        .foregroundColor: bucket == .done ? Theme.text2 : bucket.color,
      ])
    status.append(
      NSAttributedString(
        string: "  " + SessionStatusText.elapsed(for: session),
        attributes: [.font: Theme.mono(10), .foregroundColor: Theme.text3]))
    add(NSTextField(labelWithAttributedString: status), spacingAfter: 12)

    if let need = activity.need, bucket == .needsYou {
      addSection("NEEDS", color: SessionBucket.needsYou.color)
      add(needBox(need.text), spacingAfter: 12)
    } else if bucket == .needsYou {
      addSection("NEEDS", color: SessionBucket.needsYou.color)
      add(needBox("Waiting for your approval in the terminal"), spacingAfter: 12)
    }

    if let prompt = activity.lastPrompt, !prompt.isEmpty {
      addSection("YOU")
      add(wrapping(prompt, color: Theme.text1, lines: 4), spacingAfter: 12)
    }

    addSection("AGENT")
    if bucket == .working || bucket == .needsYou {
      let step = activity.tasks.current?.title
      let action = activity.activityLabel
      if let step { add(wrapping(step, color: Theme.text1, lines: 2)) }
      if let action {
        add(wrapping(action, color: step == nil ? Theme.text1 : Theme.text2, lines: 1))
      }
      if step == nil, action == nil { add(wrapping("Working", color: Theme.text2, lines: 1)) }
    } else if let message = session.closingMessage {
      add(wrapping(message, color: Theme.text1, lines: 6))
    } else {
      add(wrapping("Nothing yet", color: Theme.text3, lines: 1))
    }
    if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: last) }

    if !activity.tasks.isEmpty {
      let tasks = activity.tasks
      addSection("STEPS · \(tasks.completedCount) of \(tasks.total)")
      let bar = TaskProgressBar()
      bar.update(tasks: tasks, color: bucket == .done ? Theme.text2 : bucket.color)
      bar.translatesAutoresizingMaskIntoConstraints = false
      bar.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
      bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
      add(bar, spacingAfter: 6)
      for item in visibleSteps(tasks.items) { add(stepRow(item, color: bucket.color)) }
      if tasks.total > Self.maxVisibleSteps {
        add(
          label(
            "+\(tasks.total - Self.maxVisibleSteps) more", font: Theme.mono(10),
            color: Theme.text3))
      }
      if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: last) }
    }

    add(footer())

    // Size the popover to the content; an open popover follows the change.
    view.layoutSubtreeIfNeeded()
    preferredContentSize = view.fittingSize
  }

  /// Up to `maxVisibleSteps` steps, windowed so the step in progress is
  /// always among them.
  private func visibleSteps(_ items: [TaskItem]) -> [TaskItem] {
    guard items.count > Self.maxVisibleSteps else { return items }
    let current = items.firstIndex { $0.status == .inProgress } ?? 0
    let start = min(max(0, current - 2), items.count - Self.maxVisibleSteps)
    return Array(items[start..<start + Self.maxVisibleSteps])
  }

  // MARK: Pieces

  private func add(_ view: NSView, spacingAfter: CGFloat? = nil) {
    stack.addArrangedSubview(view)
    if let spacingAfter { stack.setCustomSpacing(spacingAfter, after: view) }
  }

  private func addSection(_ title: String, color: NSColor = Theme.text3) {
    add(label(title, font: Theme.mono(9, weight: .semibold), color: color), spacingAfter: 3)
  }

  private func label(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = font
    field.textColor = color
    return field
  }

  private func wrapping(_ text: String, color: NSColor, lines: Int) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: text)
    field.font = Theme.mono(11)
    field.textColor = color
    field.maximumNumberOfLines = lines
    field.isSelectable = false
    field.preferredMaxLayoutWidth = Self.contentWidth
    field.translatesAutoresizingMaskIntoConstraints = false
    field.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
    // The full text stays reachable when the line cap cuts it short.
    field.toolTip = text
    return field
  }

  private func needBox(_ text: String) -> NSView {
    let color = SessionBucket.needsYou.color
    let box = NSView()
    box.wantsLayer = true
    box.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
    box.layer?.cornerRadius = 5
    box.translatesAutoresizingMaskIntoConstraints = false
    let field = NSTextField(wrappingLabelWithString: text)
    field.font = Theme.mono(11, weight: .medium)
    field.textColor = color
    field.maximumNumberOfLines = 5
    field.isSelectable = false
    field.preferredMaxLayoutWidth = Self.contentWidth - 16
    field.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(field)
    NSLayoutConstraint.activate([
      box.widthAnchor.constraint(equalToConstant: Self.contentWidth),
      field.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
      field.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
      field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
      field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
    ])
    return box
  }

  private func stepRow(_ item: TaskItem, color: NSColor) -> NSView {
    let mark: String
    let attributes: [NSAttributedString.Key: Any]
    switch item.status {
    case .completed:
      mark = "✓"
      attributes = [
        .font: Theme.mono(11), .foregroundColor: Theme.text3,
        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        .strikethroughColor: Theme.text3,
      ]
    case .inProgress:
      mark = "▸"
      attributes = [.font: Theme.mono(11, weight: .semibold), .foregroundColor: Theme.text1]
    case .pending:
      mark = "○"
      attributes = [.font: Theme.mono(11), .foregroundColor: Theme.text2]
    }
    let markLabel = label(
      mark, font: Theme.mono(11, weight: .semibold),
      color: item.status == .pending ? Theme.text3 : color)
    markLabel.alignment = .center
    let title = NSTextField(
      labelWithAttributedString: NSAttributedString(
        string: item.title, attributes: attributes))
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    title.toolTip = item.title
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let row = NSView()
    row.translatesAutoresizingMaskIntoConstraints = false
    for v in [markLabel, title] as [NSView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      row.addSubview(v)
    }
    let status: String
    switch item.status {
    case .completed: status = "done"
    case .inProgress: status = "in progress"
    case .pending: status = "to do"
    }
    row.setAccessibilityElement(true)
    row.setAccessibilityLabel("\(item.title), \(status)")
    NSLayoutConstraint.activate([
      row.widthAnchor.constraint(equalToConstant: Self.contentWidth),
      row.heightAnchor.constraint(equalToConstant: 17),
      markLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
      markLabel.widthAnchor.constraint(equalToConstant: 12),
      markLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
      title.leadingAnchor.constraint(equalTo: markLabel.trailingAnchor, constant: 6),
      title.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
      title.centerYAnchor.constraint(equalTo: row.centerYAnchor),
    ])
    return row
  }

  /// PR pill on the left, the jump to the terminal on the right.
  private func footer() -> NSView {
    let row = NSView()
    row.translatesAutoresizingMaskIntoConstraints = false

    let button = NSButton(title: "Go to Terminal", target: self, action: #selector(openTerminal))
    button.bezelStyle = .rounded
    button.controlSize = .small
    button.font = Theme.mono(10, weight: .medium)
    button.keyEquivalent = "\r"
    button.translatesAutoresizingMaskIntoConstraints = false
    row.addSubview(button)

    var constraints = [
      row.widthAnchor.constraint(equalToConstant: Self.contentWidth),
      row.heightAnchor.constraint(equalToConstant: 24),
      button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
    ]
    if let status = PRMonitor.shared.status(for: session.id) {
      let pr = NSButton(title: "", target: self, action: #selector(openPR))
      pr.isBordered = false
      let font = Theme.mono(10, weight: .medium)
      let text = NSMutableAttributedString()
      text.append(status.stateBadge.attributedIcon(size: 12, font: font))
      text.append(
        NSAttributedString(
          string: " PR\(status.numberText)",
          attributes: [.font: font, .foregroundColor: status.displayColor]))
      pr.attributedTitle = text
      pr.toolTip = status.statusDescription
      pr.setAccessibilityLabel(status.statusDescription)
      pr.translatesAutoresizingMaskIntoConstraints = false
      row.addSubview(pr)
      constraints.append(contentsOf: [
        pr.leadingAnchor.constraint(equalTo: row.leadingAnchor),
        pr.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        pr.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -8),
      ])
    }
    NSLayoutConstraint.activate(constraints)
    return row
  }

  @objc private func openTerminal() {
    onOpenTerminal()
  }

  @objc private func openPR() {
    guard let status = PRMonitor.shared.status(for: session.id),
      let url = URL(string: status.url)
    else { return }
    NSWorkspace.shared.open(url)
  }
}
