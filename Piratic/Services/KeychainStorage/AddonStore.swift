//
//  AddonStore.swift
//  Piratic
//
//  The plugins the viewer added by a link (Settings › Integrations, docs/providers/addons.md).
//  The list is kept in the Keychain, the links may hold keys: iCloud carries it to the
//  viewer's other devices, `AccountRelay` to an Apple TV. What a plugin is asked and how is
//  in the `ProviderAddon` module.
//

import CoreModels
import Foundation
import Observation
import PiraticUI
import ProviderAddon
import Synchronization

private extension Key where Value == AddonList {
  static var addons: Key<AddonList> { .init(rawValue: AddonStore.place.key) }
}

@Observable
@MainActor
final class AddonStore {
  static let shared = AddonStore()

  /// Where the list is kept, for `AccountRelay`.
  nonisolated static let place = (service: "com.soda.kinopub.addons", key: "list")

  /// In the order they were added.
  private(set) var addons: [Addon] = []
  /// The Keychain did not answer (a locked device): the list is unknown, not empty.
  private(set) var isUnreadable = false

  /// The ones at work: none while the feature is switched off.
  var active: [Addon] { FeatureFlags.addonsByLink ? addons : [] }

  /// Their names by id, for a sentence about a source said off the main actor.
  private nonisolated static let names = Mutex<[String: String]>([:])
  nonisolated static func name(of id: String) -> String? { names.withLock { $0[id] } }

  private let storage: KeychainStorageImpl
  @ObservationIgnored private var list = AddonList()

  init(storage: KeychainStorageImpl = KeychainStorageImpl(service: AddonStore.place.service)) {
    self.storage = storage
    reload()
  }

  subscript(id: ProviderID) -> Addon? { addons.first { $0.id == id } }

  /// Follows the Keychain: another device may have added or removed one.
  func reload() {
    if let stored: AddonList = storage.object(for: .addons) {
      isUnreadable = false
      show(stored)
    } else {
      isUnreadable = !storage.isMissing(.addons)
      if !isUnreadable { show(AddonList()) }
    }
  }

  // MARK: Adding

  enum Check {
    case found(Addon)
    /// Why not, in words for the viewer.
    case refused(String)
  }

  /// Asks a pasted link what it is. Nothing is kept yet: the viewer sees it first.
  static func check(_ link: String) async -> Check {
    var host = ""
    do {
      let address = try AddonAddress(link)
      host = address.host
      NetworkDiagnostics.keepOutOfLog(address.requestPrefix)
      return .found(try await Addon.connect(to: link))
    } catch let error as AddonError {
      return .refused(words(for: error, host: host))
    } catch {
      return .refused(String(format: "Account_Error_Network".localized, host))
    }
  }

  static func words(for error: AddonError, host: String) -> String {
    switch error {
    case .badAddress: "Addons.error.address".localized
    case .insecureAddress: "Addons.error.insecure".localized
    case .notAddon, .noStream: "Addons.error.notAddon".localized
    case .needsSetup: "Addons.error.setup".localized
    case .nothingToUse: "Addons.error.nothing".localized
    case .http(let code): String(format: "Account_Error_HTTP".localized, host, code)
    }
  }

  /// Keeps a plugin the viewer agreed to. Returns why it could not, nil when it is there.
  func add(_ addon: Addon) -> String? {
    // The list as it is now, or adding one would lose those that could not be read.
    reload()
    guard !isUnreadable else { return "Account_Error_KeyNotSaved".localized }
    var new = list
    new.add(addon)
    guard storage.save(new, for: .addons) else { return "Account_Error_KeyNotSaved".localized }
    show(new)
    return nil
  }

  func remove(_ addon: Addon) {
    reload()
    guard !isUnreadable else { return }
    var new = list
    new.remove(addon)
    guard storage.save(new.items.isEmpty ? nil : new, for: .addons) else { return }
    show(new)
  }

  private func show(_ new: AddonList) {
    guard new != list else { return }
    list = new
    let before = addons
    addons = new.items.compactMap { $0.addon() }
    addons.forEach { NetworkDiagnostics.keepOutOfLog($0.address.requestPrefix) }
    // A removed one keeps its name while something still speaks of it.
    let current = addons.map { ($0.id.rawValue, $0.manifest.name) }
    Self.names.withLock { names in current.forEach { names[$0.0] = $0.1 } }
    // What still waited to be told to a plugin that left.
    for gone in before where self[gone.id] == nil { TrackerOutbox.shared.removeJobs(for: gone.id) }
  }

  // MARK: Between devices

  /// Both devices' plugins, when they first meet (`AccountRelay`).
  nonisolated static func merged(_ mine: Data, _ theirs: Data) -> Data {
    let decoder = JSONDecoder()
    guard let mine = try? decoder.decode(AddonList.self, from: mine),
          let theirs = try? decoder.decode(AddonList.self, from: theirs) else { return theirs }
    let all = mine.merged(with: theirs)
    return (try? JSONEncoder().encode(all)) ?? Data()
  }
}

// MARK: - Its words in Settings

extension Addon {
  struct Use: Hashable {
    let titleKey: String
    let symbol: String
  }

  /// What it is for, as Settings lists it.
  var uses: [Use] {
    [provider.map { _ in Use(titleKey: "Addons.plays", symbol: "play.rectangle") },
     tracker.map { _ in Use(titleKey: "Addons.tracks", symbol: "checkmark.circle") }].compactMap(\.self)
  }

  /// What its server gets to know, told before it is connected.
  var disclosure: String {
    let learns = tracker != nil ? "Addons.learns.watched" : "Addons.learns.opened"
    var text = String(format: learns.localized, address.host)
    if manifest.isAdult { text += " " + "Addons.adult".localized }
    return text
  }

  var about: String { manifest.about ?? "" }
}
