import XCTest

@testable import DraftFrameKit

final class CapturedProcessTests: XCTestCase {

  func testCapturesStdoutAndExitStatus() throws {
    let out = try CapturedProcess.run("/bin/sh", ["-c", "printf ' hello \\n'; exit 3"])
    XCTAssertEqual(out.status, 3)
    XCTAssertFalse(out.succeeded)
    XCTAssertEqual(out.text, "hello")
    XCTAssertTrue(out.stderr.isEmpty)
  }

  func testCapturesStderrOnlyWhenAsked() throws {
    let script = "echo out; echo err 1>&2"
    let quiet = try CapturedProcess.run("/bin/sh", ["-c", script])
    XCTAssertEqual(quiet.text, "out")
    XCTAssertEqual(quiet.errorText, "")

    let loud = try CapturedProcess.run("/bin/sh", ["-c", script], captureStderr: true)
    XCTAssertEqual(loud.text, "out")
    XCTAssertEqual(loud.errorText, "err\n")
  }

  /// Output far past a pipe's 64KB buffer must come back whole.
  func testCapturesLargeOutput() throws {
    let out = try CapturedProcess.run(
      "/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' 'x'"])
    XCTAssertTrue(out.succeeded)
    XCTAssertEqual(out.stdout.count, 300_000)
  }

  /// The failure this type exists to prevent: a long-lived process holding
  /// the output handle open (as a forked session shell does) must not keep
  /// the caller waiting once the command itself has exited.
  func testReturnsWhileABackgroundChildStillHoldsTheOutputOpen() throws {
    let started = Date()
    let out = try CapturedProcess.run("/bin/sh", ["-c", "sleep 20 & echo done"])
    XCTAssertEqual(out.text, "done")
    XCTAssertLessThan(Date().timeIntervalSince(started), 10)
  }

  func testRunsInGivenDirectoryWithGivenEnvironment() throws {
    let out = try CapturedProcess.run(
      "/bin/sh", ["-c", "pwd -P; echo $DF_TEST_VALUE"],
      environment: ["DF_TEST_VALUE": "seven"], currentDirectory: "/usr")
    XCTAssertEqual(out.text, "/usr\nseven")
  }

  func testThrowsWhenExecutableIsMissing() {
    XCTAssertThrowsError(try CapturedProcess.run("/nonexistent/df-no-such-binary", []))
  }

  func testLeavesNoCaptureFilesBehind() throws {
    let tmp = FileManager.default.temporaryDirectory.path
    func captureFiles() -> [String] {
      ((try? FileManager.default.contentsOfDirectory(atPath: tmp)) ?? [])
        .filter { $0.hasPrefix("draftframe-capture-") }
    }
    let before = Set(captureFiles())
    _ = try CapturedProcess.run("/bin/sh", ["-c", "echo a; echo b 1>&2"], captureStderr: true)
    XCTAssertTrue(Set(captureFiles()).subtracting(before).isEmpty)
  }
}
