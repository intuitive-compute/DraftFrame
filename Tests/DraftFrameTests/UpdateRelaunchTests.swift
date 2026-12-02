import XCTest

@testable import DraftFrameKit

/// Covers the detached relauncher that reopens the app after an update.
final class UpdateRelaunchTests: XCTestCase {

  private var dir: URL!
  private var relaunchers: [pid_t] = []

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("df-relaunch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    // The fake app never shows up as running, so the relauncher keeps
    // retrying; don't leave it behind.
    for pid in relaunchers { kill(pid, SIGKILL) }
    relaunchers = []
    try? FileManager.default.removeItem(at: dir)
  }

  /// A stand-in for `open` that records its arguments once it has been
  /// called more than `failures` times, and fails before that.
  private func makeOpener(failures: Int) throws -> (opener: String, log: URL) {
    let log = dir.appendingPathComponent("opened")
    let count = dir.appendingPathComponent("count")
    let script = dir.appendingPathComponent("opener.sh")
    let body = """
      #!/bin/sh
      echo x >> "\(count.path)"
      [ "$(wc -l < "\(count.path)")" -le \(failures) ] && exit 1
      echo "$@" > "\(log.path)"
      """
    try body.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: script.path)
    return (script.path, log)
  }

  private func spawn(waitingFor pid: Int32, appPath: String, opener: String) throws {
    let child = try XCTUnwrap(
      UpdateManager.spawnRelauncher(waitingFor: pid, appPath: appPath, opener: opener))
    relaunchers.append(child)
  }

  private func startSleeper() throws -> Process {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/sleep")
    proc.arguments = ["60"]
    try proc.run()
    return proc
  }

  private func waitForFile(_ url: URL, timeout: TimeInterval) -> String? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
    return nil
  }

  func testOpensAppOnlyAfterWatchedProcessExits() throws {
    let (opener, log) = try makeOpener(failures: 0)
    let sleeper = try startSleeper()
    defer { if sleeper.isRunning { sleeper.terminate() } }

    try spawn(
      waitingFor: sleeper.processIdentifier, appPath: "/Apps/My App.app", opener: opener)

    Thread.sleep(forTimeInterval: 0.5)
    XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))

    sleeper.terminate()
    sleeper.waitUntilExit()
    XCTAssertEqual(waitForFile(log, timeout: 15), "/Apps/My App.app")
  }

  func testPassesEnvironmentThrough() throws {
    let log = dir.appendingPathComponent("env")
    let script = dir.appendingPathComponent("env-opener.sh")
    try "#!/bin/sh\necho \"$HOME\" > \"\(log.path)\"\n"
      .write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: script.path)
    let sleeper = try startSleeper()
    sleeper.terminate()
    sleeper.waitUntilExit()

    try spawn(waitingFor: sleeper.processIdentifier, appPath: "/Apps/X.app", opener: script.path)
    XCTAssertEqual(waitForFile(log, timeout: 15), ProcessInfo.processInfo.environment["HOME"])
  }

  func testRetriesWhenOpenFails() throws {
    let (opener, log) = try makeOpener(failures: 2)
    let sleeper = try startSleeper()
    sleeper.terminate()
    sleeper.waitUntilExit()

    try spawn(
      waitingFor: sleeper.processIdentifier, appPath: "/Apps/DraftFrame.app", opener: opener)
    XCTAssertEqual(waitForFile(log, timeout: 15), "/Apps/DraftFrame.app")
  }
}
