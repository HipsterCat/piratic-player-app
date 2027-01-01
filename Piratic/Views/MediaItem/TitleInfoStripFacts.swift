//
//  TitleInfoStripFacts.swift
//  Piratic
//
//  Shared title-page upper strip facts — hero and the synopsis modal use the same
//  blocks, genres and capability chips (Sasha, 2026-11-25).
//

import SwiftUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Text blocks and badges for the title info strip / matching modal line.
enum TitleInfoStripFacts {

  /// How much of a series there is to watch: Кинопаб's seasons; on a page without Кинопаб
  /// (a stand-in id below zero) what the source Play opens has, else TMDB's count.
  struct Volume: Equatable {
    var seasons: Int
    /// Of the one season, where there is one.
    var episodes: Int

    init(seasons: Int, episodes: Int) {
      self.seasons = seasons
      self.episodes = episodes
    }

    init?(_ mediaItem: MediaItem) {
      guard let own = mediaItem.seasons, !own.isEmpty else { return nil }
      self.init(seasons: own.count, episodes: own.reduce(0) { $0 + $1.episodes.count })
    }

    init?(_ metadata: TitleMetadata) {
      guard let episodes = metadata.numberOfEpisodes, episodes > 0 else { return nil }
      self.init(seasons: metadata.numberOfSeasons ?? 1, episodes: episodes)
    }
  }

  /// Kind / years / volume / genres / country — same wording as the hero facts line.
  /// `genreLimit` nil → every useful genre (kino.pub returns a handful; do not truncate
  /// when they fit — Sasha, 2026-11-25).
  static func textBlocks(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    genreLimit: Int? = nil,
    showsPlace: Bool = true,
    dropsSeriesKind: Bool = false,
    years yearsOverride: String? = nil,
    volume: Volume? = nil
  ) -> [String] {
    parts(mediaItem: mediaItem, metadata: metadata, showsPlace: showsPlace,
          dropsSeriesKind: dropsSeriesKind, years: yearsOverride, volume: volume)
      .blocks(genreLimit: genreLimit)
  }

  /// The same blocks, and which of them is the genre list — the hero's wide facts line
  /// keeps that one on its row and cuts it with «…» rather than moving it down
  /// (Sasha, 2026-12-09).
  static func textBlocksMarkingGenres(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    showsPlace: Bool = true,
    dropsSeriesKind: Bool = false,
    years yearsOverride: String? = nil,
    volume: Volume? = nil
  ) -> (blocks: [String], genres: String?) {
    let parts = parts(mediaItem: mediaItem, metadata: metadata, showsPlace: showsPlace,
                      dropsSeriesKind: dropsSeriesKind, years: yearsOverride, volume: volume)
    return (parts.blocks(genreLimit: nil), parts.genreBlock(genreLimit: nil))
  }

  /// The same blocks with every genre count from all of them down to none, fullest
  /// first — what the phone's one-line facts try in turn. Worked out once: the card
  /// behind them runs the media merge, and the phone built it again for every count
  /// on every pass of the hero's body (hang report, Sasha, 2026-12-06).
  static func textBlockVariants(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    showsPlace: Bool = true,
    dropsSeriesKind: Bool = false,
    years yearsOverride: String? = nil,
    volume: Volume? = nil
  ) -> [[String]] {
    let parts = parts(mediaItem: mediaItem, metadata: metadata, showsPlace: showsPlace,
                      dropsSeriesKind: dropsSeriesKind, years: yearsOverride, volume: volume)
    return (0...parts.genres.count).reversed().map { parts.blocks(genreLimit: $0) }
  }

  /// Everything but how many genres to name.
  private struct Parts {
    var head: [String]
    var genres: [String]
    var place: String?
    var placeLeads: Bool

    func blocks(genreLimit: Int?) -> [String] {
      var blocks = head
      if placeLeads, let place { blocks.append(place) }
      if let genres = genreBlock(genreLimit: genreLimit) {
        blocks.append(genres)
      }
      if !placeLeads, let place { blocks.append(place) }
      return blocks
    }

    /// «Фантастика, триллер, драма» — the first capitalised, the rest lowercased.
    func genreBlock(genreLimit: Int?) -> String? {
      let genres = genreLimit.map { Array(self.genres.prefix($0)) } ?? self.genres
      guard let first = genres.first else { return nil }
      let rest = genres.dropFirst().map { $0.lowercased() }
      return ([Self.sentenceCased(first)] + rest).joined(separator: ", ")
    }

    /// The leading genre in sentence case at its hyphen: «Sci-fi, action» — a capital
    /// after the hyphen stood out among the lowercased genres (Sasha, 2026-12-17). Only
    /// there: «TV Movie» keeps its capitals.
    static func sentenceCased(_ genre: String) -> String {
      var out = ""
      var afterHyphen = false
      for character in genre {
        if afterHyphen { out += character.lowercased() } else { out.append(character) }
        afterHyphen = character == "-"
      }
      return out
    }
  }

  private static func parts(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    showsPlace: Bool,
    dropsSeriesKind: Bool,
    years yearsOverride: String?,
    volume: Volume?
  ) -> Parts {
    let card = MediaCard(mediaItem)
    let profile = mediaItem.presentation
    let isSeries = mediaItem.isEpisodic
    var blocks: [String] = []

    let profileKey = profile.kindTitleKey(isSeries: isSeries)
    // A show known only from TMDB comes typed as a series: «ТВ-шоу с 2009 в эфире».
    let isShow = profileKey == "Kind_series_One" && mediaItem.episodeNoun == .issue
    let kindKey = isShow ? "Kind_tvShows_One" : profileKey
    let dropsKind = kindKey == "Kind_movies_One" || (dropsSeriesKind && isSeries)
    let kind = dropsKind ? nil : kindKey.localized
    let years = yearsOverride ?? (isSeries
      ? SeriesFacts.heroYears(mediaItem, metadata, fallbackSpan: card.bannerYearSpan)
      : (mediaItem.year > 0 ? String(mediaItem.year) : nil))
    // A title not out yet: its day or «Скоро» stands alone, no «продлён» after it.
    let statusKey = isSeries && yearsOverride == nil ? SeriesFacts.shortStatusKey(mediaItem, metadata) : nil
    let status = statusKey?.localized
    let statusJoins = statusKey != "MediaItem_StatusReturningShort"
    let head = [kind, years, statusJoins ? status : nil].compactMap { $0 }
    if !head.isEmpty { blocks.append(head.joined(separator: " ")) }
    if !statusJoins, let status { blocks.append(status) }

    if isSeries {
      // A title not out yet (`yearsOverride`) has no episodes to count.
      let connected = mediaItem.id < 0 ? volume : nil
      let known = yearsOverride == nil ? connected ?? Volume(metadata) : nil
      let counted = Volume(mediaItem) ?? known
      if let seasons = counted?.seasons, seasons > 1, let text = SeasonCountText(seasons)?.formatted() {
        blocks.append(text)
      } else if let text = EpisodesLeftText(counted?.episodes, noun: mediaItem.episodeNoun)?.formatted() {
        blocks.append(text)
      }
    }

    let restated = kind == nil ? [] : Set(card.genres.filter { profile.kindGenreIDs.contains($0.id) }
      .map { $0.name.short(languageCode: MediaLanguage.current.rawValue) })
    let genres = card.usefulGenres(limit: 24 + restated.count,
                                   omittingDocumentary: kind != nil && profile.kind == .documentary)
      .filter { !restated.contains($0) }
    let place = showsPlace
      ? mediaItem.countryNames.first.flatMap { $0.isEmpty ? nil : $0 }
      : nil
    return Parts(head: blocks, genres: genres, place: place, placeLeads: profile.kind == .concert)
  }

  /// Quality marks the playback strip shows (4K / HD / …), when the pref is on.
  static func qualityBadgeAssets(mediaItem: MediaItem) -> [String] {
    guard MediaItemDisplayPreferences.showQualityBadges else { return [] }
    return MediaCapabilityBadges.from(item: mediaItem).detailBadgeAssets
  }
}

/// The playback line's facts — runtime, quality, the voice Play opens with, the
/// voicing, CC, the age rating — worked out once for the hero's line under the synopsis
/// and the Info sheet, so both read «22 мин [HD] 〰 Рус LostFilm [MVO] [12+] [TV-PG]» in the
/// same order with the same labels (Sasha, 2026-12-01: the sheet had «12+ TV-PG HD»).
struct TitlePlaybackFacts: Equatable {
  var runtime: String?
  var quality: [String] = []
  /// «HDR10», «Dolby Vision»: after the quality, drawn where `badges/` has it.
  var range: String?
  /// The sound's language, «Рус», and who voiced it, «LE Prod» (`OpeningVoice`).
  var languages: [String] = []
  var studio: String?
  var voicing: String?
  var captions = false
  /// Certifications, local then foreign; drawn where `badges/` has them, typed otherwise.
  var ratings: [String] = []
  /// The last words, where the marks leave two rows alike: «8 ГБ».
  var note: String?

  var isEmpty: Bool {
    runtime == nil && quality.isEmpty && range == nil && languages.isEmpty && studio == nil && voicing == nil && !captions
      && ratings.isEmpty && note == nil
  }

  /// The marks in words, for a card that draws none (Apple TV's «Где смотреть»).
  @MainActor var words: String? {
    let line = namingVoice()
    let voice = (line.languages + [line.studio].compactMap { $0 }).joined(separator: " ")
    let parts = line.quality + [line.range, voice, line.voicing, line.captions ? "CC" : nil].compactMap { $0 }
    let said = parts.filter { !$0.isEmpty }.joined(separator: " · ")
    return said.isEmpty ? nil : said
  }

  /// The same line with pieces given up, for a row that has to fit one line.
  func trimmed(voicing dropsVoicing: Bool = false, studio dropsStudio: Bool = false,
               runtime dropsRuntime: Bool = false) -> TitlePlaybackFacts {
    var copy = self
    if dropsVoicing { copy.voicing = nil }
    if dropsStudio, !languages.isEmpty { copy.studio = nil }
    if dropsRuntime { copy.runtime = nil }
    return copy
  }

  /// A source's line in «Где смотреть» and «Выберите версию»: the language the viewer listens in
  /// goes without saying where the studio or the kind of dub is known (Sasha 2026-12-25: «понятно
  /// что рус но интереснее какая дорожка dub mvo coldfilm»). Another language stays, and so does
  /// theirs where nothing else is known.
  @MainActor
  func namingVoice(own: String? = PlaybackLanguageList.languages(.audio).first) -> TitlePlaybackFacts {
    guard studio != nil || voicing != nil, let own, languages == [OpeningVoice.shortLanguage(own)].compactMap({ $0 })
    else { return self }
    var copy = self
    copy.languages = []
    return copy
  }

  /// `voice`'s language, studio and badge, the badge where Settings shows them.
  @MainActor
  mutating func say(_ voice: OpeningVoice?) {
    languages = [voice?.language].compactMap { $0 }
    studio = voice?.studio
    voicing = MediaItemDisplayPreferences.showVoicingBadges ? voice?.voicing : nil
  }

  /// `runtime` as the caller reads it (the hero follows the version in focus); `ratings`
  /// empty where the age rating sits in another line; `opening` the video whose voice is
  /// named, by default what Play opens.
  @MainActor
  init(mediaItem: MediaItem, metadata: TitleMetadata, runtime: String?, ratings: [String],
       opening: (any PlayableItem)? = nil) {
    self.runtime = runtime
    quality = TitleInfoStripFacts.qualityBadgeAssets(mediaItem: mediaItem)
    // The catalogue's quality is one number for the whole title; the files say what plays.
    readQuality(from: mediaItem.isEpisodic ? mediaItem.primaryEpisode?.episode.files ?? []
                  : (mediaItem.videos ?? []).flatMap(\.files))
    captions = MediaItemDisplayPreferences.showCaptionsBadge
      && Self.hasViewerSubtitles(mediaItem: mediaItem, viewer: Self.viewerLanguages)
    self.ratings = ratings
    let opened = opening ?? Self.opened(by: mediaItem)
    // Before details, the card's listing (`playbackLineAudioTracks`): the line is there
    // from the first frame instead of popping in with `/v1/items`.
    say(OpeningVoice(of: opened,
                     tracks: opened.audioTracks.isEmpty ? mediaItem.playbackLineAudioTracks : opened.audioTracks,
                     title: mediaItem, languages: metadata.titleLanguages))
  }

  /// What Play opens: the next episode, the first version not yet watched, else the film.
  private static func opened(by mediaItem: MediaItem) -> any PlayableItem {
    if let (season, episode) = mediaItem.primaryEpisode {
      return episode.stamped(season: season.number, mediaId: season.mediaId, seriesTitle: mediaItem.displayTitle)
    }
    let choices = mediaItem.playChoices
    if let version = choices.first(where: { !$0.isWatched }) ?? choices.first { return version }
    return mediaItem
  }

  /// One version's line in «Выберите версию», in the hero's format (Sasha, 2026-12-09):
  /// its own runtime, quality, sound and subtitles, read as if the film had that video
  /// alone. No age marks — they are the film's, already in the hero.
  @MainActor
  init(mediaItem: MediaItem, version: PlaybackVariant, metadata: TitleMetadata) {
    var single = mediaItem
    single.videos = [version.video]
    self.init(mediaItem: single, metadata: metadata,
              runtime: version.duration > 0
                ? RuntimeText(seconds: version.duration).formatted(MediaItemHeroView.runtimeLength)
                : nil,
              ratings: [], opening: version)
    readQuality(from: version.files)
  }

  /// One episode's line, read as if the series had that episode alone: the series' own
  /// line takes its sound from the first episode and its quality from the whole series.
  @MainActor
  init(mediaItem: MediaItem, season: Season, episode: Episode, metadata: TitleMetadata) {
    var only = season
    only.episodes = [episode]
    var single = mediaItem
    single.seasons = [only]
    self.init(mediaItem: single, metadata: metadata,
              runtime: episode.duration > 0
                ? RuntimeText(seconds: episode.duration).formatted(MediaItemHeroView.runtimeLength)
                : nil,
              ratings: [],
              opening: episode.stamped(season: season.number, mediaId: season.mediaId, seriesTitle: mediaItem.displayTitle))
    readQuality(from: episode.files)
  }

  /// The film's own quality is its best version's; a version reads its files. A wide
  /// 4K picture is 3840×1600, so the width counts as well as the height.
  @MainActor
  private mutating func readQuality(from files: [FileInfo]) {
    if MediaItemDisplayPreferences.showQualityBadges, !files.isEmpty {
      let is4K = files.contains { $0.h >= 2160 || $0.w >= 3840 }
      let isHD = files.contains { $0.h >= 720 || $0.w >= 1280 }
      let mark = is4K ? "4K" : isHD ? "HD" : "SD"
      quality = [mark] + quality.filter { $0 != "4K" && $0 != "HD" && $0 != "SD" }
    }
  }

  /// How long what Play offers runs: the episode it opens; for a film `version`, else
  /// the first version not yet watched; the film's own runtime otherwise.
  @MainActor
  static func runtime(mediaItem: MediaItem, version: PlaybackVariant? = nil,
                      length: TextLength = MediaItemHeroView.runtimeLength) -> String? {
    if mediaItem.isEpisodic {
      guard let (_, episode) = mediaItem.primaryEpisode, episode.duration > 0 else { return nil }
      return RuntimeText(seconds: episode.duration).formatted(length)
    }
    let choices = mediaItem.playChoices
    if let version = version ?? choices.first(where: { !$0.isWatched }) ?? choices.first,
       version.duration > 0 {
      return RuntimeText(seconds: version.duration).formatted(length)
    }
    return mediaItem.mediaEntity.runtime.flatMap { RuntimeText(seconds: $0).formatted(length) }
  }

  /// The viewer's languages, as audio and subtitle keys, first-preferred first.
  @MainActor
  private static var viewerLanguages: [String] {
    var seen = Set<String>()
    return mediaItemPreferredLanguages()
      .map(SubtitleTracks.languageKey)
      .filter { seen.insert($0).inserted }
  }

  /// Subtitles in one of the viewer's languages.
  @MainActor
  private static func hasViewerSubtitles(mediaItem: MediaItem, viewer: [String]) -> Bool {
    let keys = Set(mediaItem.subtitleLanguageGroups(preferredLanguages: mediaItemPreferredLanguages()).map(\.key))
    return viewer.contains(where: keys.contains)
  }
}

/// What Play opens on a page without Кинопаб, from the connected source that has it (Sasha,
/// 2026-12-25: «где качество и параметры звука которые включатся? где длительность? или
/// количество серий… когда нет кинопаба то другой источник»). The hero and the Info sheet
/// read it.
struct ConnectedOpening: Equatable {
  /// The file's length, quality and voice; only the length until the source has named its file.
  var playback: TitlePlaybackFacts
  /// How much of a series the source has.
  var volume: TitleInfoStripFacts.Volume?

  /// The playback line with the marks Settings leaves on, closed by the page's age `ratings`.
  @MainActor
  func line(ratings: [String], runtime fallback: String?) -> TitlePlaybackFacts {
    var line = playback
    if !MediaItemDisplayPreferences.showQualityBadges {
      line.quality = []
      line.range = nil
    }
    line.captions = line.captions && MediaItemDisplayPreferences.showCaptionsBadge
    line.runtime = line.runtime ?? fallback
    line.ratings = ratings
    return line
  }
}

/// The one voice a video opens with, «Рус LE Prod» [DUB]: the remembered one, else what the
/// player picks (Sasha 2026-12-23: «вместо двух рус енг реально название озвучки… без второго
/// языка который вероятно и не включу», «наиболее предпочтительную версию которую мы именно
/// откроем»). The others are in the Info sheet and in the player.
struct OpeningVoice: Equatable {
  /// Three letters of the language's own name: «Рус», «Eng», «Укр».
  var language: String?
  var studio: String?
  /// «DUB», «MVO», «VO»; nil for the original sound.
  var voicing: String?

  /// kino.pub's: the player's own choice (`TrackResolver`) over the same tracks. An original
  /// sound left without a language is named by TMDB («Tag») or reads «Ориг», never «Неи»
  /// (Sasha, 2026-11-28).
  @MainActor
  init?(of item: any PlayableItem, tracks menu: [AudioTrackInfo], title: MediaItem? = nil,
        languages: TitleLanguages = TitleLanguages(), preferences: TrackPreferenceStore = .shared) {
    guard !menu.isEmpty else { return nil }
    let profile = title.map {
      TitleTrackProfile.infer(presentation: MediaPresentationProfile(type: $0.type, genres: $0.genres),
                              countries: $0.countries.map(\.title), trackLanguages: menu.map(\.lang))
    } ?? PlaybackSession.trackProfile(for: item)
    guard let index = Self.pick(for: item, menu: menu, profile: profile, preferences: preferences) else { return nil }
    let track = menu[index]
    let key = SubtitleTracks.languageKey(AudioTracks.resolvingUnnamedLanguage(menu, languages: languages)[index].lang)
    if AudioTracks.isUnnamedLanguage(key) {
      language = AudioTracks.unnamedIsOriginal(menu) ? AudioTracks.originalLanguageShortName : nil
    } else {
      language = Self.shortLanguage(key)
    }
    studio = track.authorTitle.flatMap(Self.studio(in:))
    let kind = track.typeId.flatMap(VoiceType.init(rawValue:))
    if kind == nil, let title = track.typeTitle {
      // A file's own track has its kind in words only (`AudioRenditions.menu`).
      voicing = AudioTracks.kindTag(rank: AudioTracks.kindRank(fromLabel: title))
    } else {
      voicing = kind == .original || kind == .undetermined ? nil : kind?.shortTitle
    }
    if language == nil, studio == nil, voicing == nil { return nil }
  }

  /// The menu is part of it: a page asks of Кинопаб's tracks and of another source's in turn.
  private struct PickKey: Hashable {
    let id: Int
    let menu: [AudioTrackInfo]
  }

  private struct Pick {
    let profile: TitleTrackProfile
    let settings: PlaybackLanguagePreferences
    let revision: Int
    let store: ObjectIdentifier
    let index: Int?
  }

  /// The last answers by item: the hero asks on every body, and the history of every device
  /// is merged to answer. Not `PlaybackPreflight`'s plans: those outlive a change of
  /// language in Settings.
  @MainActor private static var picks: [PickKey: Pick] = [:]

  @MainActor
  private static func pick(for item: any PlayableItem, menu: [AudioTrackInfo], profile: TitleTrackProfile,
                           preferences: TrackPreferenceStore) -> Int? {
    let settings = PlaybackLanguagePreferences.currentAudio
    let revision = preferences.revision
    let key = PickKey(id: item.id, menu: menu)
    if let kept = picks[key], kept.store == ObjectIdentifier(preferences), kept.revision == revision,
       kept.settings == settings, kept.profile == profile {
      return kept.index
    }
    let scopes = PlaybackPreflight.shared.scopes(for: item, profile: profile)
    let track = TrackResolver.resolve(audio: menu, subtitles: [], ledgers: preferences.ledgers(for: scopes),
                                      settings: settings,
                                      systemLanguages: PlaybackLanguageList.defaultLanguages, profile: profile).audio
    let index = track.flatMap(menu.firstIndex(of:))
    if picks.count >= 100 { picks.removeAll() }
    picks[key] = Pick(profile: profile, settings: settings, revision: revision,
                          store: ObjectIdentifier(preferences), index: index)
    return index
  }

  /// Another source's, from the label it gives the voice. `language` where the source says it;
  /// Lampac's and Filmix's dubs are Russian unless the label names another language. Nil for a
  /// label that says nothing («По умолчанию»).
  init?(label: String, language known: String? = nil, titleOriginal: String? = nil, besides names: [String] = []) {
    if let original = LampacVoiceLabel.originalLanguage(label, titleOriginal: titleOriginal) {
      language = Self.shortLanguage(original)
      return
    }
    if LampacVoiceLabel.isPlaceholder(label) {
      guard let known else { return nil }
      language = Self.shortLanguage(known)
      return
    }
    language = Self.shortLanguage(known ?? LampacVoiceLabel.dubLanguage(label))
    let own = Self.studio(in: label)
    studio = own.flatMap { name in names.contains { Self.letters($0) == Self.letters(name) } ? nil : name }
    voicing = LampacVoiceLabel.kindTag(label)
  }

  init(language: String?, voicing: String? = nil) {
    self.language = language
    self.voicing = voicing
  }

  static func shortLanguage(_ key: String) -> String? {
    guard let own = Locale(identifier: key).localizedString(forLanguageCode: key)
            ?? Locale.current.localizedString(forLanguageCode: key), !own.isEmpty else { return nil }
    let short = own.prefix(3)
    return short.prefix(1).uppercased() + short.dropFirst()
  }

  private static func letters(_ text: String) -> String { text.lowercased().filter(\.isLetter) }

  /// Who voiced it: «Дублированный (Русский) Red Head Sound» → «Red Head Sound», nil for
  /// «Дубляж» alone; anything still long ends in «…».
  static func studio(in label: String) -> String? {
    let bare = label.replacingOccurrences(of: #"\s*(\([^)]*\)|\[[^\]]*\])\s*"#, with: " ", options: .regularExpression)
    var words = bare.split(whereSeparator: \.isWhitespace).map(String.init)
    func isGeneric(_ word: String) -> Bool {
      let plain = word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
      return plain.isEmpty || genericWords.contains(plain)
    }
    while let first = words.first, isGeneric(first) { words.removeFirst() }
    while let last = words.last, isGeneric(last) { words.removeLast() }
    var name = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,-|/·"))
    // A file label in Georgian or another script is no studio.
    guard name.contains(where: \.isLetter),
          name.range(of: #"^[\p{Latin}\p{Cyrillic}0-9 .,:'&!+\-–…|/]+$"#, options: .regularExpression) != nil
    else { return nil }
    // «лостфильм» as Rezka spells it: a capital letter, as every other name in the line.
    if name == name.lowercased() { name = name.prefix(1).uppercased() + name.dropFirst() }
    return name.count > 22 ? String(name.prefix(21)).trimmingCharacters(in: .whitespaces) + "…" : name
  }

  /// Words that say the language, the kind of dub or the sound's format, not whose it is.
  private static let genericWords: Set<String> = [
    "оригинал", "оригинальный", "ориг", "original", "русский", "рус", "rus", "ru", "russian", "англ", "eng", "english",
    "английский", "по", "умолчанию", "default", "озвучка", "дубляж", "дублированный", "дублирование", "многоголосый",
    "одноголосый", "двухголосый", "закадровый", "профессиональный", "любительский", "авторский", "субтитры",
    "украинский", "укр", "ukr", "ua", "dub", "mvo", "dvo", "avo", "vo", "aac", "ac3", "eac3", "dts", "dts-hd", "truehd",
    "flac", "dolby", "digital", "stereo", "surround", "стерео", "mono", "5.1", "7.1", "2.0", "1.0",
  ]
}

/// The playback line's pieces, in the one order (`TitlePlaybackFacts`), as separate
/// subviews: the hero lays them in an `HStack`, the Info sheet in a wrapping flow. Each
/// is one line tall — drawn badges are sized to the line — so a row stays level.
struct TitlePlaybackItems: View {
  let facts: TitlePlaybackFacts

  var body: some View {
    if let runtime = facts.runtime {
      Text(verbatim: runtime)
        .lineLimit(1)
    }
    if !facts.quality.isEmpty || facts.range != nil {
      HStack(spacing: Self.badgeSpacing) {
        // No `ForEach` here: tvOS lays the hero's line out off the main actor
        // (`MediaBadgeImages.images`).
        let drawn = facts.quality.filter { $0 != Self.typedQuality }
        if !drawn.isEmpty {
          MediaBadgeImages(drawn)
        }
        if facts.quality.contains(Self.typedQuality) {
          PlaybackTag(Self.typedQuality)
        }
        if let range = facts.range {
          if let asset = Self.rangeAssets[range] {
            MediaBadgeImages([asset])
          } else {
            PlaybackTag(range)
          }
        }
      }
    }
    if !facts.languages.isEmpty || facts.studio != nil {
      // The sound's glyph before the voice, as the player's audio menu has it.
      HStack(spacing: MediaItemHeroView.glyphSpacing) {
        Image(systemName: MediaItemHeroView.voicingSymbol)
        Text(verbatim: (facts.languages + [facts.studio].compactMap { $0 }).joined(separator: " "))
      }
      .lineLimit(1)
    }
    if facts.voicing != nil || facts.captions || !facts.ratings.isEmpty {
      // The voicing, captions and age marks one run with one gap, the age marks' own:
      // a wider gap before the ages read as a misplaced badge (Sasha, 2026-12-01).
      HStack(spacing: Self.badgeSpacing) {
        if let voicing = facts.voicing {
          VoicingMark(tag: voicing)
        }
        if facts.captions {
          MediaBadgeImages(["CC"])
        }
        let ageAssets = facts.ratings.compactMap(MediaBadgeImages.ageRatingAssetName)
        if !ageAssets.isEmpty {
          MediaBadgeImages(ageAssets)
        }
        ForEach(facts.ratings.filter { MediaBadgeImages.ageRatingAssetName($0) == nil }, id: \.self) { rating in
          PlaybackTag(rating)
        }
      }
    }
    if let note = facts.note {
      Text(verbatim: note)
        .lineLimit(1)
    }
  }

  /// The one quality `badges/` has no drawing for.
  /// `nonisolated`: `TitlePlaybackFacts.mark(lines:)` reads it off the main actor.
  nonisolated static let typedQuality = "720p"
  /// The HDR kinds it has one for; «HDR10» and «HLG» are typed.
  private static let rangeAssets = ["Dolby Vision": "dolby-vision", "HDR10+": "hdr10+"]

  /// `MediaCapabilityBadgesView.spacing` (package-internal): the gap inside a run of marks.
  static let badgeSpacing: CGFloat = 8
}

/// Drawn age marks for the strip / modal — local then foreign when both apply.
struct TitleInfoStripAgeBadges: View {
  let ratings: [String]

  var body: some View {
    let assets = ratings.compactMap(MediaBadgeImages.ageRatingAssetName)
    let typed = ratings.filter { MediaBadgeImages.ageRatingAssetName($0) == nil }
    if !assets.isEmpty || !typed.isEmpty {
      // Same gap as `MediaCapabilityBadgesView` (package-internal; keep a local copy).
      HStack(spacing: 8) {
        if !assets.isEmpty {
          MediaBadgeImages(assets)
        }
        ForEach(typed, id: \.self) { rating in
          Text(verbatim: rating)
            .lineLimit(1)
        }
      }
    }
  }
}

// MARK: - Content pictograms

/// What a title has a lot of, as the Nordic boards draw it next to the age (Finland's
/// KAVI: violence, sex, fear, drugs, language — Sasha's example, 2026-11-30). Our own SF
/// Symbols, not the boards' artwork. Read from Common Sense's 0…5 (3 and up) and IMDb's
/// Parents Guide 0…3 (Moderate and up); either one is enough. Common Sense folds fear into
/// «Violence & Scariness», so fear comes from IMDb alone.
enum AdvisoryPictogram: String, CaseIterable, Identifiable {
  case violence, sex, fear, drugs, language

  var id: String { rawValue }

  var symbol: String {
    switch self {
    case .violence: "figure.boxing"
    case .sex: "heart.fill"
    case .fear: "eye.trianglebadge.exclamationmark.fill"
    case .drugs: "pills.fill"
    case .language: "exclamationmark.bubble.fill"
    }
  }

  var labelKey: String {
    switch self {
    case .violence: "MediaItem_GuideViolence"
    case .sex: "MediaItem_GuideSex"
    case .fear: "MediaItem_GuideFrightening"
    case .drugs: "MediaItem_GuideSubstances"
    case .language: "MediaItem_GuideLanguage"
    }
  }

  init(_ kind: ParentsGuide.Kind) {
    self = switch kind {
    case .violence: .violence
    case .sex: .sex
    case .frightening: .fear
    case .substances: .drugs
    case .language: .language
    }
  }

  /// By Common Sense's English topic name; nil for one that is no warning.
  init?(commonSense label: String) {
    let label = label.lowercased()
    if label.contains("violence") {
      self = .violence
    } else if label.contains("sex") {
      self = .sex
    } else if label.contains("drink") || label.contains("drug") {
      self = .drugs
    } else if label.contains("language") {
      self = .language
    } else {
      return nil
    }
  }

  static let commonSenseThreshold = 3.0
  static let parentsGuideThreshold = 2

  static func from(_ metadata: TitleMetadata) -> [AdvisoryPictogram] {
    var found = Set<AdvisoryPictogram>()
    for category in metadata.parentsGuide?.categories ?? [] {
      guard let severity = category.severity, severity >= parentsGuideThreshold else { continue }
      found.insert(AdvisoryPictogram(category.kind))
    }
    for topic in metadata.commonSense?.topics ?? [] where !topic.isPositive && topic.rating >= commonSenseThreshold {
      if let pictogram = AdvisoryPictogram(commonSense: topic.label) { found.insert(pictogram) }
    }
    return allCases.filter(found.contains)
  }
}

/// The pictograms as round plates, the height of the age badge beside them.
struct AdvisoryPictogramsView: View {
  let pictograms: [AdvisoryPictogram]
#if os(tvOS)
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34
#else
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 20
#endif

  var body: some View {
    HStack(spacing: size * 0.25) {
      ForEach(pictograms) { pictogram in
        Image(systemName: pictogram.symbol)
          .font(.system(size: size * 0.52, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: size, height: size)
          .background(Circle().fill(Color.black.opacity(0.55)))
          .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: pictograms.map { $0.labelKey.localized }.joined(separator: ", ")))
  }
}
