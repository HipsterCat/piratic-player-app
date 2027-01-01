//
//  TitleIntents.swift
//  Piratic
//
//  The two things the system can ask of a title: open its page (a Spotlight result,
//  «Открыть …» in Siri) and resume it (Siri Suggestions, «Продолжить …»).
//

import AppIntents
import Foundation
#if os(iOS) || os(visionOS)
import Intents
#endif
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMedia
import PiraticUI
import SwiftUI

/// Opens a title's page. Spotlight runs it when a `TitleEntity` result is tapped — the
/// system brings the app forward first (`OpenIntent`), and the page waits in
/// `SystemRoute` until a library window takes it, like a notification tap.
struct OpenTitleIntent: OpenIntent {
  static let title = LocalizedStringResource("SystemTitle_OpenIntent", defaultValue: "Open Title")

  @Parameter(title: LocalizedStringResource("SystemTitle_Type", defaultValue: "Title"))
  var target: TitleEntity

  init() {}

  init(target: TitleEntity) {
    self.target = target
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    if let id = target.itemID { SystemRoute.shared.pending = .title(id) }
    return .result()
  }
}

/// Resumes a title the way its Continue Watching card would: the player over the
/// title's page, or the page alone when there is nothing left to resume.
///
/// Donated when the viewer starts playing from the app (`TitleIntentDonation`), which is
/// what makes Siri Suggestions offer «Продолжить <название>» in Spotlight and on the Lock
/// Screen — the system learns the habit from donations, not from the index.
struct ResumeTitleIntent: AppIntent {
  static let title = LocalizedStringResource("SystemTitle_ResumeIntent", defaultValue: "Resume Watching")
  static let description = IntentDescription(
    LocalizedStringResource("SystemTitle_ResumeIntent_Description",
                            defaultValue: "Continues a film or series where you left off."))
  static let openAppWhenRun = true

  @Parameter(title: LocalizedStringResource("SystemTitle_Type", defaultValue: "Title"))
  var title: TitleEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Resume \(\.$title)")
  }

  init() {}

  init(title: TitleEntity) {
    self.title = title
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    if let id = title.itemID { SystemRoute.shared.pending = .play(id) }
    return .result()
  }
}

/// Phrases Siri knows without setup. Each names the app, as App Shortcuts require; the
/// title comes from `TitleEntityQuery.suggestedEntities()` (Continue Watching first).
struct PiraticShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ResumeTitleIntent(),
      phrases: [
        "Resume \(\.$title) in \(.applicationName)",
        "Continue \(\.$title) in \(.applicationName)",
        "Continue watching in \(.applicationName)",
      ],
      shortTitle: LocalizedStringResource("SystemTitle_ResumeIntent", defaultValue: "Resume Watching"),
      systemImageName: "play.fill")
    AppShortcut(
      intent: OpenTitleIntent(),
      phrases: [
        "Open \(\.$target) in \(.applicationName)",
        "Show \(\.$target) in \(.applicationName)",
      ],
      shortTitle: LocalizedStringResource("SystemTitle_OpenIntent", defaultValue: "Open Title"),
      systemImageName: "film")
  }
}

// MARK: - Routing

/// Where a system request (Spotlight, Siri, a Shortcut) leads. It can arrive before any
/// window exists — the app launched for it — so it waits here until a library window
/// takes it (`PiraticApp`), then goes the way a Top Shelf link goes (`TopShelfRouter`).
@MainActor
@Observable
final class SystemRoute {
  static let shared = SystemRoute()
  var pending: TopShelfLink?
}

// MARK: - Donation

/// Tells the system the viewer played a title, so Siri Suggestions can offer to resume
/// it. Only plays the viewer started in the app are donated — Apple: donate what the
/// person does in your UI, not what Siri ran — and each donation names the title, so the
/// suggestion reads «Продолжить Декстер», not «Продолжить просмотр».
@MainActor
enum TitleIntentDonation {
  /// Called once for each film or episode the player actually starts
  /// (`PlayerManager.donatePlayIfNew`), whatever started it: a card, the title page, the
  /// Downloads page, another source, the next episode in the same window. Plays used to be
  /// donated from the route alone, so the Mac window, «Загружено» and the next episode
  /// never reached Siri (Sasha 2026-12-15).
  ///
  /// The title comes from what is already known: the catalog's card, the player's title
  /// payload, or the played item's own name — never a fetch.
  static func donatePlay(of item: any PlayableItem, title: MediaItem? = nil,
                         context: AppContext = .shared) {
    guard item.metadata.isResolved else { return }
    let itemID = item.metadata.id
    let entity = TitleEntityCatalog.entity(itemID: itemID, context: context)
      ?? (title ?? (item as? MediaItem)).map { TitleEntity(card: .init($0)) }
      ?? ownCard(of: item, itemID: itemID).map { TitleEntity(episodeCard: $0) }
    guard let entity else { return }
    Task.detached(priority: .utility) {
      _ = try? await IntentDonationManager.shared.donate(intent: ResumeTitleIntent(title: entity))
    }
#if os(iOS) || os(visionOS)
    PlayMediaDonation.donate(item, title: entity)
#endif
  }

  /// The title's card from the played item alone, when nothing else holds it.
  private static func ownCard(of item: any PlayableItem, itemID: Int) -> MediaCard? {
    switch item {
    case let download as DownloadMeta:
      return MediaCard(id: itemID, posterURL: download.posterUrl ?? download.imageUrl,
                       title: download.localizedTitle, itemID: itemID,
                       isSeries: download.episode != nil, year: download.year)
    case let episode as Episode:
      guard let name = episode.seriesTitle, !name.isEmpty else { return nil }
      return MediaCard(id: itemID, posterURL: "", title: name, itemID: itemID, isSeries: true)
    case let video as ExternalVideo:
      guard !video.titleName.isEmpty else { return nil }
      return MediaCard(id: itemID, posterURL: "", title: video.titleName, itemID: itemID,
                       isSeries: video.officialEpisode != nil)
    default:
      return nil
    }
  }

  /// Signed out: the next account must not be offered this one's titles.
  static func forgetAll() {
    Task.detached(priority: .utility) {
      try? await IntentDonationManager.shared.deleteDonations(matching: .intentType(ResumeTitleIntent.self))
    }
#if os(iOS) || os(visionOS)
    INInteraction.deleteAll()
#endif
  }
}

#if os(iOS) || os(visionOS)
/// **The Lock Screen's «Resume …» comes from SiriKit, not App Intents.** The podcast apps'
/// «Resume The Vergecast — <episode>» Siri Suggestion is a donated `INPlayMediaIntent`
/// with `resumePlayback`; an `AppIntent` donation (`ResumeTitleIntent`) feeds Spotlight
/// and Shortcuts but never got us that card (Sasha, 2026-12-01). So a play the viewer
/// started is donated a second time, the SiriKit way: the series (or film) as the
/// container, the episode as the item, the poster as artwork — the same shape Apple's
/// «Improving Siri Media Interactions and App Selection» asks for. Tapping it runs
/// `PlayMediaIntentHandler`, which hands the app `.play(<title>)`, the Continue Watching
/// route `ResumeTitleIntent` takes too.
enum PlayMediaDonation {
  static let activityType = "INPlayMediaIntent"

  @MainActor
  static func donate(_ item: any PlayableItem, title: TitleEntity) {
    let artwork = title.posterData.map { INImage(imageData: $0) }
    let container: INMediaItem?
    let played: INMediaItem
    if let episode = episodePlayed(item, titleID: title.id) {
      container = INMediaItem(identifier: title.id, title: title.name, type: .tvShow, artwork: artwork)
      played = INMediaItem(identifier: episode.id,
                           title: episode.line.isEmpty ? title.name : episode.line,
                           type: .tvShowEpisode, artwork: artwork)
    } else {
      container = nil
      played = INMediaItem(identifier: title.id, title: title.name,
                           type: title.isSeries ? .tvShow : .movie, artwork: artwork)
    }
    let intent = INPlayMediaIntent(mediaItems: [played], mediaContainer: container,
                                   playShuffled: false, playbackRepeatMode: .none,
                                   resumePlayback: true, playbackQueueLocation: .now,
                                   playbackSpeed: nil, mediaSearch: nil)
    let interaction = INInteraction(intent: intent, response: nil)
    // Each title one suggestion: a newer episode of the same series replaces the last.
    interaction.groupIdentifier = title.id
    interaction.donate { error in
      if let error { Logger.app.error("Siri: play donation failed: \(error.localizedDescription)") }
    }
  }

  /// The episode played, in the player's words (`EpisodeText`), whoever streams it: an
  /// online episode, a downloaded one, another source's.
  private static func episodePlayed(_ item: any PlayableItem,
                                    titleID: String) -> (id: String, line: String)? {
    switch item {
    case let episode as Episode:
      let line = EpisodeText(season: episode.seasonNumber, number: episode.number,
                             name: episode.displayName, noun: .of(episode.mediaId)).formatted(.medium)
      return ("\(titleID)/\(episode.id)", line)
    case let download as DownloadMeta:
      guard let line = download.episodeLabel,
            let season = download.metadata.season, let number = download.metadata.video else { return nil }
      return ("\(titleID)/s\(season)e\(number)", line)
    case let video as ExternalVideo:
      guard let numbers = video.officialEpisode else { return nil }
      let line = EpisodeText(season: numbers.season, number: numbers.episode, noun: .of(video.titleID)).formatted(.medium)
      return ("\(titleID)/s\(numbers.season)e\(numbers.episode)", line)
    default:
      return nil
    }
  }

  /// The title a tapped suggestion (or Siri) asks to resume: the container's id for an
  /// episode, the item's own for a film.
  static func itemID(of intent: INPlayMediaIntent) -> Int? {
    let raw = intent.mediaContainer?.identifier ?? intent.mediaItems?.first?.identifier
    return raw.flatMap { Int($0.split(separator: "/").first ?? "") }
  }

  static func itemID(of activity: NSUserActivity) -> Int? {
    (activity.interaction?.intent as? INPlayMediaIntent).flatMap(itemID(of:))
  }
}

/// Runs a tapped «Resume …» suggestion: a video plays in the app, so the answer is
/// `.continueInApp` — the system brings the app forward with this intent as its user
/// activity (`PlayMediaDonation.activityType`) and `PiraticApp` routes it.
final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
  func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
    guard PlayMediaDonation.itemID(of: intent) != nil else {
      completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
      return
    }
    completion(INPlayMediaIntentResponse(code: .continueInApp, userActivity: nil))
  }
}
#endif

// MARK: - The title on screen

/// The title page's `NSUserActivity`: names the title on screen for Siri and Apple
/// Intelligence (`appEntityIdentifier`), and lets Siri Suggestions offer the page again.
/// Not eligible for search — Spotlight already has the title from `TitleSpotlightIndex`,
/// and a second item would show it twice.
enum TitleUserActivity {
  static let type = "com.soda.kinopub.title"
  private static let itemIDKey = "itemID"

  static func itemID(of activity: NSUserActivity) -> Int? {
    activity.userInfo?[itemIDKey] as? Int
  }

  static func update(_ activity: NSUserActivity, itemID: Int, name: String) {
    activity.title = name
    activity.userInfo = [itemIDKey: itemID]
    activity.requiredUserInfoKeys = [itemIDKey]
    activity.targetContentIdentifier = TopShelfLink.title(itemID).url.absoluteString
    activity.isEligibleForSearch = false
    activity.isEligibleForHandoff = true
#if os(iOS) || os(visionOS)
    activity.isEligibleForPrediction = true
#endif
    activity.appEntityIdentifier = EntityIdentifier(for: TitleEntity.self, identifier: String(itemID))
  }
}

extension View {
  /// Advertises the title on screen while the view is visible (`TitleUserActivity`).
  func titleUserActivity(itemID: Int, name: String) -> some View {
    userActivity(TitleUserActivity.type, isActive: itemID > 0) { activity in
      TitleUserActivity.update(activity, itemID: itemID, name: name)
    }
  }
}
