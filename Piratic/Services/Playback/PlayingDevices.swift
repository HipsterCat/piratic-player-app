//
//  PlayingDevices.swift
//  Piratic
//

import Foundation
import PiraticLogging
import OSLog

/// **Which of the viewer's devices is playing Kinopub right now**, so downloads on another
/// one wait (`DownloadsCenter`): Kinopub's CDN refused the iPad every link while the Mac was
/// downloading with the same account (Sasha, 2026-12-23: «чтобы он понимал что я играю щас с
/// айпада»). `TrackPreferenceStore`'s shape: each device writes its own iCloud key and reads
/// the others'; the switch is the one in Settings.
///
/// A mark expires by itself. A device that was switched off, crashed or lost the network
/// mid-episode never takes its mark back, and downloads elsewhere must not wait for ever.
@MainActor
final class PlayingDevices {
  static let shared = PlayingDevices(cloud: .shared)

  struct Mark: Codable, Equatable, Sendable {
    /// The class of device as the system names it: "iPad", "Apple TV".
    var device: String
    /// Last seen playing.
    var date: Date
  }

  nonisolated static let cloudKeyPrefix = "nowPlaying.v1."
  /// How often a playing device says so again.
  nonisolated static let beatInterval: TimeInterval = 5 * 60
  /// Two missed beats, and time for iCloud to deliver one.
  nonisolated static let lifetime: TimeInterval = 12 * 60
  /// A reload or the next episode ends one stream and begins another at once.
  private static let endGrace: Duration = .seconds(10)

  /// The other device playing now, the last one seen. Nil when none is.
  private(set) var elsewhere: Mark? {
    didSet { if elsewhere != oldValue { onChange?() } }
  }
  /// `DownloadsCenter` listens here; it is the only one.
  var onChange: (() -> Void)?

  private let cloud: CloudKeyValueStore
  private var reader: CloudKeyValueStore.Reader?
  private var marks: [String: Mark] = [:]
  private let deviceID: String
  private var isEnabled: Bool
  private var beating: Task<Void, Never>?
  private var ending: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var lastBeat: Date?

  private init(cloud: CloudKeyValueStore) {
    self.cloud = cloud
    deviceID = CloudDevice.id(in: .standard)
    isEnabled = CloudDevice.isSyncEnabled(in: .standard)
    reader = cloud.reader(.prefix(Self.cloudKeyPrefix), isOn: { true }, decode: { Self.marks(in: $0) },
                          deliver: { [weak self] in
                            self?.marks = $0
                            self?.look()
                          })
    // Left behind by a launch that ended mid-episode.
    if isEnabled { cloud.removeObject(forKey: Self.cloudKeyPrefix + deviceID) }
    if isEnabled { reader?.read() }
#if DEBUG
    pretendElsewhere()
#endif
  }

#if DEBUG
  /// `-PIRATICPlayingElsewhere iPad`, with `-PIRATICPlayingElsewhereAfter 10` and
  /// `-PIRATICPlayingElsewhereFor 60` in seconds: another device starts and stops playing,
  /// for checking the downloads' wait without a second device.
  private func pretendElsewhere() {
    let defaults = UserDefaults.standard
    guard let device = defaults.string(forKey: "PIRATICPlayingElsewhere") else { return }
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(defaults.double(forKey: "PIRATICPlayingElsewhereAfter")))
      self.elsewhere = Mark(device: device, date: Date())
      let length = defaults.double(forKey: "PIRATICPlayingElsewhereFor")
      guard length > 0 else { return }
      try? await Task.sleep(for: .seconds(length))
      self.elsewhere = nil
    }
  }
#endif

  // MARK: - This device

  /// A Kinopub stream is being opened. Said before the first frame: the other device has to
  /// stop downloading for this one to get its links. `isPlaying` is asked before each
  /// further beat, so a film left on pause lets downloads go on.
  func begin(isPlaying: @escaping @MainActor () -> Bool) {
    ending?.cancel()
    ending = nil
    if lastBeat.map({ Date().timeIntervalSince($0) >= Self.beatInterval }) ?? true { beat() }
    beating?.cancel()
    beating = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        guard !Task.isCancelled, let self else { return }
        guard isPlaying(), let lastBeat = self.lastBeat,
              Date().timeIntervalSince(lastBeat) >= Self.beatInterval else { continue }
        self.beat()
      }
    }
  }

  /// The player let the stream go.
  func end() {
    guard beating != nil else { return }
    beating?.cancel()
    beating = nil
    ending?.cancel()
    ending = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.endGrace)
      guard !Task.isCancelled, let self else { return }
      self.lastBeat = nil
      self.cloud.removeObject(forKey: Self.cloudKeyPrefix + self.deviceID)
      self.cloud.synchronize()
    }
  }

  private func beat() {
    lastBeat = Date()
    guard isEnabled, let data = try? JSONEncoder().encode(Mark(device: DeviceIdentity.modelFamily, date: Date())) else { return }
    cloud.set(data, forKey: Self.cloudKeyPrefix + deviceID)
    cloud.synchronize()
  }

  // MARK: - The others

  /// The switch in Settings › Account (`SettingsCloudSync`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    isEnabled = enabled
    if !enabled { cloud.removeObject(forKey: Self.cloudKeyPrefix + deviceID) }
    if enabled { reader?.read() } else { look() }
  }

  nonisolated private static func marks(in values: [String: Any]) -> [String: Mark] {
    var marks: [String: Mark] = [:]
    for (key, value) in values {
      guard let data = value as? Data, let mark = try? JSONDecoder().decode(Mark.self, from: data) else { continue }
      marks[String(key.dropFirst(cloudKeyPrefix.count))] = mark
    }
    return marks
  }

  /// Which of `marks` is alive now.
  private func look() {
    expiry?.cancel()
    expiry = nil
    guard isEnabled else {
      elsewhere = nil
      return
    }
    let current = Self.current(among: marks, except: deviceID)
    if current?.device != elsewhere?.device {
      Logger.app.info("[DOWNLOADS] playing elsewhere: \(current?.device ?? "-", privacy: .public)")
    }
    if elsewhere != current { elsewhere = current }
    guard let current else { return }
    let left = max(1, current.date.addingTimeInterval(Self.lifetime).timeIntervalSinceNow)
    expiry = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(left))
      guard !Task.isCancelled else { return }
      self?.look()
    }
  }

  /// The latest live mark of the other devices. One from the future (a wrong clock) is as
  /// dead as an old one, or it would hold downloads until that time came.
  nonisolated static func current(among marks: [String: Mark], except own: String, now: Date = Date()) -> Mark? {
    marks.filter { $0.key != own && abs(now.timeIntervalSince($0.value.date)) < lifetime }
      .values.max { $0.date < $1.date }
  }
}
