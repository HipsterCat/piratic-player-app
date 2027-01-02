//
//  MediaItem+Details.swift
//
//

import Foundation
import PiraticMedia

public extension Season {
  /// The season's number as its title says it: "Сезон 14" / "Season 14" / "14-й сезон",
  /// a title that is a number and nothing else, or a calendar year ("2012"). Any other
  /// number is part of a name: «60-е» is a decade, not season 60 («Фитиль», item 42514).
  /// Matching uses this raw value (`titleSeasonNumber`); chips and Play use
  /// `displaySeasonNumber`, which drops calendar years.
  internal static func parseTitleSeasonNumber(_ title: String) -> Int? {
    let patterns = [
      #"(?i)(?:сезон|season)\s*[№#:]?\s*(\d+)"#,
      #"(?i)(\d+)(?:-?(?:ый|ий|ой|й|st|nd|rd|th))?\s*(?:сезон|season)"#,
    ]
    for pattern in patterns {
      guard let match = title.range(of: pattern, options: .regularExpression) else { continue }
      let matched = title[match]
      if let digits = matched.range(of: #"\d+"#, options: .regularExpression) {
        return Int(matched[digits])
      }
    }
    let bare = title.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    if !bare.isEmpty, bare.allSatisfy({ $0.isASCII && $0.isNumber }) { return Int(bare) }
    guard let year = title.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression) else { return nil }
    return Int(title[year])
  }

  /// Whether `number` is a calendar year written as a season title, not a season index.
  static func isCalendarYear(_ number: Int) -> Bool {
    (1900...2100).contains(number)
  }

  /// Number for chips and Play: a real season index from the title, else the block
  /// index. Never a year — year-titled merged runs keep `season.number`.
  var displaySeasonNumber: Int {
    if let titled = titleSeasonNumber, !Self.isCalendarYear(titled) { return titled }
    return number
  }
}

public extension MediaItem {

  /// Every season and episode knows which item it belongs to — see `Season.mediaId`.
  mutating func stampSeasons() {
    guard var stamped = seasons else { return }
    for index in stamped.indices { stamped[index].mediaId = id }
    seasons = stamped
  }

  /// Changes one episode, by its id. False when this item does not have it.
  @discardableResult
  mutating func updateEpisode(id episodeID: Int, _ change: (inout Episode) -> Void) -> Bool {
    guard let season = seasons?.firstIndex(where: { $0.episodes.contains { $0.id == episodeID } }),
          let index = seasons?[season].episodes.firstIndex(where: { $0.id == episodeID })
    else { return false }
    change(&seasons![season].episodes[index])
    return true
  }

  /// The episode as this item has it now.
  func episode(id episodeID: Int) -> Episode? {
    for season in seasons ?? [] {
      if let episode = season.episodes.first(where: { $0.id == episodeID }) { return episode }
    }
    return nil
  }

  /// kino.pub's own vote is a thumbs up/down tally, not a score, so it is reported
  /// as one.
  ///
  /// `rating` is the net count (likes minus dislikes, negative when disliked) and
  /// `rating_votes` the total, which recovers both exactly:
  /// likes = (total + net) / 2, dislikes = (total − net) / 2.
  /// Checked against the API: 36 net over 328 votes → 182/146, matching its 55%.
  var communityVotes: (likes: Int, dislikes: Int)? {
    guard ratingVotes > 0 else { return nil }
    let likes = (ratingVotes + rating) / 2
    let dislikes = ratingVotes - likes
    guard likes >= 0, dislikes >= 0 else { return nil }
    return (likes, dislikes)
  }

  /// Every production country. The API returns them all; only showing the first
  /// throws data away.
  var countryNames: [String] {
    countries.map(\.title).filter { !$0.isEmpty }
  }

  var genreNames: [String] {
    genres.compactMap(\.title).filter { !$0.isEmpty }
  }

  var castMembers: [String] {
    Self.splitNames(cast)
  }

  var directorNames: [String] {
    Self.splitNames(director)
  }

  /// Localization key for the content type (`MediaType_Movie`, …), or the raw API value.
  var contentTypeTitleKey: String {
    if let known = MediaType(rawValue: type) {
      return known.singularTitleKey
    }
    return type
  }

  var contentTypeFilter: MediaType? {
    MediaType(rawValue: type)
  }

  /// Subtype localization key when the API sends one (`multi` for multi-part films).
  var contentSubtypeTitleKey: String? {
    let trimmed = subtype.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
    switch trimmed.lowercased() {
    case "multi": return "MediaItem_SubtypeMulti"
    default: return nil
    }
  }

  /// Raw subtype when it is not a known key — still surface it rather than drop it.
  var contentSubtypeRaw: String? {
    let trimmed = subtype.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
    if contentSubtypeTitleKey != nil { return nil }
    return trimmed
  }

  /// Original / also-known-as title when it differs from the localized one.
  var alsoKnownAsTitle: String? {
    let original = originalTitle
    let localized = localizedTitle
    guard !original.isEmpty, original != localized else { return nil }
    return original
  }

  /// Season and episode counts for the Volume row.
  var volumeCounts: (seasons: Int, episodes: Int)? {
    guard let seasons, !seasons.isEmpty else { return nil }
    let episodes = seasons.reduce(0) { $0 + $1.episodes.count }
    return (seasons.count, episodes)
  }

  /// Series completion from kino.pub `finished`.
  var seriesStatusKey: String? {
    guard isSeries else { return nil }
    return finished ? "MediaItem_StatusEnded" : "MediaItem_StatusOngoing"
  }

  /// Top quality from file heights when the ladder is present, else the catalog
  /// `quality` Int, else distinct quality strings. Height wins so a `"2160p"` row
  /// with `h == 1080` does not claim 4K in the Video section.
  var qualityDisplay: String? {
    if let best = detailFiles.map(\.downloadRank).max(), best > 0 {
      return "\(best)p"
    }
    if quality > 0 { return "\(quality)p" }
    var seen = Set<String>()
    var unique: [String] = []
    for q in detailFiles.map(\.quality) where !q.isEmpty && seen.insert(q).inserted {
      unique.append(q)
    }
    guard !unique.isEmpty else { return nil }
    return unique.joined(separator: ", ")
  }

  /// One line per distinct video file: `1080p · h264 · 1920×1080`.
  /// Uses pixel height for the quality chip so a mislabeled `"2160p"` row does not lie.
  var videoTechLines: [String] {
    var seen = Set<String>()
    var lines: [String] = []
    for file in detailFiles {
      let key = "\(file.qualityID)-\(file.codec)-\(file.w)x\(file.h)"
      guard seen.insert(key).inserted else { continue }
      var parts: [String] = []
      let label = file.honestQualityLabel
      if !label.isEmpty { parts.append(label) }
      if !file.codec.isEmpty { parts.append(file.codec) }
      if file.w > 0, file.h > 0 { parts.append("\(file.w)×\(file.h)") }
      guard !parts.isEmpty else { continue }
      lines.append(parts.joined(separator: " · "))
    }
    return lines
  }

  var detailFiles: [FileInfo] {
    if let files = videos?.first?.files, !files.isEmpty { return files }
    return seasons?.first?.episodes.first?.files ?? []
  }

  /// True when Uploaded and Last Update fall on the same calendar day.
  var uploadedSameDayAsUpdated: Bool {
    guard createdAt > 0, updatedAt > 0 else { return true }
    let created = Date(timeIntervalSince1970: TimeInterval(createdAt))
    let updated = Date(timeIntervalSince1970: TimeInterval(updatedAt))
    return Calendar.current.isDate(created, inSameDayAs: updated)
  }

  /// Subtitle languages offered, de-duplicated and human readable.
  ///
  /// A film carries its tracks on `videos`; a series carries them per episode, so
  /// fall back to the first episode rather than showing nothing for every series.
  var subtitleLanguages: [String] {
    subtitleLanguageGroups.map(\.name)
  }

  /// Subtitle tracks for the detail page — film `videos`, else the first episode.
  var detailSubtitleTracks: [SubtitleTrack] {
    let fromVideos = videos?.first?.subtitles ?? []
    let subs = fromVideos.isEmpty
      ? (seasons?.first?.episodes.first?.subtitles ?? [])
      : fromVideos
    return SubtitleTracks.catalog(subs)
  }

  /// Subtitles grouped by language for the Languages column.
  func subtitleLanguageGroups(preferredLanguages: [String] = Locale.preferredLanguages)
  -> [MediaLanguageGroup] {
    SubtitleTracks.languageGroups(for: detailSubtitleTracks,
                                  preferredLanguages: preferredLanguages)
  }

  /// Convenience for callers that want the system preferred order.
  var subtitleLanguageGroups: [MediaLanguageGroup] {
    subtitleLanguageGroups()
  }

  /// Audio tracks as "Russian ∙ Multi-voice, Flarrow Films", ordered like the
  /// system audio picker: preferred languages, then A–Z, kind, studio.
  var audioTrackDescriptions: [String] {
    AudioTracks.descriptions(for: detailAudioTracks)
  }

  /// Audio tracks for the detail page — film `videos`, else the first episode.
  var detailAudioTracks: [AudioTrackInfo] {
    if let audios = videos?.first?.audios, !audios.isEmpty {
      return AudioTracks.catalog(audios)
    }
    let episodeAudios = seasons?.first?.episodes.first?.audios ?? []
    return AudioTracks.catalog(episodeAudios)
  }

  /// The same item with other IMDb / Kinopoisk numbers (our worker's, fresher than the ones
  /// kino.pub stamped on it). A nil keeps the item's own.
  func withScores(imdbRating: Double?, imdbVotes: Int?,
                  kinopoiskRating: Double?, kinopoiskVotes: Int?) -> MediaItem {
    var copy = MediaItem(
      id: id, type: type, subtype: subtype, title: title, year: year, cast: cast,
      director: director, genres: genres, countries: countries, voice: voice,
      duration: duration, langs: langs, quality: quality, plot: plot, imdb: imdb,
      imdbRating: imdbRating ?? self.imdbRating,
      imdbVotes: imdbRating == nil ? self.imdbVotes : imdbVotes ?? self.imdbVotes,
      kinopoisk: kinopoisk,
      kinopoiskRating: kinopoiskRating ?? self.kinopoiskRating,
      kinopoiskVotes: kinopoiskRating == nil ? self.kinopoiskVotes : kinopoiskVotes ?? self.kinopoiskVotes,
      rating: rating, ratingVotes: ratingVotes, ratingPercentage: ratingPercentage,
      views: views, comments: comments, posters: posters, trailer: trailer,
      finished: finished, advert: advert, poorQuality: poorQuality, createdAt: createdAt,
      updatedAt: updatedAt, inWatchlist: inWatchlist, subscribed: subscribed, ac3: ac3,
      bookmarks: bookmarks, seasons: seasons, videos: videos, tracklist: tracklist)
    copy.otherCopies = otherCopies
    copy.plotExtras = plotExtras
    return copy
  }

  /// The sound as the listing tells it, before details arrive: kino.pub's `voice` lists the
  /// voicings a title has («Дубляж, Профессиональный многоголосый, Оригинал»), and a
  /// card already holds it (Sasha, 2026-12-14: «Аудио с кинопаба же тянешь хотя оно есть и
  /// в карточке»). One track per voicing: the original without a language, so TMDB names
  /// it as it does for the real tracks; every other voicing kino.pub lists is Russian.
  /// Empty once details are in (`videos` / `seasons`): their tracks are the truth.
  var listingAudioTracks: [AudioTrackInfo] {
    guard videos == nil, seasons == nil, let voice, !voice.isEmpty else { return [] }
    var seen = Set<VoiceType>()
    return voice.split(separator: ",").enumerated().compactMap { index, part in
      guard let type = VoiceType(listingTitle: String(part)), seen.insert(type).inserted else { return nil }
      return AudioTrackInfo(lang: type == .original ? "" : "rus", typeId: type.rawValue,
                            typeTitle: part.trimmingCharacters(in: .whitespaces),
                            typeShortTitle: type.shortTitle, index: index + 1)
    }
  }

  /// The tracks the hero's sound line reads: details', else the listing's.
  var playbackLineAudioTracks: [AudioTrackInfo] {
    let tracks = detailAudioTracks
    return tracks.isEmpty ? listingAudioTracks : tracks
  }

  /// `playbackLineAudioTracks`, with the unnamed original named as `detailAudioTracks(languages:)` does.
  func playbackLineAudioTracks(languages: TitleLanguages) -> [AudioTrackInfo] {
    AudioTracks.resolvingUnnamedLanguage(playbackLineAudioTracks, languages: languages)
  }

  /// The same, with a track kino.pub left without a language named after the title's
  /// original one when it is the original sound (`AudioTracks.resolvingUnnamedLanguage`).
  func detailAudioTracks(languages: TitleLanguages) -> [AudioTrackInfo] {
    AudioTracks.resolvingUnnamedLanguage(detailAudioTracks, languages: languages)
  }

  /// Audio grouped by language for the Languages column. `languages` is what TMDB knows —
  /// it names the original sound kino.pub left without a language.
  func audioLanguageGroups(preferredLanguages: [String] = Locale.preferredLanguages,
                           languages: TitleLanguages = TitleLanguages())
  -> [MediaLanguageGroup] {
    AudioTracks.languageGroups(for: detailAudioTracks,
                               preferredLanguages: preferredLanguages,
                               languages: languages)
  }

  var audioLanguageGroups: [MediaLanguageGroup] {
    audioLanguageGroups()
  }

  private static func splitNames(_ raw: String) -> [String] {
    raw.split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }
}

/// Maps the API's language codes to display names in the reader's language.
///
/// Foundation localizes ISO codes (`rus`, `ukr`, `jpn`…) via `Locale`. A small
/// 639-2 → 639-1 alias table covers codes some OS builds only resolve as ISO-1.
public enum LanguageNames {
  /// The one table is `LanguageCodes`, below every source; names are said here.
  private static let aliases = LanguageCodes.aliases

  public static let machineTranslatedRussian = LanguageCodes.machineTranslatedRussian
  public static let machineTranslatedTag = LanguageCodes.machineTranslatedTag

  /// Whether `code` is an ISO / BCP 47 language tag this table or Locale can resolve.
  /// Display titles (`Русские`, `English`) and empty strings are not.
  public static func isStandardCode(_ code: String) -> Bool {
    let trimmed = code.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if trimmed == machineTranslatedRussian { return true }
    if trimmed == machineTranslatedTag.lowercased() { return true }
    let base = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
    guard base.allSatisfy(\.isASCII), (2...3).contains(base.count) else { return false }
    if aliases[base] != nil { return true }
    if aliases.contains(where: { $0.value == base }) { return true }
    return Locale.current.localizedString(forLanguageCode: base) != nil
  }

  /// The canonical form of a language code — `eng`, `en-US` and `EN` all land on `en`.
  public static func canonicalCode(_ code: String) -> String { LanguageCodes.canonical(code) }

  public static func name(for code: String) -> String {
    let key = code.lowercased().trimmingCharacters(in: .whitespaces)
    guard !key.isEmpty else { return "" }
    if key == machineTranslatedRussian {
      return String(localized: "Russian (AI)", bundle: LabelLanguage.bundle)
    }

    let lookup = aliases[key] ?? key
    let locale = LabelLanguage.locale
    if let localized = locale.localizedString(forLanguageCode: lookup)
        ?? locale.localizedString(forLanguageCode: key),
       localized.lowercased() != lookup,
       localized.lowercased() != key {
      return sentenceCased(localized)
    }
    return code
  }

  /// Locale often returns lowercase adjectives ("русский", "rusų"); title-case the
  /// first character so the language leads the audio line.
  private static func sentenceCased(_ name: String) -> String {
    guard let first = name.first else { return name }
    return String(first).uppercased() + name.dropFirst()
  }
}
