import XCTest

@testable import DraftFrameKit

final class SpawnGateTests: XCTestCase {

  func testBothEndsAreCloseOnExec() {
    let pipe = Pipe.closeOnExec()
    for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
      let flags = fcntl(handle.fileDescriptor, F_GETFD)
      XCTAssertGreaterThanOrEqual(flags, 0)
      XCTAssertNotEqual(flags & FD_CLOEXEC, 0)
    }
  }

  /// The flag must not stop `Process` from handing the pipe to its own child.
  func testProcessStillWritesThroughThePipe() throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/echo")
    proc.arguments = ["hello"]
    let pipe = Pipe.closeOnExec()
    proc.standardOutput = pipe
    try proc.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    XCTAssertEqual(String(data: data, encoding: .utf8), "hello\n")
  }

  /// A child that execs while the pipe is open (as a session shell does) must
  /// not keep the write end alive: the reader has to reach EOF as soon as the
  /// app's own write end closes, not when that child exits.
  func testUnrelatedChildDoesNotHoldThePipeOpen() throws {
    let pipe = Pipe.closeOnExec()

    // Inherits every descriptor without close-on-exec, like forkpty + exec.
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("20"), nil]
    defer { for arg in argv { free(arg) } }
    XCTAssertEqual(posix_spawn(&pid, "/bin/sleep", nil, nil, argv, nil), 0)
    defer {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }

    try pipe.fileHandleForWriting.close()

    let reachedEOF = expectation(description: "reader reaches EOF")
    DispatchQueue.global().async {
      _ = pipe.fileHandleForReading.readDataToEndOfFile()
      reachedEOF.fulfill()
    }
    wait(for: [reachedEOF], timeout: 5)
  }
}
