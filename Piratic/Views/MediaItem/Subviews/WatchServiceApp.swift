#if os(tvOS)
//
//  WatchServiceApp.swift
//  Piratic
//
//  Leaves for a service's own app on Apple TV, or for its page in the App Store.
//

import PiraticMetadata
import UIKit

/// A service's own app on Apple TV, which has no browser (`TVServiceApp`). In order: JustWatch's
/// link into the app, the title's web page where the app takes its site's links, the app itself
/// by its bundle id, its scheme, and for an app that is not there its page in the App Store,
/// where the system's own download button is (StoreKit's product sheet does not exist on tvOS). Only a
/// service with no Apple TV app is left without a way in.
enum WatchServiceApp {
  /// Whether a press on the service leads anywhere.
  static func leads(_ offer: WatchOffer) -> Bool {
    offer.tvos != nil || TVServiceApp.find(name: offer.provider.name, page: offer.url) != nil
  }

  @MainActor static func open(_ offer: WatchOffer, kinopoisk: Int? = nil) async -> Bool {
    if let link = offer.tvos, await UIApplication.shared.open(link) { return true }
    guard let app = TVServiceApp.find(name: offer.provider.name, page: offer.url) else {
      guard let page = offer.url else { return false }
      return await claimed(page)
    }
    // Кинопоиск's app knows a film by its number, not by the online cinema's own hash.
    let page = app.bundleID == TVServiceApp.kinopoisk.bundleID ? kinopoisk.flatMap { kinopoiskPageURL($0) } : nil
    return await open(app, page: page ?? offer.url)
  }

  /// The source of a score.
  @discardableResult
  @MainActor static func open(_ score: RatingSources.Score) async -> Bool {
    guard let app = score.tvApp else { return false }
    return await open(app, page: score.url)
  }

  /// A video only YouTube plays: its app at the video, or the app's page in the App Store.
  @MainActor static func openYouTube(_ video: TrailerRef) async {
    guard let link = video.appURL, await !UIApplication.shared.open(link), let store = TVServiceApp.youTube.storeURL,
          !UIApplication.shared.canOpenURL(link) else { return }
    await UIApplication.shared.open(store)
  }

  /// A page whose service is told by its address.
  @MainActor static func open(_ page: URL) async -> Bool {
    guard let app = TVServiceApp.find(page: page) else { return await claimed(page) }
    return await open(app, page: page)
  }

  @MainActor static func open(_ app: TVServiceApp, page: URL?) async -> Bool {
    if app.opensPages, let page, TVServiceApp.find(page: page) == app, await UIApplication.shared.open(page) { return true }
    // Before the scheme: both open the app at its start, and the scheme makes the system ask
    // «Piratic wants to open…» first. YouTube's scheme opens the video itself.
    if app != .youTube, InstalledAppLauncher.open(bundleID: app.bundleID) { return true }
    if let link = app.link(to: page), UIApplication.shared.canOpenURL(link) {
      // «Cancel» is an answer too, not an app that is missing.
      _ = await UIApplication.shared.open(link)
      return true
    }
    guard let store = app.storeURL else { return false }
    return await UIApplication.shared.open(store)
  }

  @MainActor private static func claimed(_ page: URL) async -> Bool {
    await UIApplication.shared.open(page, options: [.universalLinksOnly: true])
  }
}

/// Opens an installed app by its bundle id: `LSApplicationWorkspace.openApplicationWithBundleID:`,
/// private. Wink, Иви, Flex, KION and others register no scheme and take no link on Apple TV,
/// so nothing public opens them. Answers false for an app that is not installed, and where the
/// selector is gone: the App Store's page opens then, with «Open» on it for an installed app.
@MainActor
private enum InstalledAppLauncher {
  static func open(bundleID: String) -> Bool {
    let current = NSSelectorFromString("defaultWorkspace")
    let open = NSSelectorFromString("openApplicationWithBundleID:")
    guard let type = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type, type.responds(to: current),
          let workspace = type.perform(current)?.takeUnretainedValue() as? NSObject,
          workspace.responds(to: open) else { return false }
    typealias Open = @convention(c) (AnyObject, Selector, NSString) -> Bool
    return unsafeBitCast(workspace.method(for: open), to: Open.self)(workspace, open, bundleID as NSString)
  }
}
#endif
