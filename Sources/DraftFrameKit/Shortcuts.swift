import AppKit

/// Registers global keyboard shortcuts for the app.
/// Main-actor isolated: local event monitors deliver on the main thread.
@MainActor
final class ShortcutManager {
  static let shared = ShortcutManager()

  /// Callback closures set by the window controller.
  var onNewSession: (() -> Void)?
  var onCloseSession: (() -> Void)?
  var onSwitchSession: ((Int) -> Void)?
  /// Cmd+Shift+[ / Cmd+Shift+]: step to the previous (-1) or next (+1)
  /// session tab.
  var onSwitchAdjacentSession: ((Int) -> Void)?
  var onToggleDashboard: (() -> Void)?
  var onNewSessionWithWorktree: (() -> Void)?
  var onToggleSidebar: (() -> Void)?
  var onToggleEditor: (() -> Void)?
  var onToggleQuickTerminal: (() -> Void)?
  var onQuickTerminalNewTab: (() -> Void)?
  var onQuickTerminalSplitVertical: (() -> Void)?
  var onQuickTerminalSplitHorizontal: (() -> Void)?
  var onQuickTerminalCloseFocusedPane: (() -> Void)?
  var onQuickTerminalCloseTab: (() -> Void)?
  var onQuickTerminalJumpTo: ((Int) -> Void)?
  /// Cmd+F / Cmd+G / Cmd+Shift+G. Routed by the window controller to the
  /// focused terminal's search bar (or the code editor's own search).
  var onFind: ((DFTerminalSearchBar.Action) -> Void)?

  private var keyDownMonitor: Any?
  private var keyUpMonitor: Any?
  private var flagsMonitor: Any?

  private init() {}

  func install() {
    guard keyDownMonitor == nil else { return }
    keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self = self else { return event }
      return self.handleKeyDown(event) ? nil : event
    }
    // Monitor flagsChanged to detect Cmd+Shift+V release (key-up for modifiers)
    flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      guard let self = self else { return event }
      self.handleFlagsChanged(event)
      return event
    }
  }

  func uninstall() {
    if let m = keyDownMonitor {
      NSEvent.removeMonitor(m)
      keyDownMonitor = nil
    }
    if let m = flagsMonitor {
      NSEvent.removeMonitor(m)
      flagsMonitor = nil
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

    // Cmd+T: new session
    if flags == .command, event.keyCode == 17 {  // 't'
      onNewSession?()
      return true
    }

    // Cmd+W: close session
    if flags == .command, event.keyCode == 13 {  // 'w'
      onCloseSession?()
      return true
    }

    // Cmd+D: toggle dashboard
    if flags == .command, event.keyCode == 2 {  // 'd'
      onToggleDashboard?()
      return true
    }

    // Cmd+N: new session with worktree
    if flags == .command, event.keyCode == 45 {  // 'n'
      onNewSessionWithWorktree?()
      return true
    }

    // Cmd+\: toggle sidebar
    if flags == .command, event.keyCode == 42 {  // '\'
      onToggleSidebar?()
      return true
    }

    // Cmd+E: toggle editor/inspector
    if flags == .command, event.keyCode == 14 {  // 'e'
      onToggleEditor?()
      return true
    }

    // Cmd+` : toggle floating quick terminal
    if flags == .command, event.keyCode == 50 {  // '`'
      onToggleQuickTerminal?()
      return true
    }

    // Cmd+F: find in the focused terminal (or the code editor)
    if flags == .command, event.keyCode == 3 {  // 'f'
      onFind?(.open)
      return true
    }

    // Cmd+G / Cmd+Shift+G: next / previous search match
    if flags == .command, event.keyCode == 5 {  // 'g'
      onFind?(.next)
      return true
    }
    if flags == [.command, .shift], event.keyCode == 5 {  // 'g'
      onFind?(.previous)
      return true
    }

    // Cmd+Shift+[ / Cmd+Shift+]: previous / next session tab
    if flags == [.command, .shift], event.keyCode == 33 {  // '['
      onSwitchAdjacentSession?(-1)
      return true
    }
    if flags == [.command, .shift], event.keyCode == 30 {  // ']'
      onSwitchAdjacentSession?(1)
      return true
    }

    // Cmd+Shift+V: push-to-talk voice transcription (start on key down)
    if flags == [.command, .shift], event.keyCode == 9 {  // 'v'
      if !event.isARepeat && !VoiceManager.shared.isListening {
        VoiceManager.shared.startListening()
      }
      return true
    }

    // Quick-terminal tab/split shortcuts, scoped to only fire while the
    // popup terminal itself is the key window.
    if DFQuickTerminal.shared.isFocused {
      // Option+T: new tab
      if flags == .option, event.keyCode == 17 {  // 't'
        onQuickTerminalNewTab?()
        return true
      }

      // Option+Shift+D: split horizontally (stacked)
      if flags == [.option, .shift], event.keyCode == 2 {  // 'd'
        onQuickTerminalSplitHorizontal?()
        return true
      }

      // Option+D: split vertically (side-by-side)
      if flags == .option, event.keyCode == 2 {  // 'd'
        onQuickTerminalSplitVertical?()
        return true
      }

      // Option+Shift+W: close the active tab (and every pane in it)
      if flags == [.option, .shift], event.keyCode == 13 {  // 'w'
        onQuickTerminalCloseTab?()
        return true
      }

      // Option+W: close the focused pane
      if flags == .option, event.keyCode == 13 {  // 'w'
        onQuickTerminalCloseFocusedPane?()
        return true
      }

      // Option+1 through Option+9: jump to terminal N
      if flags == .option {
        let digitKeyCodes: [UInt16: Int] = [
          18: 1, 19: 2, 20: 3, 21: 4, 23: 5,
          22: 6, 26: 7, 28: 8, 25: 9,
        ]
        if let terminalNum = digitKeyCodes[event.keyCode] {
          onQuickTerminalJumpTo?(terminalNum - 1)
          return true
        }
      }
    }

    // Cmd+1 through Cmd+9: switch to session N
    if flags == .command {
      let digitKeyCodes: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5,
        22: 6, 26: 7, 28: 8, 25: 9,
      ]
      if let sessionNum = digitKeyCodes[event.keyCode] {
        onSwitchSession?(sessionNum - 1)
        return true
      }
    }

    return false
  }

  /// Detect when Cmd or Shift is released while voice is listening — stop transcription.
  private func handleFlagsChanged(_ event: NSEvent) {
    guard VoiceManager.shared.isListening else { return }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    // If either Cmd or Shift was released, stop listening
    if !flags.contains(.command) || !flags.contains(.shift) {
      VoiceManager.shared.stopListening()
    }
  }
}
