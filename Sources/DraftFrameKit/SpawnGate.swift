import Foundation

/// Keeps helper-process pipes out of the session shells.
///
/// Terminal sessions start with `forkpty`, which hands the child every file
/// descriptor the app has open. If a shell forks while a `git` helper's pipe
/// is open, the shell (and everything it launches) keeps the write end alive
/// long after git exits, so `readDataToEndOfFile()` never sees EOF and the
/// caller hangs for the life of that session. Git calls avoid pipes entirely
/// (see `CapturedProcess`); this covers the helpers that still need one.
///
/// Two things close the hole: every pipe is marked close-on-exec, and pipe
/// creation shares a lock with shell spawning so a fork can't land between
/// `pipe()` and the `fcntl` that sets the flag.
enum SpawnGate {
  private static let lock = NSLock()

  /// Run `body` with pipe creation held off. Wrap each `forkpty` spawn in it.
  static func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}

extension Pipe {
  /// A pipe whose ends don't survive `exec` in an unrelated child. `Process`
  /// still passes it to its own child: it dup2s the end onto stdin/stdout/
  /// stderr, and the duplicate doesn't carry the flag.
  static func closeOnExec() -> Pipe {
    SpawnGate.withLock {
      let pipe = Pipe()
      for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
      }
      return pipe
    }
  }
}
