import Foundation

/// Runs a short-lived subprocess and captures its output through temporary
/// files instead of pipes.
///
/// Session terminals are started with `forkpty`, and a forked child inherits
/// every descriptor open in the app at that instant. A pipe that happens to
/// be open then leaks its write end into a login shell that lives for days,
/// so the reader never sees end-of-file and blocks forever, taking its queue
/// with it (the sidebar's worktree listing froze this way). A leaked handle
/// to a regular file is harmless: the output is read back after the process
/// exits, with nothing waiting on end-of-file. Files also have no buffer
/// limit, so large output cannot stall the child.
enum CapturedProcess {
  struct Output {
    let status: Int32
    let stdout: Data
    let stderr: Data

    var succeeded: Bool { status == 0 }

    /// Standard output as text with surrounding whitespace trimmed.
    var text: String {
      String(data: stdout, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Standard error as text, untrimmed. Empty unless stderr was captured.
    var errorText: String { String(data: stderr, encoding: .utf8) ?? "" }
  }

  /// Run `executable` to completion. Standard output is always captured;
  /// standard error only when `captureStderr` is set (discarded otherwise).
  /// Throws when the process cannot be launched.
  static func run(
    _ executable: String, _ arguments: [String],
    environment: [String: String]? = nil, currentDirectory: String? = nil,
    captureStderr: Bool = false
  ) throws -> Output {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    if let environment = environment { proc.environment = environment }
    if let dir = currentDirectory { proc.currentDirectoryURL = URL(fileURLWithPath: dir) }

    let out = try Capture()
    defer { out.discard() }
    proc.standardOutput = out.handle

    var err: Capture?
    if captureStderr {
      let capture = try Capture()
      err = capture
      proc.standardError = capture.handle
    } else {
      proc.standardError = FileHandle.nullDevice
    }
    defer { err?.discard() }

    try proc.run()
    proc.waitUntilExit()
    return Output(
      status: proc.terminationStatus, stdout: out.contents(), stderr: err?.contents() ?? Data())
  }

  /// One temporary capture file and the handle the child writes through.
  private final class Capture {
    let url: URL
    let handle: FileHandle

    init() throws {
      url = FileManager.default.temporaryDirectory
        .appendingPathComponent("draftframe-capture-\(UUID().uuidString)")
      guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      handle = try FileHandle(forWritingTo: url)
    }

    func contents() -> Data {
      (try? Data(contentsOf: url)) ?? Data()
    }

    func discard() {
      try? handle.close()
      try? FileManager.default.removeItem(at: url)
    }
  }
}
