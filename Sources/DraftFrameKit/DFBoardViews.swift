import AppKit

// The dashboard board's own look: column panels, cards in the system font
// with a status icon and an accent edge, chips, and the header's count
// pills. The terminal-flavoured mono type stays in the session bar; the
// board is for reading at a glance.

@MainActor
enum BoardStyle {
  static let column = NSColor(r: 0x10, g: 0x13, b: 0x18)
  static let card = NSColor(r: 0x14, g: 0x17, b: 0x1D)
  static let cardHover = NSColor(r: 0x1A, g: 0x1E, b: 0x26)
  static let line = NSColor(r: 0x23, g: 0x28, b: 0x33)
  static let selectedLine = NSColor(r: 0x3D, g: 0x4B, b: 0x6B)
  static let text = NSColor(r: 0xE7, g: 0xE9, b: 0xEE)
  static let muted = NSColor(r: 0x8A, g: 0x93, b: 0xA3)
  static let faint = NSColor(r: 0x5B, g: 0x63, b: 0x72)
  static let chip = NSColor(r: 0x1D, g: 0x22, b: 0x2B)
  static let track = NSColor(r: 0x26, g: 0x2C, b: 0x37)
  static let needs = NSColor(r: 0xF3, g: 0xB5, b: 0x44)
  static let work = NSColor(r: 0x66, g: 0xA8, b: 0xFF)
  static let ready = NSColor(r: 0x4C, g: 0xCF, b: 0x8C)
  static let merged = NSColor(r: 0xB1, g: 0x8C, b: 0xFF)
  static let closed = NSColor(r: 0xFF, g: 0x6B, b: 0x6B)

  static func color(for bucket: SessionBucket) -> NSColor {
    switch bucket {
    case .needsYou: return needs
    case .working: return work
    case .ready: return ready
    case .done: return faint
    }
  }

  static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: weight)
  }

  /// Small capitals with open tracking, for column titles.
  static func label(_ text: String, color: NSColor) -> NSAttributedString {
    NSAttributedString(
      string: text.uppercased(),
      attributes: [
        .font: font(10.5, .bold), .foregroundColor: color, .kern: 0.9,
      ])
  }
}

// MARK: - Count pill

/// "2 needs you" in the dashboard header: a dot and a count in the bucket's
/// color on a quiet capsule.
final class BoardTallyPill: NSView {
  init(bucket: SessionBucket, count: Int) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let color = BoardStyle.color(for: bucket)
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.backgroundColor =
      (bucket == .needsYou ? color.withAlphaComponent(0.10) : BoardStyle.cardHover).cgColor

    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = color.cgColor
    dot.layer?.cornerRadius = 3
    let label = NSTextField(labelWithString: "\(count) \(bucket.summaryWord)")
    label.font = BoardStyle.font(11, .semibold)
    label.textColor = color
    for v in [dot, label] as [NSView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      addSubview(v)
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 20),
      dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      dot.centerYAnchor.constraint(equalTo: centerYAnchor),
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
      label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel("\(count) \(bucket.summaryWord)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Column

/// One status bucket on the board: a rounded panel with a title and count
/// over its cards. Collapsed, it is a narrow strip with the title turned on
/// its side. Clicking the header toggles it.
final class BoardColumnView: NSView {
  static let collapsedWidth: CGFloat = 44
  private static let inset: CGFloat = 8

  let bucket: SessionBucket
  private let isCollapsed: Bool
  private let stack = NSStackView()
  private(set) var cards: [BoardCard] = []

  init(
    bucket: SessionBucket, sessions: [Session], width: CGFloat, isCollapsed: Bool,
    dashboard: DFDashboard
  ) {
    self.bucket = bucket
    self.isCollapsed = isCollapsed
    super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
    wantsLayer = true
    layer?.cornerRadius = 14
    layer?.backgroundColor = BoardStyle.column.cgColor
    layer?.borderWidth = 1
    let tinted = bucket == .needsYou && !sessions.isEmpty
    layer?.borderColor =
      (tinted ? BoardStyle.needs.withAlphaComponent(0.28) : BoardStyle.line).cgColor

    stack.orientation = .vertical
    stack.spacing = 8
    stack.alignment = isCollapsed ? .centerX : .leading
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
    ])

    let header = makeHeader(count: sessions.count, width: width - Self.inset * 2)
    stack.addArrangedSubview(header)
    guard !isCollapsed else { return }

    let cardWidth = width - Self.inset * 2
    if sessions.isEmpty {
      stack.addArrangedSubview(Self.emptyNote(width: cardWidth))
    }
    for session in sessions {
      let card = BoardCard(session: session, width: cardWidth, dashboard: dashboard)
      cards.append(card)
      stack.addArrangedSubview(card)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Height the column needs to show everything, panel padding included.
  var contentHeight: CGFloat { stack.fittingSize.height + Self.inset }

  private func makeHeader(count: Int, width: CGFloat) -> NSView {
    let color = bucket == .needsYou && count > 0 ? BoardStyle.needs : BoardStyle.faint
    let header = NSView()
    header.translatesAutoresizingMaskIntoConstraints = false

    let badge = NSTextField(labelWithString: "\(count)")
    badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    badge.textColor = color
    badge.alignment = .center
    badge.wantsLayer = true
    badge.layer?.borderWidth = 1
    badge.layer?.borderColor = color.withAlphaComponent(0.85).cgColor
    badge.layer?.cornerRadius = 8
    badge.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(badge)
    var constraints = [
      badge.heightAnchor.constraint(equalToConstant: 16),
      badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 22),
    ]

    if isCollapsed {
      let chevron = NSImageView(
        image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
          ?? NSImage())
      chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
      chevron.contentTintColor = color
      let title = BoardSidewaysLabel(text: BoardStyle.label(bucket.title, color: color))
      for v in [chevron, title] as [NSView] {
        v.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(v)
      }
      constraints += [
        header.widthAnchor.constraint(equalToConstant: width),
        chevron.topAnchor.constraint(equalTo: header.topAnchor, constant: 14),
        chevron.centerXAnchor.constraint(equalTo: header.centerXAnchor),
        title.topAnchor.constraint(equalTo: chevron.bottomAnchor, constant: 10),
        title.centerXAnchor.constraint(equalTo: header.centerXAnchor),
        badge.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
        badge.centerXAnchor.constraint(equalTo: header.centerXAnchor),
        badge.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -6),
      ]
    } else {
      let title = NSTextField(
        labelWithAttributedString: BoardStyle.label(bucket.title, color: color))
      title.translatesAutoresizingMaskIntoConstraints = false
      header.addSubview(title)
      constraints += [
        header.widthAnchor.constraint(equalToConstant: width),
        header.heightAnchor.constraint(equalToConstant: 32),
        title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 5),
        title.centerYAnchor.constraint(equalTo: header.centerYAnchor, constant: -2),
        badge.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -4),
        badge.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      ]
    }
    NSLayoutConstraint.activate(constraints)

    header.setAccessibilityElement(true)
    header.setAccessibilityRole(.button)
    header.setAccessibilityLabel(
      "\(bucket.title), \(count) session\(count == 1 ? "" : "s"), "
        + (isCollapsed ? "collapsed" : "expanded"))
    header.toolTip = isCollapsed ? "Show \(bucket.title)" : "Hide \(bucket.title)"
    header.addGestureRecognizer(
      NSClickGestureRecognizer(target: self, action: #selector(toggle)))
    return header
  }

  private static func emptyNote(width: CGFloat) -> NSView {
    let note = NSTextField(labelWithString: "Nothing here")
    note.font = BoardStyle.font(12)
    note.textColor = BoardStyle.faint
    note.alignment = .center
    note.translatesAutoresizingMaskIntoConstraints = false
    let box = NSView()
    box.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(note)
    NSLayoutConstraint.activate([
      box.widthAnchor.constraint(equalToConstant: width),
      box.heightAnchor.constraint(equalToConstant: 54),
      note.centerXAnchor.constraint(equalTo: box.centerXAnchor),
      note.centerYAnchor.constraint(equalTo: box.centerYAnchor),
    ])
    return box
  }

  @objc private func toggle() {
    SessionManager.shared.setBucket(bucket, collapsed: !isCollapsed)
  }
}

/// A short label turned to read top to bottom, for a collapsed column.
final class BoardSidewaysLabel: NSView {
  private let text: NSAttributedString

  init(text: NSAttributedString) {
    self.text = text
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize {
    let size = text.size()
    return NSSize(width: ceil(size.height), height: ceil(size.width))
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.saveGState()
    context.translateBy(x: 0, y: bounds.height)
    context.rotate(by: -.pi / 2)
    text.draw(at: .zero)
    context.restoreGState()
  }
}

// MARK: - Status icon

/// The mark at a card's left edge: an alert ring when the session needs
/// you, a turning arc while it works, a target when it is ready, a check
/// when it is done.
final class BoardStatusIcon: NSView {
  private static let period: CFTimeInterval = 1.1
  private let arc = CAShapeLayer()
  private let ring = CAShapeLayer()
  private let spins: Bool

  init(bucket: SessionBucket, isIdle: Bool) {
    spins = bucket == .working
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    let color = isIdle ? BoardStyle.faint : BoardStyle.color(for: bucket)

    if spins {
      for shape in [ring, arc] {
        shape.fillColor = nil
        shape.lineWidth = 2.5
        shape.lineCap = .round
        layer?.addSublayer(shape)
      }
      ring.strokeColor = color.withAlphaComponent(0.18).cgColor
      arc.strokeColor = color.cgColor
      arc.strokeEnd = 0.3
    } else {
      let name: String
      switch bucket {
      case .needsYou: name = "exclamationmark.circle"
      case .done: name = "checkmark.circle"
      default: name = "smallcircle.filled.circle"
      }
      let image =
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
        ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil) ?? NSImage()
      let view = NSImageView(image: image)
      view.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
      view.contentTintColor = color
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      NSLayoutConstraint.activate([
        view.centerXAnchor.constraint(equalTo: centerXAnchor),
        view.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    guard spins else { return }
    let side = min(bounds.width, bounds.height) - 6
    let rect = NSRect(
      x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    let path = CGPath(
      ellipseIn: CGRect(x: -side / 2, y: -side / 2, width: side, height: side), transform: nil)
    for shape in [ring, arc] {
      shape.bounds = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
      shape.position = CGPoint(x: rect.midX, y: rect.midY)
      shape.path = path
    }
    startSpinning()
  }

  private func startSpinning() {
    guard arc.animation(forKey: "spin") == nil,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else { return }
    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
    spin.fromValue = 0
    spin.toValue = -2 * Double.pi
    spin.duration = Self.period
    spin.repeatCount = .infinity
    // Cards are rebuilt on every session event; keying the phase to the
    // clock keeps the arc turning smoothly through a rebuild.
    spin.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
    arc.add(spin, forKey: "spin")
  }
}

// MARK: - Chip

/// A small mono tag in a card's footer: the pull request, the repository.
final class BoardChip: NSView {
  init(text: String, color: NSColor) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    layer?.cornerRadius = 4
    layer?.backgroundColor = BoardStyle.chip.cgColor
    let label = NSTextField(labelWithString: text)
    label.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 19),
      widthAnchor.constraint(lessThanOrEqualToConstant: 150),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Card

/// A session on the dashboard board: status icon, name, what it is doing,
/// and a footer of chips and step progress. Click for the detail panel,
/// double-click to jump to the terminal.
final class BoardCard: NSView, NSGestureRecognizerDelegate {
  let session: Session
  private weak var dashboard: DFDashboard?
  var sessionID: UUID { session.id }
  private lazy var doubleClick = NSClickGestureRecognizer(
    target: self, action: #selector(doubleClicked))
  private let bucket: SessionBucket
  private let isActive: Bool
  private var tint: CAGradientLayer?

  init(session: Session, width: CGFloat, dashboard: DFDashboard) {
    self.session = session
    self.dashboard = dashboard
    bucket = session.bucket
    isActive = SessionManager.shared.activeSession === session
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.masksToBounds = true
    layer?.borderWidth = 1
    if bucket == .needsYou {
      // A wash of the alert color from the left edge, fading out.
      let gradient = CAGradientLayer()
      gradient.colors = [
        BoardStyle.needs.withAlphaComponent(0.10).cgColor, NSColor.clear.cgColor,
      ]
      gradient.startPoint = CGPoint(x: 0, y: 0.5)
      gradient.endPoint = CGPoint(x: 0.6, y: 0.5)
      layer?.addSublayer(gradient)
      tint = gradient
    }
    applyColors(hovered: false)
    // Finished work recedes.
    if bucket == .done { alphaValue = 0.62 }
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

  func gestureRecognizer(
    _ gestureRecognizer: NSGestureRecognizer,
    shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer
  ) -> Bool {
    otherGestureRecognizer === doubleClick
  }

  private func applyColors(hovered: Bool) {
    layer?.backgroundColor = (hovered || isActive ? BoardStyle.cardHover : BoardStyle.card).cgColor
    let border: NSColor
    if isActive {
      border = BoardStyle.selectedLine
    } else if bucket == .needsYou {
      border = BoardStyle.needs.withAlphaComponent(0.28)
    } else {
      border = BoardStyle.line
    }
    layer?.borderColor = border.cgColor
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    tint?.frame = bounds
    CATransaction.commit()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
  }

  override func mouseEntered(with event: NSEvent) { applyColors(hovered: true) }
  override func mouseExited(with event: NSEvent) { applyColors(hovered: false) }

  private func build(width: CGFloat) {
    let color = BoardStyle.color(for: bucket)
    let isIdle = bucket == .ready && session.state == .idle
    let bodyLeading: CGFloat = 52
    let bodyWidth = width - bodyLeading - 16

    // Accent edge, inset from the corners.
    let accent = NSView()
    accent.wantsLayer = true
    accent.layer?.backgroundColor = (bucket == .done || isIdle ? NSColor.clear : color).cgColor
    accent.layer?.cornerRadius = 1.5
    accent.layer?.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]

    let icon = BoardStatusIcon(bucket: bucket, isIdle: isIdle)

    let time = NSTextField(labelWithString: SessionStatusText.elapsed(for: session))
    time.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    time.textColor = BoardStyle.faint
    let timeWidth = ceil(time.intrinsicContentSize.width)

    let title = NSTextField(wrappingLabelWithString: session.displayName)
    title.font = BoardStyle.font(14.5, session.isUnread ? .bold : .semibold)
    title.textColor = BoardStyle.text
    title.maximumNumberOfLines = 2
    title.cell?.truncatesLastVisibleLine = true
    title.isSelectable = false
    title.preferredMaxLayoutWidth = bodyWidth - timeWidth - 10

    let detail = NSTextField(wrappingLabelWithString: "")
    detail.attributedStringValue = detailText(color: isIdle ? BoardStyle.muted : color)
    detail.maximumNumberOfLines = bucket == .working ? 2 : 3
    detail.cell?.truncatesLastVisibleLine = true
    detail.isSelectable = false
    detail.preferredMaxLayoutWidth = bodyWidth
    detail.toolTip = SessionStatusText.plainSummary(for: session)

    let body = NSStackView()
    body.orientation = .vertical
    body.alignment = .leading
    body.spacing = 6
    body.addArrangedSubview(detail)
    if let secondary = secondaryText() {
      let label = NSTextField(labelWithString: secondary)
      label.font = BoardStyle.font(12)
      label.textColor = BoardStyle.faint
      label.lineBreakMode = .byTruncatingTail
      label.widthAnchor.constraint(lessThanOrEqualToConstant: bodyWidth).isActive = true
      body.addArrangedSubview(label)
    }
    if let foot = footer(width: bodyWidth) {
      body.setCustomSpacing(9, after: body.arrangedSubviews.last ?? detail)
      body.addArrangedSubview(foot)
    }

    for v in [accent, icon, title, time, body] as [NSView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      addSubview(v)
    }
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: width),
      accent.leadingAnchor.constraint(equalTo: leadingAnchor),
      accent.topAnchor.constraint(equalTo: topAnchor, constant: 14),
      accent.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
      accent.widthAnchor.constraint(equalToConstant: 3),
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      icon.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      icon.widthAnchor.constraint(equalToConstant: 26),
      icon.heightAnchor.constraint(equalToConstant: 26),
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: bodyLeading),
      title.topAnchor.constraint(equalTo: topAnchor, constant: 15),
      title.widthAnchor.constraint(lessThanOrEqualToConstant: bodyWidth - timeWidth - 10),
      time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
      body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
      body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      body.widthAnchor.constraint(equalToConstant: bodyWidth),
      body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -15),
    ])
  }

  /// "Working  Fix the failing visual snapshots": the status word in the
  /// bucket color, then what it refers to.
  private func detailText(color: NSColor) -> NSAttributedString {
    let word = SessionSummary.statusWord(
      bucket: bucket, state: session.state, need: session.activity.need)
    let line = NSMutableAttributedString(
      string: word,
      attributes: [
        .font: BoardStyle.font(13, .semibold),
        .foregroundColor: bucket == .done ? BoardStyle.muted : color,
      ])
    if let detail = SessionStatusText.detail(for: session), !detail.isEmpty {
      line.append(
        NSAttributedString(
          string: "  " + detail,
          attributes: [
            .font: BoardStyle.font(13),
            .foregroundColor: bucket == .needsYou ? BoardStyle.text : BoardStyle.muted,
          ]))
    }
    return line
  }

  /// The tool in use, when the detail line is already showing the step.
  private func secondaryText() -> String? {
    guard bucket == .working, let step = session.activity.tasks.current,
      let label = session.activity.activityLabel, !label.isEmpty, label != step.title
    else { return nil }
    return label
  }

  /// Chips for the repository and pull request, then step progress.
  private func footer(width: CGFloat) -> NSView? {
    let row = NSStackView()
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 5
    if let repo = session.repoName, !repo.isEmpty {
      row.addArrangedSubview(BoardChip(text: repo, color: BoardStyle.muted))
    }
    if let pr = PRMonitor.shared.status(for: session.id) {
      let color: NSColor
      switch pr.state {
      case .open: color = BoardStyle.ready
      case .merged: color = BoardStyle.merged
      case .closed: color = BoardStyle.closed
      }
      row.addArrangedSubview(BoardChip(text: pr.numberText, color: color))
    }
    let tasks = session.activity.tasks
    if !tasks.isEmpty {
      let bar = TaskProgressBar()
      bar.update(
        tasks: tasks, color: BoardStyle.ready.withAlphaComponent(0.75),
        currentColor: bucket == .needsYou ? BoardStyle.needs : BoardStyle.work,
        trackColor: BoardStyle.track)
      bar.translatesAutoresizingMaskIntoConstraints = false
      bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
      bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let count = NSTextField(labelWithString: tasks.countText)
      count.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
      count.textColor = BoardStyle.faint
      count.setContentHuggingPriority(.required, for: .horizontal)
      count.setContentCompressionResistancePriority(.required, for: .horizontal)
      if !row.arrangedSubviews.isEmpty {
        row.setCustomSpacing(10, after: row.arrangedSubviews.last!)
      }
      row.addArrangedSubview(bar)
      row.addArrangedSubview(count)
    }
    guard !row.arrangedSubviews.isEmpty else { return nil }
    row.translatesAutoresizingMaskIntoConstraints = false
    if tasks.isEmpty {
      row.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
    } else {
      row.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    return row
  }

  @objc private func clicked() {
    dashboard?.presentDetail(for: session, from: self)
  }

  @objc private func doubleClicked() {
    dashboard?.openTerminal(for: session.id)
  }
}
