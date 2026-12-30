//
//  WatchStatsStore.swift
//  Piratic
//
//  **Where watch stats live and how they reach the viewer's other devices.**
//
//  Each device keeps its own `WatchStatsLedger`: in `UserDefaults` (the one place tvOS
//  keeps across launches — `Caches/` is purged) and, under its own key, in the iCloud
//  key-value store (`NSUbiquitousKeyValueStore`), which syncs between every device signed
//  in to the same Apple Account, Apple TV included. A device writes only its own key and
//  reads everyone else's, so no value ever has two writers and the totals are a plain sum.
//
//  The iCloud store needs the iCloud key-value capability. Without it the system keeps the
//  values on this device only and logs a warning; the local ledger still counts.
//
//  Writes are batched: during playback at most every few minutes, and when the player
//  closes. A `UserDefaults` write re-runs every view reading `@AppStorage`, so a write per
//  tick would redraw the page under the player.
//

import Foundation
import Observation
import OSLog
import PiraticLogging
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@Observable
@MainActor
final class WatchStatsStore {
  static let shared = WatchStatsStore()

  /// What this device has measured.
  private(set) var own: WatchStatsLedger
  /// The other devices' ledgers, by device id, as iCloud last delivered them.
  private(set) var others: [String: WatchStatsLedger] = [:]

  /// Everything, every device.
  var total: WatchStatsBucket {
    others.values.reduce(own.total) { $0 + $1.total }
  }

  /// TV channels, every device — not part of `total`.
  var liveTotal: WatchStatsBucket {
    others.values.reduce(own.live) { $0 + $1.live }
  }

  /// Trailers, every device — not part of `total`.
  var trailersTotal: WatchStatsBucket {
    others.values.reduce(own.trailers) { $0 + $1.trailers }
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let cloud: CloudKeyValueStore?
  @ObservationIgnored private var cloudReader: CloudKeyValueStore.Reader?
  @ObservationIgnored let deviceID: String
  @ObservationIgnored private var lastPersisted = Date.distantPast
  @ObservationIgnored private var hasUnsavedChanges = false
  @ObservationIgnored private var observers: [NSObjectProtocol] = []

  /// How long counted time may sit in memory during playback before it is written.
  static let persistInterval: TimeInterval = 5 * 60

  private static let ledgerKey = "watchStats.ledger.v1"
  private static let deviceIDKey = "watchStats.deviceID"
  nonisolated static let cloudKeyPrefix = "watchStats.v1."

  init(defaults: UserDefaults = .standard, cloud: CloudKeyValueStore? = .shared) {
    self.defaults = defaults
    self.cloud = cloud

    if let stored = defaults.string(forKey: Self.deviceIDKey) {
      deviceID = stored
    } else {
      deviceID = UUID().uuidString
      defaults.set(deviceID, forKey: Self.deviceIDKey)
    }

    var ledger = defaults.data(forKey: Self.ledgerKey)
      .flatMap { try? JSONDecoder().decode(WatchStatsLedger.self, from: $0) } ?? WatchStatsLedger()
    ledger.deviceName = Self.deviceName
    own = ledger

    // Picture in Picture and AirPlay keep counting with the app in the background; what
    // was counted so far is written as it goes there, in case it is not coming back.
#if canImport(UIKit)
    let leaving = UIApplication.didEnterBackgroundNotification
#elseif canImport(AppKit)
    let leaving = NSApplication.willTerminateNotification
#endif
    observers.append(NotificationCenter.default.addObserver(forName: leaving, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.flush()
        // The app may be stopped at any moment from here.
        self?.cloud?.flush()
      }
    })

    guard let cloud else { return }
    let device = deviceID
    cloudReader = cloud.reader(.prefix(Self.cloudKeyPrefix), isOn: { true }, decode: { Self.ledgers(in: $0, except: device) },
                               deliver: { [weak self] in if self?.others != $0 { self?.others = $0 } })
    // Asks iCloud for what changed while the app was not running; the notification above
    // brings the answer.
    cloud.synchronize()
    cloudReader?.read()
  }

  // MARK: - Counting

  /// Adds what the player measured. Kept in memory; written now if it has been a while,
  /// otherwise by the next `flush()`.
  func add(_ bucket: WatchStatsBucket, itemID: Int?, at date: Date = Date()) {
    guard !bucket.isEmpty else { return }
    own.add(bucket, itemID: itemID, at: date)
    hasUnsavedChanges = true
    if date.timeIntervalSince(lastPersisted) >= Self.persistInterval {
      flush()
    }
  }

  /// Time on a TV channel (`live`) or a trailer, kept apart from films and series.
  func addAside(_ bucket: WatchStatsBucket, live: Bool, at date: Date = Date()) {
    guard !bucket.isEmpty else { return }
    own.addAside(bucket, live: live, at: date)
    hasUnsavedChanges = true
    if date.timeIntervalSince(lastPersisted) >= Self.persistInterval {
      flush()
    }
  }

  /// Writes this device's ledger locally and to iCloud.
  func flush() {
    guard hasUnsavedChanges else { return }
    hasUnsavedChanges = false
    lastPersisted = Date()
    guard let data = try? JSONEncoder().encode(own) else { return }
    defaults.set(data, forKey: Self.ledgerKey)
    guard let cloud else { return }
    // The whole store is 1 MB for every device together; one ledger is a few KB a
    // year. Past a quarter of it, stay local rather than crowd the others out.
    guard data.count <= 256 * 1024 else {
      Logger.app.error("WatchStats: ledger is \(data.count) bytes, not syncing it")
      return
    }
    cloud.set(data, forKey: Self.cloudKeyPrefix + deviceID)
  }

  // MARK: - Other devices

  nonisolated private static func ledgers(in values: [String: Any], except own: String) -> [String: WatchStatsLedger] {
    var found: [String: WatchStatsLedger] = [:]
    for (key, value) in values {
      let device = String(key.dropFirst(cloudKeyPrefix.count))
      guard device != own, let data = value as? Data,
            let ledger = try? JSONDecoder().decode(WatchStatsLedger.self, from: data) else { continue }
      found[device] = ledger
    }
    return found
  }

  private static var deviceName: String {
#if os(tvOS)
    "tvOS"
#elseif os(macOS)
    "macOS"
#elseif os(visionOS)
    "visionOS"
#else
    "iOS"
#endif
  }
}
