//
//  PageArtStore.swift
//  Piratic
//
//  The logos and wide pictures the admin chose for studios, networks and collections (Sasha,
//  2027-01-02). They lie over what TMDB gives, wherever it is drawn, and never in its place: a
//  choice taken back shows TMDB's again. All of them are read at launch and on return to the
//  app, and kept for a launch without a network.
//

import Foundation
import Observation
import PiraticMetadata
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@Observable
@MainActor
final class PageArtStore {
  static let shared = PageArtStore()
  private static let storageKey = "pageArt.v1"
  /// Activation on the Mac fires on every window focus.
  private static let syncInterval: TimeInterval = 60

  private(set) var art: [String: PageArt]

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var observer: NSObjectProtocol?
  @ObservationIgnored private var lastSync: Date?
  /// A change made here while the list was on its way: that list is from before it.
  @ObservationIgnored private var changes = 0

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    art = defaults.data(forKey: Self.storageKey)
      .flatMap { try? JSONDecoder().decode([String: PageArt].self, from: $0) } ?? [:]
#if DEBUG
    // `-PIRATICPageArtChosen YES`: Lucasfilm with a picture, for a look at the page. Not kept.
    if UserDefaults.standard.bool(forKey: "PIRATICPageArtChosen") {
      art["company/1"] = PageArt(picture: PageArtFile(
        url: "https://image.tmdb.org/t/p/original/8BTsTfln4jlQrLXUBquXJ0ASQy9.jpg"))
    }
#endif
  }

  /// Whether this device may change them: it has the admin token.
  static var canEdit: Bool {
#if DEBUG
    if UserDefaults.standard.bool(forKey: "PIRATICPageArtFixture") { return true }
#endif
    return WorkerImageAdminTokenStore.isConfigured && AppContext.shared.metadataService.images.isConfigured
  }

  // MARK: What was chosen

  func logo(for subject: PageArtSubject) -> URL? { logo(for: [subject]) }
  func picture(for subject: PageArtSubject) -> URL? { picture(for: [subject]) }

  /// The first choice among the numbers one company goes under.
  func logo(for subjects: [PageArtSubject]) -> URL? {
    chosen(.logo, for: subjects).flatMap { Self.url($0, slot: .logo) }
  }

  func picture(for subjects: [PageArtSubject]) -> URL? {
    chosen(.picture, for: subjects).flatMap { Self.url($0, slot: .picture) }
  }

  func chosen(_ slot: PageArtSlot, for subjects: [PageArtSubject]) -> PageArtFile? {
    guard !art.isEmpty else { return nil }
    return subjects.lazy.compactMap { self.art[$0.key]?[slot] }.first
  }

  /// The file as the app asks for it: TMDB's at the width drawn, through our picture host.
  static func url(_ file: PageArtFile, slot: PageArtSlot) -> URL? {
#if os(tvOS)
    let wide = "w1920"
#else
    let wide = "w1280"
#endif
    // A logo's is the width TMDB's own ones are asked in, so a known file is not loaded twice.
    let sized = file.url.replacingOccurrences(of: "/t/p/original/", with: "/t/p/\(slot == .logo ? "w500" : wide)/")
    return TMDBImageURL.proxied(sized, proxyBase: AppContext.shared.metadataService.images.baseURL)
  }

  // MARK: Keeping up

  func start() {
    guard observer == nil else { return }
#if os(macOS)
    let name = NSApplication.didBecomeActiveNotification
#else
    let name = UIApplication.willEnterForegroundNotification
#endif
    observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
      Task { @MainActor in await PageArtStore.shared.sync() }
    }
    Task { await sync() }
  }

  private func sync() async {
    if let lastSync, Date().timeIntervalSince(lastSync) < Self.syncInterval { return }
#if DEBUG
    if UserDefaults.standard.bool(forKey: "PIRATICPageArtChosen") { return }
#endif
    guard let worker = AppContext.shared.metadataService.images.baseURL else { return }
    lastSync = Date()
    let before = changes
    guard let fresh = await PageArt.all(worker: worker), changes == before else { return }
    replace(fresh)
  }

  /// A choice just made here.
  func set(_ file: PageArtFile?, slot: PageArtSlot, for subjects: [PageArtSubject]) {
    changes += 1
    var art = art
    for subject in subjects {
      var page = art[subject.key] ?? PageArt()
      page[slot] = file
      art[subject.key] = page.isEmpty ? nil : page
    }
    replace(art)
  }

  private func replace(_ fresh: [String: PageArt]) {
    guard fresh != art else { return }
    art = fresh
#if DEBUG
    // A stand-in choice is not remembered.
    if UserDefaults.standard.bool(forKey: "PIRATICPageArtFixture") { return }
#endif
    defaults.set(try? JSONEncoder().encode(fresh), forKey: Self.storageKey)
  }
}

// MARK: - Companies

extension CatalogHub {
  /// What its logo and picture are kept under. A network that is a studio too has both numbers.
  var artSubjects: [PageArtSubject] {
    switch kind {
    case .company: [PageArtSubject(kind: .company, id: key)]
    case .network:
      [PageArtSubject(kind: .network, id: key)] + (studioKey.map { [PageArtSubject(kind: .company, id: $0)] } ?? [])
    case .genre, .theme, .country: []
    }
  }

  @MainActor var chosenLogoURL: URL? { PageArtStore.shared.logo(for: artSubjects) }
  @MainActor var chosenPictureURL: URL? { PageArtStore.shared.picture(for: artSubjects) }
}

extension ProductionCompany {
  /// With the logo chosen for it, if there is one.
  @MainActor func withChosenLogo(isNetwork: Bool) -> ProductionCompany {
    guard let logo = CatalogHub(company: self, isNetwork: isNetwork)?.chosenLogoURL else { return self }
    return ProductionCompany(name: name, logoURL: logo, originCountry: originCountry, tmdbID: tmdbID, studioID: studioID)
  }
}
