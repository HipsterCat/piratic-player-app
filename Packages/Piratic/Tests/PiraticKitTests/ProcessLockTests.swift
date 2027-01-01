import Foundation
import Testing
@testable import PiraticKit

@Suite struct ProcessLockTests {
  private let file = FileManager.default.temporaryDirectory.appending(path: "lock-\(UUID().uuidString)")

  @Test func oneHolderAtATime() async throws {
    defer { try? FileManager.default.removeItem(at: file) }
    let lock = ProcessLock(file: file)
    guard case .held(let hold) = await lock.acquire(timeout: .zero) else { Issue.record("not free"); return }
    guard case .busy = await ProcessLock(file: file).acquire(timeout: .milliseconds(200)) else {
      Issue.record("held twice"); return
    }
    hold.release()
    guard case .held = await lock.acquire(timeout: .zero) else { Issue.record("not let go"); return }
  }

#if os(macOS)
  /// The holder is another process and is killed: no clean-up of its own runs.
  @Test func aKilledHolderLetsGo() async throws {
    defer { try? FileManager.default.removeItem(at: file) }
    let holder = Process()
    holder.executableURL = URL(filePath: "/usr/bin/perl")
    holder.arguments = ["-e", """
      use Fcntl ':flock'; $| = 1; open(my $f, '>>', $ARGV[0]) or die; flock($f, LOCK_EX) or die;
      print "held\\n"; sleep 60;
      """, file.path(percentEncoded: false)]
    let output = Pipe()
    holder.standardOutput = output
    try holder.run()
    _ = output.fileHandleForReading.availableData
    let lock = ProcessLock(file: file)
    guard case .busy = await lock.acquire(timeout: .milliseconds(200)) else {
      kill(holder.processIdentifier, SIGKILL)
      Issue.record("taken from a living holder"); return
    }
    async let waiting = lock.acquire(timeout: .seconds(20))
    try await Task.sleep(for: .milliseconds(150))
    kill(holder.processIdentifier, SIGKILL)
    guard case .held = await waiting else { Issue.record("still held by a dead process"); return }
  }
#endif

  @Test func noPlaceForTheFileIsNotAHolder() async {
    guard case .unavailable = await ProcessLock(file: URL(filePath: "/nowhere/at/all")).acquire(timeout: .seconds(5)) else {
      Issue.record("waited for nothing"); return
    }
  }
}
