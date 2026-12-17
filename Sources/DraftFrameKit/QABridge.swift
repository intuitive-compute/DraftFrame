import AppKit
import SwiftTerm

#if !DEBUG
  /// Release builds compile the QA bridge out entirely; this stub keeps the
  /// call sites (app delegate, persistence guards) building unchanged.
  public enum QABridge {
    public static let isQAMode = false
    public static func startIfEnabled(appDelegate: DFAppDelegate) {}
  }
#else

  /// Debug-only automation bridge for end-to-end QA. Compiled only into debug
  /// builds — release binaries contain none of this code (see the stub above).
  ///
  /// When the app is launched with `DRAFTFRAME_QA_SOCKET=<path>` in its
  /// environment, the bridge listens on a Unix domain socket at that path and
  /// answers one JSON request per connection: the client writes a single
  /// newline-terminated JSON object (`{"cmd": "...", ...params}`) and reads the
  /// JSON response until EOF. The `dfqa` CLI target is the intended client.
  ///
  /// The env-var gate means the bridge never runs for normal users — packaged
  /// builds don't set it, and there is no UI to turn it on.
  /// `@unchecked Sendable`: the mutable fields are written once during
  /// `start` (on the main thread, before the accept thread spawns) and only
  /// read afterwards; all command handling hops to the main actor.
  public final class QABridge: @unchecked Sendable {
    public static let shared = QABridge()

    private weak var appDelegate: DFAppDelegate?
    private var socketFD: Int32 = -1
    private var socketPath = ""

    private init() {}

    /// Whether the app is running under QA automation. Guards side effects
    /// that would leak QA state into the user's real app data (e.g. session
    /// persistence, which is shared with non-QA launches).
    public static var isQAMode: Bool {
      ProcessInfo.processInfo.environment["DRAFTFRAME_QA_SOCKET"]?.isEmpty == false
    }

    /// Start the bridge if `DRAFTFRAME_QA_SOCKET` is set. Call once the main
    /// window exists so handlers can reach the window controller.
    public static func startIfEnabled(appDelegate: DFAppDelegate) {
      guard let path = ProcessInfo.processInfo.environment["DRAFTFRAME_QA_SOCKET"],
        !path.isEmpty
      else { return }
      shared.start(path: path, appDelegate: appDelegate)
    }

    private func start(path: String, appDelegate: DFAppDelegate) {
      self.appDelegate = appDelegate
      socketPath = path
      unlink(path)

      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        NSLog("[QABridge] socket() failed: %d", errno)
        return
      }

      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      let pathBytes = Array(path.utf8)
      guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
        NSLog("[QABridge] socket path too long: %@", path)
        close(fd)
        return
      }
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: pathBytes)
      }

      let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
      let bindResult = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          bind(fd, sa, addrLen)
        }
      }
      guard bindResult == 0, listen(fd, 4) == 0 else {
        NSLog("[QABridge] bind/listen failed: %d", errno)
        close(fd)
        return
      }

      socketFD = fd
      // Terminal sessions fork PTY children; without CLOEXEC they'd inherit
      // this fd and keep client connections from ever seeing EOF.
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      NSLog("[QABridge] listening on %@", path)

      Thread.detachNewThread { [weak self] in
        self?.acceptLoop(fd: fd)
      }
    }

    private func acceptLoop(fd: Int32) {
      while true {
        let client = accept(fd, nil, nil)
        guard client >= 0 else {
          if errno == EBADF { return }  // socket closed
          continue
        }
        // Same CLOEXEC rationale as the listening fd: a session created while
        // this connection is open must not leak the fd into its PTY child.
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        serve(client: client)
        close(client)
      }
    }

    /// Read one newline-terminated JSON request, handle it on the main thread,
    /// write the JSON response. One request per connection.
    private func serve(client: Int32) {
      var data = Data()
      var buf = [UInt8](repeating: 0, count: 4096)
      while data.count < 1_048_576 {
        let n = read(client, &buf, buf.count)
        guard n > 0 else { break }
        data.append(contentsOf: buf[0..<n])
        if buf[0..<n].contains(0x0A) { break }
      }

      // Serialize the response inside the main.sync block so only Sendable
      // Data crosses back to the socket thread, not a [String: Any].
      var out: Data
      if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let cmd = obj["cmd"] as? String
      {
        out = DispatchQueue.main.sync {
          MainActor.assumeIsolated {
            let result = self.handle(cmd: cmd, params: obj)
            return (try? JSONSerialization.data(withJSONObject: result))
              ?? Data(#"{"ok":false,"error":"unencodable response"}"#.utf8)
          }
        }
      } else {
        out = Data(
          #"{"ok":false,"error":"invalid request: expected JSON with a \"cmd\" field"}"#.utf8)
      }
      // `send --enter` writes Enter a moment after the text. Hold the reply
      // (and with it the next command) until that Enter is out, so
      // back-to-back sends cannot interleave.
      if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        obj["cmd"] as? String == "send", obj["enter"] as? Bool == true
      {
        Thread.sleep(forTimeInterval: PromptSubmitter.Timing().enterDelay + 0.1)
      }
      out.append(0x0A)
      out.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
          let n = write(client, raw.baseAddress!.advanced(by: sent), raw.count - sent)
          guard n > 0 else { break }
          sent += n
        }
      }
    }

    // MARK: - Command dispatch (main thread)

    @MainActor
    private func handle(cmd: String, params: [String: Any]) -> [String: Any] {
      switch cmd {
      case "ping":
        return [
          "ok": true,
          "version": UpdateManager.currentVersion,
          "pid": Int(getpid()),
          "sessions": SessionManager.shared.sessions.count,
        ]

      case "sessions":
        return ["ok": true, "sessions": sessionList()]

      case "state":
        return appState()

      case "new-session":
        let name = params["name"] as? String
        let worktree = params["worktree"] as? String
        appDelegate?.windowController?.terminalPane.createNewSession(
          name: name, worktreePath: worktree)
        return ["ok": true, "sessions": sessionList()]

      case "select":
        guard let idx = params["index"] as? Int else {
          return ["ok": false, "error": "select requires \"index\""]
        }
        guard idx >= 0, idx < SessionManager.shared.sessions.count else {
          return ["ok": false, "error": "index out of range"]
        }
        SessionManager.shared.switchTo(index: idx)
        return ["ok": true]

      case "close-session":
        guard let idx = params["index"] as? Int else {
          return ["ok": false, "error": "close-session requires \"index\""]
        }
        guard idx >= 0, idx < SessionManager.shared.sessions.count else {
          return ["ok": false, "error": "index out of range"]
        }
        SessionManager.shared.closeSession(at: idx)
        return ["ok": true, "sessions": sessionList()]

      case "send":
        guard let text = params["text"] as? String else {
          return ["ok": false, "error": "send requires \"text\""]
        }
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        guard let tv = session.terminalView else {
          return ["ok": false, "error": "session has no terminal view"]
        }
        // Enter goes out as its own write, as a typed submission does; an
        // agent TUI reads "text\r" in one burst as a paste with a line break.
        if params["enter"] as? Bool ?? false {
          PromptSubmitter.typeThenEnter(text, write: { [weak tv] in tv?.send(txt: $0) })
        } else {
          tv.send(txt: text)
        }
        return ["ok": true]

      case "read":
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        guard let tv = session.terminalView else {
          return ["ok": false, "error": "session has no terminal view"]
        }
        let requested = params["lines"] as? Int
        return readBuffer(tv: tv, requestedLines: requested)

      case "select-all":
        // Selection can't be driven through the Edit menu when the QA
        // instance isn't the frontmost app (no first responder to route to).
        guard let tv = resolveSession(params)?.terminalView else {
          return ["ok": false, "error": "no such session"]
        }
        tv.selectAll()
        return ["ok": true]

      case "reply":
        // Same action as the context menu's Reply / Edit > Reply to Selection.
        guard let tv = resolveSession(params)?.terminalView else {
          return ["ok": false, "error": "no such session"]
        }
        guard tv.canReplyToSelection else {
          return [
            "ok": false, "error": "nothing to reply to (no selection, or no bracketed paste)",
          ]
        }
        tv.replyToSelection(nil)
        return ["ok": true]

      case "screenshot":
        guard let path = params["path"] as? String else {
          return ["ok": false, "error": "screenshot requires \"path\""]
        }
        let which = params["window"] as? String ?? "main"
        let method = params["method"] as? String ?? "pixels"
        return screenshot(to: path, window: which, method: method)

      case "menu":
        guard let titles = params["path"] as? [String], !titles.isEmpty else {
          return ["ok": false, "error": "menu requires \"path\" (array of menu titles)"]
        }
        return invokeMenu(titles: titles)

      case "open-project":
        guard let path = params["path"] as? String else {
          return ["ok": false, "error": "open-project requires \"path\""]
        }
        guard FileManager.default.fileExists(atPath: path) else {
          return ["ok": false, "error": "no such directory: \(path)"]
        }
        appDelegate?.windowController?.openProject(at: path)
        return ["ok": true]

      case "groups":
        return ["ok": true, "groups": groupList()]

      case "new-group":
        guard let name = params["name"] as? String else {
          return ["ok": false, "error": "new-group requires \"name\""]
        }
        let color =
          (params["color"] as? String).flatMap(SessionGrouping.color(fromHex:))
          ?? SessionGrouping.randomColors(count: 1)[0]
        SessionManager.shared.createGroup(name: name, color: color)
        return ["ok": true, "groups": groupList()]

      case "new-group-dialog":
        // Opens the same sheet as the bar's "+" button, for screenshots.
        appDelegate?.windowController?.sessionBar.presentNewGroupDialog()
        return ["ok": true]

      case "group-preset":
        switch params["name"] as? String {
        case "status": SessionManager.shared.applyStatusPreset()
        case "project": SessionManager.shared.applyProjectPreset()
        default: return ["ok": false, "error": "group-preset requires \"name\" status|project"]
        }
        return ["ok": true, "groups": groupList(), "sessions": sessionList()]

      case "move-to-group":
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        let groupName = params["group"] as? String
        let target = groupName.flatMap { n in SessionManager.shared.groups.first { $0.name == n } }
        if groupName != nil, target == nil {
          return ["ok": false, "error": "no such group"]
        }
        SessionManager.shared.move(sessionID: session.id, toGroup: target?.id)
        return ["ok": true, "groups": groupList(), "sessions": sessionList()]

      case "toggle-group":
        guard let name = params["group"] as? String,
          let group = SessionManager.shared.groups.first(where: { $0.name == name })
        else { return ["ok": false, "error": "no such group"] }
        SessionManager.shared.setGroup(id: group.id, collapsed: !group.isCollapsed)
        return ["ok": true, "groups": groupList()]

      case "move-group":
        guard let name = params["group"] as? String,
          let group = SessionManager.shared.groups.first(where: { $0.name == name })
        else { return ["ok": false, "error": "no such group"] }
        let to = (params["to"] as? Int) ?? (params["to"] as? String).flatMap { Int($0) }
        guard let to = to else {
          return ["ok": false, "error": "move-group requires \"to\" (group insertion index)"]
        }
        SessionManager.shared.moveGroup(id: group.id, to: to)
        return ["ok": true, "groups": groupList(), "sessions": sessionList()]

      case "delete-group":
        guard let name = params["group"] as? String,
          let group = SessionManager.shared.groups.first(where: { $0.name == name })
        else { return ["ok": false, "error": "no such group"] }
        SessionManager.shared.deleteGroup(id: group.id)
        return ["ok": true, "groups": groupList(), "sessions": sessionList()]

      case "tag":
        // Same toggle as the card menu's Tag items: adds the emoji, or
        // removes it when the session already carries it.
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        guard let emoji = params["emoji"] as? String else {
          return ["ok": false, "error": "tag requires \"emoji\""]
        }
        guard SessionManager.shared.toggleTag(emoji, sessionID: session.id) else {
          return [
            "ok": false,
            "error": "not a single emoji, or session already has \(SessionTags.maxTags) tags",
          ]
        }
        return ["ok": true, "tags": session.tags]

      case "clear-tags":
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        SessionManager.shared.clearTags(sessionID: session.id)
        return ["ok": true, "tags": session.tags]

      case "unread":
        // The card menu's "Mark as Unread" / "Mark as Read". With no "set"
        // it only reports the flag.
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        if let value = params["set"] {
          guard let unread = Self.boolParam(value) else {
            return ["ok": false, "error": "unread \"set\" must be on or off"]
          }
          SessionManager.shared.setUnread(unread, sessionID: session.id)
        }
        return [
          "ok": true, "unread": session.isUnread,
          "mainWindowKey": SessionManager.shared.isMainWindowKey,
        ]

      case "focus":
        // Bring the main window forward and make it key. A QA launch often
        // sits behind the terminal that started it, and what counts as
        // "being looked at" (the unread flag) depends on the key window.
        NSApp.activate(ignoringOtherApps: true)
        appDelegate?.windowController?.window?.makeKeyAndOrderFront(nil)
        return ["ok": true, "mainWindowKey": SessionManager.shared.isMainWindowKey]

      case "tag-picker":
        // Opens the same popover as the card menu's "Choose Emoji…".
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        appDelegate?.windowController?.sessionBar.presentTagPicker(for: session)
        return ["ok": true]

      case "dashboard-mode":
        guard let name = params["mode"] as? String else {
          return [
            "ok": false, "error": "dashboard-mode requires \"mode\" (grid|summary|graph|board)",
          ]
        }
        let mode: DFDashboard.Mode
        switch name {
        case "grid": mode = .grid
        case "summary": mode = .summary
        case "graph": mode = .graph
        case "board": mode = .board
        default: return ["ok": false, "error": "unknown mode: \(name)"]
        }
        guard let dashboard = appDelegate?.windowController?.dashboard else {
          return ["ok": false, "error": "no window"]
        }
        if mode == .graph, let idx = params["index"] as? Int,
          idx >= 0, idx < SessionManager.shared.sessions.count
        {
          dashboard.showGraph(for: SessionManager.shared.sessions[idx].id)
          return ["ok": true]
        }
        dashboard.setMode(mode)
        if dashboard.isHidden { dashboard.toggle() }
        return ["ok": true]

      case "find":
        // Drive a terminal find bar as the shortcuts would: open it, set
        // the term (incremental search), step, or close. "window" picks the
        // main window (default) or the quick terminal.
        let which = params["window"] as? String ?? "main"
        let bar: DFTerminalSearchBar
        switch which {
        case "main":
          guard let wc = appDelegate?.windowController else {
            return ["ok": false, "error": "no window"]
          }
          wc.findInTerminal(.open)
          bar = wc.terminalSearch
        case "quick":
          guard DFQuickTerminal.shared.isVisible else {
            return ["ok": false, "error": "quick terminal is not visible"]
          }
          DFQuickTerminal.shared.performFind(.open)
          bar = DFQuickTerminal.shared.searchBar
        default:
          return ["ok": false, "error": "window must be main|quick"]
        }
        if let text = params["text"] as? String {
          bar.setTerm(text)
        }
        switch params["direction"] as? String {
        case "next": bar.findNext()
        case "previous": bar.findPrevious()
        case nil: break
        default: return ["ok": false, "error": "direction must be next|previous"]
        }
        if params["close"] as? Bool == true {
          bar.hide()
        }
        var result: [String: Any] = [
          "ok": true, "open": bar.isOpen, "status": bar.statusText,
          "fieldFocused": bar.isFieldFocused,
        ]
        if let found = bar.lastFound { result["found"] = found }
        return result

      case "hook-event":
        // Inject a Claude Code hook event for a session as if the bridge
        // script had forwarded it, so status/transcript binding can be
        // exercised without editing the real ~/.claude/settings.json.
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        guard let name = params["name"] as? String else {
          return ["ok": false, "error": "hook-event requires \"name\" (e.g. Stop)"]
        }
        var payload: [String: Any] = [
          "hook_event_name": name,
          "session_id": params["sessionId"] as? String ?? "qa-\(session.id.uuidString.prefix(8))",
          "cwd": session.worktreePath ?? "",
        ]
        if let t = params["transcriptPath"] as? String { payload["transcript_path"] = t }
        if let t = params["notificationType"] as? String { payload["notification_type"] = t }
        if let t = params["source"] as? String { payload["source"] = t }
        if let t = params["reason"] as? String { payload["reason"] = t }
        // What the session is doing: a prompt, a tool call, a message.
        if let t = params["prompt"] as? String { payload["prompt"] = t }
        if let t = params["tool"] as? String { payload["tool_name"] = t }
        if let input = Self.jsonObjectParam(params["toolInput"]) { payload["tool_input"] = input }
        if let response = Self.jsonObjectParam(params["toolResponse"]) {
          payload["tool_response"] = response
        }
        if let t = params["message"] as? String {
          payload[name == "Stop" ? "last_assistant_message" : "message"] = t
        }
        var message: [String: Any] = ["tab": session.id.uuidString, "event": payload]
        if let ppid = params["ppid"] as? Int { message["ppid"] = ppid }
        guard let data = try? JSONSerialization.data(withJSONObject: message),
          let event = HookEvent.parse(data)
        else { return ["ok": false, "error": "could not build hook event"] }
        HookEventServer.shared.deliver(event)
        return ["ok": true, "transition": event.stateTransition?.rawValue ?? NSNull()]

      case "group-mode":
        // The session bar's Group By menu. With no "mode" it only reports.
        if let name = params["mode"] as? String {
          guard let mode = SessionGroupMode(rawValue: name) else {
            return ["ok": false, "error": "group-mode \"mode\" must be manual|status"]
          }
          SessionManager.shared.setGroupMode(mode)
        }
        return ["ok": true, "mode": SessionManager.shared.groupMode.rawValue]

      case "toggle-bucket":
        guard let name = params["bucket"] as? String, let bucket = SessionBucket(rawValue: name)
        else {
          return [
            "ok": false, "error": "toggle-bucket requires \"bucket\" needsYou|working|ready|done",
          ]
        }
        let collapsed = !SessionManager.shared.collapsedBuckets.contains(bucket)
        SessionManager.shared.setBucket(bucket, collapsed: collapsed)
        return ["ok": true, "bucket": bucket.rawValue, "collapsed": collapsed]

      case "done":
        // The card menu's "Mark as Done". With no "set" it only reports.
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        if let value = params["set"] {
          guard let done = Self.boolParam(value) else {
            return ["ok": false, "error": "done \"set\" must be on or off"]
          }
          SessionManager.shared.setMarkedDone(done, sessionID: session.id)
        }
        return ["ok": true, "done": session.isMarkedDone, "bucket": session.bucket.rawValue]

      case "session-detail":
        // Opens the detail panel: from the session's card in the bar, or
        // from its board card when the dashboard board is showing.
        guard let session = resolveSession(params), let wc = appDelegate?.windowController
        else { return ["ok": false, "error": "no such session"] }
        if !wc.dashboard.isHidden, wc.dashboard.mode == .board {
          guard wc.dashboard.presentBoardDetail(for: session.id) else {
            return ["ok": false, "error": "session has no card on the board"]
          }
        } else {
          wc.sessionBar.presentDetail(for: session)
        }
        return ["ok": true]

      case "pr-config":
        // Read or set the PR automation toggles for a session's worktree
        // (the sidebar's Auto-fix CI / Auto-merge / Auto-archive rows), then
        // poll right away so the change is acted on without the 30s wait.
        guard let session = resolveSession(params) else {
          return ["ok": false, "error": "no such session"]
        }
        guard let path = PRMonitor.effectivePath(for: session) else {
          return ["ok": false, "error": "session has no worktree path"]
        }
        var config = PRMonitor.shared.config(for: path)
        let before = config
        if let v = Self.boolParam(params["autoFix"]) { config.autoFix = v }
        if let v = Self.boolParam(params["autoMerge"]) { config.autoMerge = v }
        if let v = Self.boolParam(params["autoArchive"]) { config.autoArchive = v }
        if config != before { PRMonitor.shared.setConfig(config, for: path) }
        PRMonitor.shared.refreshNow(sessionID: session.id)
        var result: [String: Any] = [
          "ok": true,
          "autoFix": config.autoFix,
          "autoMerge": config.autoMerge,
          "autoArchive": config.autoArchive,
          "autoFixPending": PRMonitor.shared.hasPendingAutoFix(sessionID: session.id),
          "hasUnsentDraft": session.hasUnsentDraft,
        ]
        if let status = PRMonitor.shared.status(for: session.id) {
          result["pr"] = [
            "number": status.number, "rollup": status.rollup.rawValue,
            "headCommit": status.headCommit ?? NSNull(),
          ]
        }
        return result

      case "hooks-status":
        return [
          "ok": true,
          "enabled": AppSettings.claudeHooksEnabled,
          "installed": ClaudeHooks.status().isInstalled,
          "listening": HookEventServer.shared.isListening,
          "socketPath": HookEventServer.shared.socketPath ?? NSNull(),
          "eventCount": HookEventServer.shared.eventCount,
          "report": ClaudeHooksSettings.healthReport(),
        ]

      case "quit":
        DispatchQueue.main.async { NSApp.terminate(nil) }
        return ["ok": true]

      default:
        return ["ok": false, "error": "unknown cmd: \(cmd)"]
      }
    }

    // MARK: - Helpers

    /// CLI options arrive as strings ("on", "true"); raw JSON may send a Bool.
    private static func boolParam(_ value: Any?) -> Bool? {
      if let b = value as? Bool { return b }
      switch (value as? String)?.lowercased() {
      case "on", "true", "yes", "1": return true
      case "off", "false", "no", "0": return false
      default: return nil
      }
    }

    /// A JSON object given either as one (raw requests) or as a string of
    /// JSON (CLI options).
    private static func jsonObjectParam(_ value: Any?) -> [String: Any]? {
      if let obj = value as? [String: Any] { return obj }
      guard let text = value as? String else { return nil }
      return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    @MainActor private func resolveSession(_ params: [String: Any]) -> Session? {
      let mgr = SessionManager.shared
      if let idx = params["index"] as? Int {
        guard idx >= 0, idx < mgr.sessions.count else { return nil }
        return mgr.sessions[idx]
      }
      return mgr.activeSession
    }

    @MainActor private func groupList() -> [[String: Any]] {
      let mgr = SessionManager.shared
      return mgr.groups.map { g in
        [
          "id": g.id.uuidString,
          "name": g.name,
          "color": SessionGrouping.hexString(g.color),
          "collapsed": g.isCollapsed,
          "sessions": mgr.sessions(in: g).map(\.name),
        ]
      }
    }

    @MainActor private func sessionList() -> [[String: Any]] {
      let mgr = SessionManager.shared
      return mgr.sessions.enumerated().map { i, s in
        [
          "index": i,
          "id": s.id.uuidString,
          "name": s.name,
          "displayName": s.displayName,
          "agent": s.agent.rawValue,
          "state": s.state.rawValue,
          "model": s.model,
          "cost": s.cost,
          "contextTokens": s.contextTokens,
          "maxContextTokens": s.maxContextTokens,
          "worktreePath": s.worktreePath ?? NSNull(),
          "agentSessionId": s.agentSessionId ?? NSNull(),
          "hookDriven": s.isHookDriven,
          "group": s.groupID.flatMap { mgr.group(withID: $0)?.name } ?? NSNull(),
          "tags": s.tags,
          "unread": s.isUnread,
          "active": i == mgr.activeSessionIndex,
          "bucket": s.bucket.rawValue,
          "done": s.isMarkedDone,
          "summary": SessionStatusText.plainSummary(for: s),
          "elapsed": SessionStatusText.elapsed(for: s),
          "lastPrompt": s.activity.lastPrompt ?? NSNull(),
          "activity": s.activity.activityLabel ?? NSNull(),
          "need": s.activity.need.map { ["kind": $0.kind.rawValue, "text": $0.text] }
            ?? NSNull(),
          "closingMessage": s.closingMessage ?? NSNull(),
          "steps": s.activity.tasks.items.map {
            ["id": $0.id, "title": $0.title, "status": $0.status.rawValue]
          },
        ]
      }
    }

    @MainActor private func appState() -> [String: Any] {
      let mgr = SessionManager.shared
      var state: [String: Any] = [
        "ok": true,
        "sessionCount": mgr.sessions.count,
        "activeIndex": mgr.activeSessionIndex,
        "quickTerminalVisible": DFQuickTerminal.shared.isVisible,
        "windowCount": NSApp.windows.filter { $0.isVisible }.count,
        "groupMode": mgr.groupMode.rawValue,
        "bucketSummary": mgr.bucketCountSummary,
      ]
      if let wc = appDelegate?.windowController {
        state["dashboardVisible"] = !wc.dashboard.isHidden
        state["dashboardMode"] = wc.dashboard.mode.name
        if let frame = wc.window?.frame {
          state["windowFrame"] = [
            "x": frame.origin.x, "y": frame.origin.y,
            "w": frame.size.width, "h": frame.size.height,
          ]
        }
      }
      return state
    }

    /// Text of the session's visible terminal screen — what a human QA would
    /// see. `ClaudeTerminalView` pins the viewport to the live screen, so this
    /// tracks program output. `requestedLines` keeps only the last N rows.
    @MainActor private func readBuffer(tv: ClaudeTerminalView, requestedLines: Int?)
      -> [String: Any]
    {
      let term = tv.getTerminal()
      var lines: [String] = []
      for row in 0..<term.rows {
        // Never-written cells render as literal NULs. The TUI leaves them
        // between words too, so map them to spaces rather than deleting them.
        var text =
          term.getLine(row: row)?.translateToString(trimRight: true)
          .replacingOccurrences(of: "\u{0000}", with: " ") ?? ""
        while text.hasSuffix(" ") { text.removeLast() }
        lines.append(text)
      }
      // Drop trailing blank lines — the live screen is usually mostly empty.
      while let last = lines.last, last.isEmpty { lines.removeLast() }
      if let want = requestedLines, want > 0, lines.count > want {
        lines.removeFirst(lines.count - want)
      }
      return [
        "ok": true,
        "text": lines.joined(separator: "\n"),
        "rows": term.rows,
        "cols": term.cols,
      ]
    }

    /// Capture a window's actual pixels into a PNG via CGWindowListCreateImage.
    /// Capturing our own process's windows needs no screen-recording permission,
    /// and unlike `cacheDisplay` it includes SwiftTerm's terminal rendering.
    /// `method` is "pixels" (default) or "cache": the latter renders the view
    /// hierarchy with `cacheDisplay`, which misses SwiftTerm's terminal but
    /// works when the window-list capture comes back blank (some display
    /// configurations) and is fine for AppKit-only chrome like the dashboard.
    @MainActor private func screenshot(
      to path: String, window which: String, method: String = "pixels"
    ) -> [String: Any] {
      let win: NSWindow?
      switch which {
      case "quick":
        win = DFQuickTerminal.shared.qaWindow
      case "key":
        win = NSApp.keyWindow
      case "sheet":
        win = appDelegate?.windowController?.window?.attachedSheet
      case "popover":
        // Popovers (tag picker, session detail) live in their own window.
        win = NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") }
      default:
        win = appDelegate?.windowController?.window
      }
      guard let window = win else {
        return ["ok": false, "error": "window \"\(which)\" not available"]
      }
      let rep: NSBitmapImageRep
      if method == "cache" {
        guard let view = window.contentView,
          let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
          return ["ok": false, "error": "could not cache window content"]
        }
        view.cacheDisplay(in: view.bounds, to: cached)
        rep = cached
      } else {
        guard
          let cgImage = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(window.windowNumber),
            [.boundsIgnoreFraming, .bestResolution])
        else {
          return ["ok": false, "error": "could not capture window"]
        }
        rep = NSBitmapImageRep(cgImage: cgImage)
      }
      guard let png = rep.representation(using: .png, properties: [:]) else {
        return ["ok": false, "error": "could not encode PNG"]
      }
      do {
        try png.write(to: URL(fileURLWithPath: path))
      } catch {
        return ["ok": false, "error": "write failed: \(error.localizedDescription)"]
      }
      return [
        "ok": true, "path": path,
        "width": rep.pixelsWide, "height": rep.pixelsHigh,
      ]
    }

    /// Find a menu item by its title path (e.g. ["View", "Toggle Dashboard"])
    /// and perform its action. The action fires asynchronously so an item that
    /// opens a modal (About, alerts) can't deadlock the bridge's reply.
    @MainActor private func invokeMenu(titles: [String]) -> [String: Any] {
      guard var menu = NSApp.mainMenu else {
        return ["ok": false, "error": "no main menu"]
      }
      var item: NSMenuItem?
      for (i, title) in titles.enumerated() {
        // Top-level items carry no title of their own; match the submenu's
        // title too (e.g. the "View" in ["View", "Toggle Dashboard"]).
        guard
          let found = menu.items.first(where: {
            $0.title == title || $0.submenu?.title == title || $0.title.hasPrefix(title)
          })
        else {
          return [
            "ok": false, "error": "menu item not found: \(titles[0...i].joined(separator: " > "))",
          ]
        }
        if i == titles.count - 1 {
          item = found
        } else if let sub = found.submenu {
          menu = sub
        } else {
          return ["ok": false, "error": "\(title) has no submenu"]
        }
      }
      guard let target = item, let action = target.action else {
        return ["ok": false, "error": "menu item has no action"]
      }
      DispatchQueue.main.async {
        NSApp.sendAction(action, to: target.target, from: target)
      }
      return ["ok": true, "invoked": target.title]
    }
  }

#endif
