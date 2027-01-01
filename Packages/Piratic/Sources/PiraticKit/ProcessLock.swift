import Foundation
import Synchronization

/// One holder at a time among the processes of this user: the installed app in its sandbox and
/// one run from Xcode are two. The system lets go of it when the holder's process ends, however
/// it ends.
public struct ProcessLock: Sendable {
  public final class Hold: Sendable {
    private let descriptor: Mutex<Int32?>
    fileprivate init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }
    deinit { release() }

    public func release() {
      descriptor.withLock { open in
        if let open { close(open) }
        open = nil
      }
    }
  }

  public enum Outcome: Sendable {
    case held(Hold)
    /// Another holder kept it for the whole wait.
    case busy
    /// The file can't be opened at all: there is nothing to wait for.
    case unavailable
  }

  private let file: URL?

  public init(file: URL?) { self.file = file }

#if os(macOS)
  /// A file in this user's cache folder under `/var/folders`. A sandboxed app gets the same one,
  /// unlike its temporary folder, and no other app's data is touched, which macOS would ask about.
  public init(name: String, appID: String) {
    var path = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count) > 0 else { file = nil; return }
    var folder = URL(filePath: path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) },
                     directoryHint: .isDirectory)
    // In a sandbox the answer already ends with the app's own id.
    if folder.lastPathComponent != appID { folder.append(path: appID, directoryHint: .isDirectory) }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    file = folder.appending(path: name)
  }
#endif

  public func acquire(timeout: Duration, poll: Duration = .milliseconds(100)) async -> Outcome {
    guard let file else { return .unavailable }
    let descriptor = open(file.path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return .unavailable }
    let hold = Hold(descriptor)
    let deadline = ContinuousClock.now + timeout
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK || errno == EINTR else { return .unavailable }
      guard ContinuousClock.now < deadline, (try? await Task.sleep(for: poll)) != nil else { return .busy }
    }
    return .held(hold)
  }
}
