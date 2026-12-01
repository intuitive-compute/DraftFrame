import AppKit

// MARK: - Icons

/// Icons for PR state, check rollup, and review outcome. SF Symbols has no
/// git glyphs, so these are GitHub Octicons (MIT licensed, 16px set) carried
/// as SVG path data and tinted at render time. Every case has its own shape
/// so no two states are told apart by color alone.
enum PRIcon: String, CaseIterable {
  case pullRequest
  case merged
  case closed
  case mergeQueue
  case checkCircle
  case xCircle
  case dotFill
  case thumbsUp
  case fileDiff

  /// Path data on a 16x16 viewBox.
  var svgPath: String {
    switch self {
    case .pullRequest:  // git-pull-request
      return
        "M1.5 3.25a2.25 2.25 0 1 1 3 2.122v5.256a2.251 2.251 0 1 1-1.5 0V5.372A2.25 2.25 0 0 1 1.5 3.25Zm5.677-.177L9.573.677A.25.25 0 0 1 10 .854V2.5h1A2.5 2.5 0 0 1 13.5 5v5.628a2.251 2.251 0 1 1-1.5 0V5a1 1 0 0 0-1-1h-1v1.646a.25.25 0 0 1-.427.177L7.177 3.427a.25.25 0 0 1 0-.354ZM3.75 2.5a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm0 9.5a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm8.25.75a.75.75 0 1 0 1.5 0 .75.75 0 0 0-1.5 0Z"
    case .merged:  // git-merge
      return
        "M5.45 5.154A4.25 4.25 0 0 0 9.25 7.5h1.378a2.251 2.251 0 1 1 0 1.5H9.25A5.734 5.734 0 0 1 5 7.123v3.505a2.25 2.25 0 1 1-1.5 0V5.372a2.25 2.25 0 1 1 1.95-.218ZM4.25 13.5a.75.75 0 1 0 0-1.5.75.75 0 0 0 0 1.5Zm8.5-4.5a.75.75 0 1 0 0-1.5.75.75 0 0 0 0 1.5ZM5 3.25a.75.75 0 1 0 0 .005V3.25Z"
    case .closed:  // git-pull-request-closed
      return
        "M3.25 1A2.25 2.25 0 0 1 4 5.372v5.256a2.251 2.251 0 1 1-1.5 0V5.372A2.251 2.251 0 0 1 3.25 1Zm9.5 5.5a.75.75 0 0 1 .75.75v3.378a2.251 2.251 0 1 1-1.5 0V7.25a.75.75 0 0 1 .75-.75Zm-2.03-5.273a.75.75 0 0 1 1.06 0l.97.97.97-.97a.748.748 0 0 1 1.265.332.75.75 0 0 1-.205.729l-.97.97.97.97a.751.751 0 0 1-.018 1.042.751.751 0 0 1-1.042.018l-.97-.97-.97.97a.749.749 0 0 1-1.275-.326.749.749 0 0 1 .215-.734l.97-.97-.97-.97a.75.75 0 0 1 0-1.06ZM2.5 3.25a.75.75 0 1 0 1.5 0 .75.75 0 0 0-1.5 0ZM3.25 12a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm9.5 0a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Z"
    case .mergeQueue:  // git-merge-queue
      return
        "M3.75 4.5a1.25 1.25 0 1 0 0-2.5 1.25 1.25 0 0 0 0 2.5ZM3 7.75a.75.75 0 0 1 1.5 0v2.878a2.251 2.251 0 1 1-1.5 0Zm.75 5.75a.75.75 0 1 0 0-1.5.75.75 0 0 0 0 1.5Zm5-7.75a1.25 1.25 0 1 1-2.5 0 1.25 1.25 0 0 1 2.5 0Zm5.75 2.5a2.25 2.25 0 1 1-4.5 0 2.25 2.25 0 0 1 4.5 0Zm-1.5 0a.75.75 0 1 0-1.5 0 .75.75 0 0 0 1.5 0Z"
    case .checkCircle:  // check-circle
      return
        "M0 8a8 8 0 1 1 16 0A8 8 0 0 1 0 8Zm1.5 0a6.5 6.5 0 1 0 13 0 6.5 6.5 0 0 0-13 0Zm10.28-1.72-4.5 4.5a.75.75 0 0 1-1.06 0l-2-2a.751.751 0 0 1 .018-1.042.751.751 0 0 1 1.042-.018l1.47 1.47 3.97-3.97a.751.751 0 0 1 1.042.018.751.751 0 0 1 .018 1.042Z"
    case .xCircle:  // x-circle
      return
        "M2.344 2.343h-.001a8 8 0 0 1 11.314 11.314A8.002 8.002 0 0 1 .234 10.089a8 8 0 0 1 2.11-7.746Zm1.06 10.253a6.5 6.5 0 1 0 9.108-9.275 6.5 6.5 0 0 0-9.108 9.275ZM6.03 4.97 8 6.94l1.97-1.97a.749.749 0 0 1 1.275.326.749.749 0 0 1-.215.734L9.06 8l1.97 1.97a.749.749 0 0 1-.326 1.275.749.749 0 0 1-.734-.215L8 9.06l-1.97 1.97a.749.749 0 0 1-1.275-.326.749.749 0 0 1 .215-.734L6.94 8 4.97 6.03a.751.751 0 0 1 .018-1.042.751.751 0 0 1 1.042-.018Z"
    case .dotFill:  // dot-fill
      return "M8 4a4 4 0 1 1 0 8 4 4 0 0 1 0-8Z"
    case .thumbsUp:  // thumbsup
      return
        "M8.347.631A.75.75 0 0 1 9.123.26l.238.04a3.25 3.25 0 0 1 2.591 4.098L11.494 6h.665a3.25 3.25 0 0 1 3.118 4.167l-1.135 3.859A2.751 2.751 0 0 1 11.503 16H6.586a3.75 3.75 0 0 1-2.184-.702A1.75 1.75 0 0 1 3 16H1.75A1.75 1.75 0 0 1 0 14.25v-6.5C0 6.784.784 6 1.75 6h3.417a.25.25 0 0 0 .217-.127ZM4.75 13.649l.396.33c.404.337.914.521 1.44.521h4.917a1.25 1.25 0 0 0 1.2-.897l1.135-3.859A1.75 1.75 0 0 0 12.159 7.5H10.5a.75.75 0 0 1-.721-.956l.731-2.558a1.75 1.75 0 0 0-1.127-2.14L6.69 6.611a1.75 1.75 0 0 1-1.523.889H4.75ZM3.25 7.5h-1.5a.25.25 0 0 0-.25.25v6.5c0 .138.112.25.25.25H3a.25.25 0 0 0 .25-.25Z"
    case .fileDiff:  // file-diff
      return
        "M1 1.75C1 .784 1.784 0 2.75 0h7.586c.464 0 .909.184 1.237.513l2.914 2.914c.329.328.513.773.513 1.237v9.586A1.75 1.75 0 0 1 13.25 16H2.75A1.75 1.75 0 0 1 1 14.25Zm1.75-.25a.25.25 0 0 0-.25.25v12.5c0 .138.112.25.25.25h10.5a.25.25 0 0 0 .25-.25V4.664a.25.25 0 0 0-.073-.177l-2.914-2.914a.25.25 0 0 0-.177-.073ZM8 3.25a.75.75 0 0 1 .75.75v1.5h1.5a.75.75 0 0 1 0 1.5h-1.5v1.5a.75.75 0 0 1-1.5 0V7h-1.5a.75.75 0 0 1 0-1.5h1.5V4A.75.75 0 0 1 8 3.25Zm-3 8a.75.75 0 0 1 .75-.75h4.5a.75.75 0 0 1 0 1.5h-4.5a.75.75 0 0 1-.75-.75Z"
    }
  }

  @MainActor private static var cache: [String: NSImage] = [:]

  /// The icon as a square bitmap of `size` points, filled with `color`.
  /// Rendered at 3x so it stays crisp on any display; cached per
  /// icon, size, and color.
  @MainActor
  func image(size: CGFloat, color: NSColor) -> NSImage {
    let rgb = color.usingColorSpace(.sRGB) ?? color
    let key = "\(rawValue)|\(size)|\(rgb.description)"
    if let hit = Self.cache[key] { return hit }
    let image = Self.render(self, size: size, color: color)
    Self.cache[key] = image
    return image
  }

  private static func render(_ icon: PRIcon, size: CGFloat, color: NSColor) -> NSImage {
    let pointSize = NSSize(width: size, height: size)
    let image = NSImage(size: pointSize)
    let svg =
      "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\" "
      + "viewBox=\"0 0 16 16\"><path d=\"\(icon.svgPath)\"/></svg>"
    let pixels = Int((size * 3).rounded(.up))
    guard let shape = NSImage(data: Data(svg.utf8)),
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return image }
    // Before the context is made, so it maps points onto the 3x pixel grid.
    rep.size = pointSize
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let rect = NSRect(origin: .zero, size: pointSize)
    shape.draw(in: rect)
    // Keep the shape's alpha, replace its color.
    color.set()
    rect.fill(using: .sourceIn)
    NSGraphicsContext.restoreGraphicsState()

    image.addRepresentation(rep)
    return image
  }
}

// MARK: - Badges

/// One icon in a PR's status: the icon, its color, and the words it stands
/// in for (shown as tooltip and read out by VoiceOver).
struct PRBadge: Equatable {
  let icon: PRIcon
  let color: NSColor
  let text: String

  /// The icon as a text attachment, vertically centered on `font`'s capitals.
  @MainActor
  func attributedIcon(size: CGFloat, font: NSFont) -> NSAttributedString {
    let attachment = NSTextAttachment()
    attachment.image = icon.image(size: size, color: color)
    attachment.bounds = CGRect(x: 0, y: (font.capHeight - size) / 2, width: size, height: size)
    return NSAttributedString(attachment: attachment)
  }
}

extension PRRollup {
  /// Nil for `.none`: a PR without checks shows no check icon.
  var icon: PRIcon? {
    switch self {
    case .passing: return .checkCircle
    case .failing: return .xCircle
    case .pending: return .dotFill
    case .none: return nil
    }
  }
}

extension PRReview {
  var icon: PRIcon {
    switch self {
    case .approved: return .thumbsUp
    case .changesRequested: return .fileDiff
    }
  }

  var badge: PRBadge { PRBadge(icon: icon, color: color, text: tooltip) }
}

extension PRStatus {
  /// True when the PR is open with auto-merge armed and nothing failing.
  var isQueuedToMerge: Bool {
    state == .open && autoMergeQueued && rollup != .failing
  }

  /// The PR number as shown beside the state icon.
  var numberText: String { "#\(number)" }

  /// Open, merged, closed, or queued to merge.
  var stateBadge: PRBadge {
    switch state {
    case .merged:
      return PRBadge(icon: .merged, color: Theme.accent, text: "PR #\(number) merged")
    case .closed:
      return PRBadge(icon: .closed, color: Theme.text3, text: "PR #\(number) closed")
    case .open:
      if isQueuedToMerge {
        return PRBadge(
          icon: .mergeQueue, color: Theme.yellow, text: "PR #\(number) queued to merge")
      }
      return PRBadge(icon: .pullRequest, color: Theme.green, text: "PR #\(number) open")
    }
  }

  /// Check rollup for an open PR; nil once merged/closed or without checks.
  var checksBadge: PRBadge? {
    guard state == .open, !checks.isEmpty, let icon = rollup.icon else { return nil }
    return PRBadge(
      icon: icon, color: rollup.color,
      text: "Checks \(rollup.label) (\(passingCount)/\(checks.count) passed)")
  }

  /// Every icon for this PR, in display order: state, checks, review.
  var badges: [PRBadge] {
    [stateBadge, checksBadge, review?.badge].compactMap { $0 }
  }

  /// The full status in words, for tooltips and accessibility labels.
  var statusDescription: String {
    var parts = [stateBadge.text]
    if let checks = checksBadge {
      parts.append(checks.text)
    } else if state == .open {
      parts.append("No checks")
    }
    if let review { parts.append(review.tooltip) }
    return parts.joined(separator: " · ")
  }
}
