//
//  TitleIDsSheet.swift
//  Piratic
//
//  "Title IDs": the external ids the worker stores for a title, as a form: the KV card's
//  and our own title table's (D1 title_key). A link pasted on top goes to its service, any of
//  the worker's table (`/v1/services`, `ServiceCatalog`), and only the services that have an id
//  get a row (Sasha 2026-12-25: «не надо сразу все поля… просто через ссылку норм будет»), after
//  Кинопаб's own, which is always there; how each was found is behind its ⓘ. On open it looks
//  again at every page the page's sources point at (the scores' pages, «Где смотреть», Trakt)
//  and lists them as «Найдено сейчас», each with the title its page
//  gives itself; a press opens the page, the row menu (long press, right click) confirms or rejects
//  (Sasha 2026-12-19, Fallout 2006 drew the 2024 series' Rotten Tomatoes: «в попапе
//  идентификаторов крутить лоадер с поиском… и там я смог бы выбирать… верно ли сматчило»).
//  Save pins the changed ones through `POST /admin/kinopub/{id}/link` and forgets the rejected
//  ones through `unlink` (they never come back by a match); a changed IMDb or TMDB id then
//  re-resolves the title so its pictures and facts come from the right one.
//

import SwiftUI
import PiraticUI
import PiraticMetadata
#if !os(tvOS)
@preconcurrency import LinkPresentation
#endif

struct TitleIDsSheet: View {
  let target: TitleImagePickerTarget
  let images: TitleImageRoute
  /// Ids the app already knows for the title (kino.pub's own, the metadata it loaded):
  /// they fill whatever the worker does not hold yet.
  var knownIDs: [String: String] = [:]
  /// Title type the app knows, `show` / `movie`, when the worker has none.
  var knownKind: String? = nil
  /// The pages the page's sources point at, asked again now (`MediaItemModel.titleIDCandidates`).
  var findCandidates: (() async -> [TitleIDCandidate])? = nil
  /// After a save: the worker has the new ids (and re-resolved the title when IMDb or
  /// TMDB changed); drop the device's copies and reload, so scores follow.
  let onSaved: () async -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var phase: Phase = .loading
  @State private var loaded = WorkerTitleIDs(ids: [:], kind: nil)
  @State private var fields: [String: String] = [:]
  /// The fields as the form opened: the worker's ids and the ones the page knows.
  @State private var opened: [String: String] = [:]
  /// Services with a row: the ones that had an id, and the ones given one here. A field
  /// emptied while editing keeps its row.
  @State private var shown: Set<String> = []
  @State private var kind = "show"
  @State private var isSaving = false
  @State private var error: String?
  @State private var candidates: [TitleIDCandidate]?
  /// `source:value` a person said is another title's: forgotten and kept off on save.
  @State private var rejections: Set<String> = []
  /// `source:value` the worker holds as rejected that a person took back («Это оно»).
  @State private var accepted: Set<String> = []
  @State private var pasted = ""
  /// What became of the pasted link: the row it went to, or what is wrong with it.
  @State private var pasteNote: PasteNote?
  @FocusState private var focusedKey: String?
  /// The row whose ⓘ is open.
  @State private var openInfo: String?
#if !os(tvOS)
  @Environment(\.openURL) private var openURL
  @State private var pageTitles = PageTitles()
#endif

  private struct PasteNote: Equatable {
    let text: String
    let isError: Bool
  }

  private enum Phase: Equatable { case loading, loaded, failed(String) }

  /// The rows before the worker's table has come (and their prompts after): the ids the form
  /// always offers, in groups, in order.
  private static let groups: [Group] = [
    .init(id: "base", title: nil, rows: [
      .init(key: "imdb", title: "IMDb", prompt: "tt1234567"),
      .init(key: "tmdb", title: "TMDB", prompt: "tv/1234 · movie/1234"),
      .init(key: "kinopoisk", title: String(localized: "Kinopoisk"), prompt: ""),
      .init(key: "tvdb", title: "TheTVDB", prompt: ""),
      .init(key: "tvmaze", title: "TVmaze", prompt: ""),
      .init(key: "wikidata", title: "Wikidata", prompt: "Q12345"),
      .init(key: "plex", title: "Plex", prompt: "guid"),
      .init(key: "plex_slug", title: "Plex slug", prompt: "slug"),
    ]),
    .init(id: "ratings", title: String(localized: "Ratings"), rows: [
      .init(key: "rottentomatoes", title: "Rotten Tomatoes", prompt: "m/slug · tv/slug"),
      .init(key: "metacritic", title: "Metacritic", prompt: "movie/slug · tv/slug"),
      .init(key: "letterboxd", title: "Letterboxd", prompt: "slug"),
      .init(key: "trakt", title: "Trakt", prompt: ""),
      .init(key: "trakt_slug", title: "Trakt slug", prompt: "slug"),
      .init(key: "myshows", title: "MyShows", prompt: ""),
      .init(key: "must", title: "Must", prompt: ""),
      .init(key: "yandex", title: "Яндекс", prompt: "ruw… · enw… · kin…"),
      .init(key: "soap4me", title: "soap4.me", prompt: ""),
      .init(key: "ivi", title: "Иви", prompt: "compilation/9187"),
      .init(key: "okko", title: "Okko", prompt: "serial/metod-frejjda"),
      .init(key: "simkl", title: "Simkl", prompt: ""),
      .init(key: "kinomail", title: "Кино Mail", prompt: "tvshow_911944_provodnik"),
      .init(key: "filmru", title: "Film.ru", prompt: "movies/slug · serials/slug"),
      .init(key: "douban", title: "Douban", prompt: ""),
    ]),
    .init(id: "anime", title: String(localized: "Anime"), rows: [
      // Shikimori numbers anime with MAL's ids (shikimori.io/animes/63381 = MAL 63381), so
      // one row: the worker's `shikimori` key is never shown or edited on its own.
      .init(key: "mal", title: "MyAnimeList · Shikimori", prompt: ""),
      .init(key: "anilist", title: "AniList", prompt: ""),
      .init(key: "anidb", title: "AniDB", prompt: ""),
      .init(key: "kitsu", title: "Kitsu", prompt: ""),
      .init(key: "anilibria", title: "AniLibria", prompt: ""),
    ]),
    .init(id: "watch", title: String(localized: "MediaItem_WhereToWatch"), rows: [
      .init(key: "kinopoisk_hd", title: String(localized: "Kinopoisk") + " HD", prompt: ""),
      .init(key: "sakhtv", title: "SakhTV", prompt: "show/slug · movie/slug"),
      .init(key: "tvoe_alias", title: "TVOE", prompt: "slug"),
      // Flex (kinoflex.ru/movie/{slug}): its trailers, pictures and «Где смотреть» row; the
      // worker guesses the slug from the original name (Sasha 2026-12-20: «где айди флекса»).
      .init(key: "kinoflex", title: "Flex", prompt: "slug"),
      // Apple TV's own id: its pictures and trailers when Wikidata has none (Sasha, 2026-12-10).
      .init(key: "apple", title: "Apple TV", prompt: "umc.cmc.… · tv.apple.com/…"),
    ]),
  ]

  /// Prompts of the rows whose id has a shape worth showing.
  private static let prompts: [String: String] = Dictionary(
    groups.flatMap(\.rows).map { ($0.key, $0.prompt) }, uniquingKeysWith: { first, _ in first })
    .merging([
      "wink": "149635861", "kion": "serial/slug · film/slug", "amediateka": "series_63564_slug",
      "vkvideo": "955359-slug", "rutube": "metainfo/tv/123", "premier": "slug", "start": "slug",
      "smotrim": "brand id", "ctc": "serials/slug", "1tv": "shows/slug", "ntv": "serial/slug",
      "youtube": "PL…", "youtube_video": "dQw4w9WgXcQ", "netflix": "80057281", "crunchyroll": "GXXXXXXX", "animeplanet": "slug",
    ], uniquingKeysWith: { first, _ in first })

  /// Not taken from the worker's table as they are: Кинопаб's row is always there and first
  /// (`kinopubRow`), Shikimori's id is MAL's.
  private static let hidden: Set<String> = ["kinopub", "shikimori"]

  private struct Group: Hashable {
    let id: String
    let title: String?
    let rows: [Namespace]
  }

  private struct Namespace: Hashable {
    let key: String
    let title: String
    let prompt: String
  }

  /// Кинопаб's own page of the title, there even when empty: tying a TMDB page to it is the most
  /// basic id of all (Sasha 2026-12-26: «не хватает базового… привязки кинопаба»).
  private static let kinopubRow = Namespace(key: "kinopub", title: "Collection_SourceName".localized,
                                            prompt: "kino.watch/item/view/…")

  /// The page is TMDB's: Кинопаб's card of it is a person's to set. On Кинопаб's own page the
  /// number is what the page is.
  private var isExternal: Bool { target.kinopubID <= 0 }

  /// The rows on screen: Кинопаб, and services that have an id.
  private var sections: [Group] {
    allGroups.compactMap { group in
      let rows = group.rows.filter { shown.contains($0.key) || $0.key == Self.kinopubRow.key }
      return rows.isEmpty ? nil : Group(id: group.id, title: group.title, rows: rows)
    }
  }

  /// The worker's table in its groups (else the fixed groups), then any other source the
  /// worker holds an id for.
  private var allGroups: [Group] {
    let services = ServiceCatalog.shared.services
    var groups: [Group]
    if services.isEmpty {
      groups = Self.groups
    } else {
      let titles: [(String, String?)] = [
        ("base", nil), ("watch", String(localized: "MediaItem_WhereToWatch")), ("tv", String(localized: "TitleIDs_TV")),
        ("ratings", String(localized: "Ratings")), ("anime", String(localized: "Anime")),
      ]
      groups = titles.compactMap { id, title in
        let rows = services.filter { $0.group == id && !Self.hidden.contains($0.key) }.map { service in
          Namespace(key: service.key, title: service.key == "mal" ? "MyAnimeList · Shikimori" : service.name,
                    prompt: Self.prompts[service.key] ?? "")
        }
        return rows.isEmpty ? nil : Group(id: id, title: title, rows: rows)
      }
    }
    if let base = groups.firstIndex(where: { $0.id == "base" }) {
      groups[base] = Group(id: "base", title: nil, rows: [Self.kinopubRow] + groups[base].rows)
    } else {
      groups.insert(Group(id: "base", title: nil, rows: [Self.kinopubRow]), at: 0)
    }
    let fixed = Set(groups.flatMap(\.rows).map(\.key))
    let others = loaded.ids.keys.filter { !fixed.contains($0) && !Self.hidden.contains($0) }.sorted()
    guard !others.isEmpty else { return groups }
    return groups + [Group(id: "other", title: String(localized: "Other"),
                           rows: others.map { Namespace(key: $0, title: $0 == "tvoe" ? "TVOE" : $0, prompt: "") })]
  }

  private var client: WorkerImageAdminClient? {
    WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)
  }

  private var changes: [String: String] {
    var result: [String: String] = [:]
    for key in allGroups.flatMap(\.rows).map(\.key) where key != Self.kinopubRow.key || isExternal {
      let value = TitleIDInput.normalized(key, fields[key] ?? "")
      let pair = "\(key):\(value)"
      // A value rejected before goes again only when a person took it back here.
      if !value.isEmpty, value != loaded.ids[key]?.value, !rejections.contains(pair),
         !loaded.rejected.contains(pair) || accepted.contains(pair) { result[key] = value }
    }
    return result
  }

  var body: some View {
    NavigationStack {
      Form {
        switch phase {
        case .loading:
          ProgressView()
            .frame(maxWidth: .infinity)
        case .failed(let message):
          Section {
            Text(verbatim: message)
              .foregroundStyle(.secondary)
            Button("Try Again") { Task { await load() } }
          }
        case .loaded:
          Section {
            Picker("Type", selection: $kind) {
              Text("Series Kind").tag("show")
              Text("Movie Kind").tag("movie")
            }
          }
          pasteSection
          if findCandidates != nil, newCandidates?.isEmpty != true { foundSection }
          ForEach(sections, id: \.id) { group in
            Section {
              ForEach(group.rows, id: \.key) { namespace in
                idRow(namespace)
              }
            } header: {
              if let title = group.title { Text(verbatim: title) }
            }
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Title IDs")
      .sheetInlineNavigationTitle()
#if !os(tvOS)
      .sheetCloseAndSave(close: { closeButton }, save: { saveButton })
#endif
    }
    // A failure shows over the form: at the form's end nobody saw it.
    .alert("TitleIDs_SaveFailed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(verbatim: error ?? "")
    }
    // Not the white the tabs take over a title's picture: ⓘ, the close mark and «Type» vanished
    // on the light sheet (iPhone).
    .tint(.primary)
    .task { await load() }
    .task { await search() }
#if os(iOS) || os(visionOS)
    .presentationDragIndicator(.visible)
#endif
    .macSheetFrame(width: 560, height: 720)
  }

  // MARK: - Paste a page

  /// Any service's page pasted here goes to its own row (the worker's table reads it).
  private var pasteSection: some View {
    Section {
      HStack(spacing: 8) {
        pasteField
        infoButton("paste") {
          Text("TitleIDs_PasteFooter")
        }
      }
      if let pasteNote {
        Text(verbatim: pasteNote.text)
          .font(.callout)
          .foregroundStyle(pasteNote.isError ? Color.red : Color.secondary)
      }
    } header: {
      Text("TitleIDs_PasteLink")
    }
  }

  private var pasteField: some View {
    TextField(text: $pasted, prompt: Text(verbatim: "https://…")) {
      Text("TitleIDs_PasteLink")
    }
    // The section's header already says it; on the Mac the label would repeat it.
    .labelsHidden()
    .autocorrectionDisabled()
#if os(iOS) || os(visionOS)
    .textInputAutocapitalization(.never)
    .keyboardType(.URL)
#endif
    .onSubmit { Task { await placePasted() } }
    // A pasted address (many characters at once) is read right away: its row, or what is
    // wrong with it. A typed one waits for Return or Save.
    .onChange(of: pasted) { old, new in
      guard !new.isEmpty else { return }
      pasteNote = nil
      if new.count > old.count + 1 { Task { await placePasted() } }
    }
  }

  /// Puts the pasted link into its service's row. False when it is no page we can keep: the
  /// link stays in the field with the reason under it.
  @discardableResult
  private func placePasted() async -> Bool {
    let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return true }
    let catalog = ServiceCatalog.shared
    var parsed = catalog.parse(text)
    if parsed == nil, catalog.problem(text) != .notALink {
      // A service the worker learned since the table was read (it is kept for a day).
      await catalog.refresh(baseURL: images.baseURL, force: true)
      guard text == pasted.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
      parsed = catalog.parse(text)
    }
    guard let found = parsed else {
      pasteNote = PasteNote(text: Self.problemText(catalog.problem(text)), isError: true)
      return false
    }
    let key = found.source == "shikimori" ? "mal" : found.source
    // Кинопаб's page is its number: another card's link has nothing to change on it.
    if key == "kinopub", !isExternal, found.value != String(target.kinopubID) {
      pasteNote = PasteNote(text: String(localized: "TitleIDs_PasteOtherKinopub \(String(target.kinopubID))"), isError: true)
      return false
    }
    take(found.value, for: key, pair: "\(key):\(found.value)")
    pasted = ""
    let name = key == Self.kinopubRow.key ? Self.kinopubRow.title : catalog.service(found.source)?.name ?? found.source
    pasteNote = PasteNote(text: TitleIDInput.same(key, found.value, loaded.ids[key]?.value)
                          ? String(localized: "TitleIDs_PasteHeld \(name)")
                          : String(localized: "TitleIDs_PastePlaced \(name)"), isError: false)
    return true
  }

  private static func problemText(_ problem: ServiceCatalog.LinkProblem) -> String {
    switch problem {
    case .notALink: String(localized: "TitleIDs_PasteNotLink")
    case .unknownSite(let host): String(localized: "TitleIDs_PasteUnknownSite \(host)")
    case .notATitle(let service) where service.key == "youtube": String(localized: "TitleIDs_PasteYouTube")
    case .notATitle(let service): String(localized: "TitleIDs_PasteNotTitle \(service.name)")
    }
  }

  // MARK: - Found now

  /// The found pages the form did not open with: an id that is saved (or already in its row)
  /// and one rejected before have nothing left to decide (Sasha 2026-12-25: «переоткрываю… там
  /// все равно "найдено сейчас" после сохранения»). Nil while searching.
  private var newCandidates: [TitleIDCandidate]? {
    candidates?.filter { candidate in
      let key = candidate.source == "shikimori" ? "mal" : candidate.source
      return !TitleIDInput.same(key, candidate.value, opened[key])
        && !loaded.rejected.contains("\(candidate.source):\(candidate.value)")
    }
  }

  /// A person said the id is this title's: it goes to its row.
  private func take(_ value: String, for key: String, pair: String) {
    fields[key] = value
    shown.insert(key)
    rejections.remove(pair)
    accepted.insert(pair)
  }

  private var foundSection: some View {
    Section {
      if let newCandidates {
        ForEach(newCandidates) { candidate in
          candidateRow(candidate)
        }
      } else {
        HStack(spacing: 10) {
          ProgressView()
          Text("TitleIDs_Searching")
            .foregroundStyle(.secondary)
        }
      }
    } header: {
      Text("TitleIDs_Found")
    }
  }

  /// One page a source points at. What the page is about is written in the row — the title
  /// the page gives itself — so nothing needs opening to judge it; a press opens the page, and
  /// «Это оно» / «Не то» sit in the row's menu (long press, right click) instead of under every
  /// row (Sasha 2026-12-21: «тыкать должен типа везде… сделай зажатием… надо писать что
  /// внутри»).
  @ViewBuilder
  private func candidateRow(_ candidate: TitleIDCandidate) -> some View {
    let key = candidate.source == "shikimori" ? "mal" : candidate.source
    let name = ServiceCatalog.shared.service(candidate.source)?.name ?? candidate.source
    let isCurrent = TitleIDInput.same(key, candidate.value, fields[key])
    let pair = "\(candidate.source):\(candidate.value)"
    let rejected = rejections.contains(pair) || (loaded.rejected.contains(pair) && !accepted.contains(pair))
    let chosen = isCurrent && !rejected
    let content = VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 8) {
        ServiceIDIcon(key: candidate.source, name: name)
        Text(verbatim: name)
        Spacer(minLength: 8)
        Text(verbatim: candidate.value)
          .font(.callout.monospaced())
          .strikethrough(rejected)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
        if chosen {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.tint)
            .accessibilityLabel(Text("TitleIDs_ThisIsIt"))
        } else if rejected {
          Image(systemName: "xmark.circle")
            .foregroundStyle(.red)
            .accessibilityLabel(Text("TitleIDs_NotThis"))
        }
      }
      // Under the name, past the icon.
      pageTitleLine(candidate.url, rejected: rejected)
        .padding(.leading, ServiceIDIcon.side + 8)
    }
#if os(tvOS)
    content
#else
    HStack(spacing: 8) {
      Button {
        openURL(candidate.url)
      } label: {
        content.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      infoButton("found:" + candidate.id) {
        Text(verbatim: name)
          .font(.headline)
        Text(verbatim: originText(candidate))
      }
    }
    .contextMenu {
      Button {
        take(candidate.value, for: key, pair: pair)
      } label: {
        Label("TitleIDs_ThisIsIt", systemImage: "checkmark.circle")
      }
      .disabled(chosen)
      Button(role: .destructive) {
        rejections.insert(pair)
        accepted.remove(pair)
        if isCurrent { fields[key] = "" }
      } label: {
        Label("TitleIDs_NotThis", systemImage: "xmark.circle")
      }
      .systemDestructiveTint()
      .disabled(rejected)
      Divider()
      Button {
        openURL(candidate.url)
      } label: {
        Label("TitleIDs_OpenPage", systemImage: "safari")
      }
    }
    .accessibilityAction(named: Text("TitleIDs_ThisIsIt")) {
      take(candidate.value, for: key, pair: pair)
    }
    .accessibilityAction(named: Text("TitleIDs_NotThis")) {
      rejections.insert(pair)
      accepted.remove(pair)
      if isCurrent { fields[key] = "" }
    }
#endif
  }

  /// The title the page gives itself, once read; a placeholder while it is being read, nothing
  /// when the page would not say (a captcha, a timeout).
  @ViewBuilder
  private func pageTitleLine(_ url: URL, rejected: Bool = false) -> some View {
#if !os(tvOS)
    if let title = pageTitles.titles[url] {
      Text(verbatim: title)
        .font(.subheadline)
        .strikethrough(rejected)
        .foregroundStyle(rejected ? Color.secondary : Color.primary)
        .lineLimit(2)
    } else if !pageTitles.failed.contains(url) {
      Text(verbatim: "Spider-Man: Brand New Day")
        .font(.subheadline)
        .redacted(reason: .placeholder)
        .task { pageTitles.request(url) }
    }
#endif
  }

  /// «Оценка · Rotten Tomatoes» · «Где смотреть · Okko» · «Trakt», and what the form holds now.
  private func originText(_ candidate: TitleIDCandidate) -> String {
    let origin: String
    switch candidate.origin {
    case .rating: origin = String(localized: "TitleIDs_FromRating") + " · " + candidate.via
    case .watch: origin = String(localized: "MediaItem_WhereToWatch") + " · " + candidate.via
    case .trakt: origin = "Trakt"
    }
    let key = candidate.source == "shikimori" ? "mal" : candidate.source
    guard let stored = loaded.ids[key]?.value, !stored.isEmpty else { return origin }
    return TitleIDInput.same(key, candidate.value, stored)
      ? origin + " · " + String(localized: "TitleIDs_Saved")
      : origin + " · " + String(localized: "TitleIDs_StoredOther") + " " + stored
  }

  private func search() async {
    guard let findCandidates else { return }
    candidates = nil
    candidates = await findCandidates()
  }

  // MARK: - Rows

  /// A service's icon, its name, the id. How the id was found and what its page is about sit
  /// behind ⓘ (Sasha 2026-12-26: «ту мач (инфу я не читаю, можно i буковку справа сделать) а
  /// слева иконку»); only an id about to be forgotten says so in the row.
  @ViewBuilder
  private func idRow(_ namespace: Namespace) -> some View {
    let stored = loaded.ids[namespace.key]
    let forgotten = stored.map { rejections.contains("\(namespace.key):\($0.value)") } ?? false
    let isOwnNumber = namespace.key == Self.kinopubRow.key && !isExternal
    LabeledContent {
      HStack(spacing: 8) {
        if isOwnNumber {
          Text(verbatim: String(target.kinopubID))
            .monospacedDigit()
#if !os(tvOS)
            .textSelection(.enabled)
#endif
        } else {
          TextField(text: Binding(
            get: { fields[namespace.key] ?? "" },
            set: { fields[namespace.key] = $0 }
          ), prompt: Text(verbatim: namespace.prompt)) {
            Text(verbatim: namespace.title)
          }
          .labelsHidden()
          .multilineTextAlignment(.trailing)
          .autocorrectionDisabled()
#if os(iOS) || os(visionOS)
          .textInputAutocapitalization(.never)
#endif
          .monospacedDigit()
          // A pasted link shows as the id that will be saved once the field is left.
          .onSubmit { tidy(namespace.key) }
          .onChange(of: focusedKey) { old, _ in
            if old == namespace.key { tidy(namespace.key) }
          }
          .focused($focusedKey, equals: namespace.key)
        }
        infoButton(namespace.key, warns: stored.map(Self.isDoubtful) ?? false,
                   isEmpty: !hasInfo(namespace, stored: stored)) {
          rowInfo(namespace, stored: stored)
        }
      }
    } label: {
      HStack(spacing: 8) {
        ServiceIDIcon(key: namespace.key, name: namespace.title)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: namespace.title)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
          if forgotten, let stored {
            Text(verbatim: String(localized: "TitleIDs_Rejected") + " " + stored.value)
              .font(.caption)
              .foregroundStyle(.red)
          }
        }
      }
    }
#if !os(tvOS)
    // «Не то» and the page live in the row's menu (long press, right click), not beside every
    // field (Sasha 2026-12-21).
    .contextMenu {
      if let stored, !isOwnNumber {
        if forgotten {
          Button {
            rejections.remove("\(namespace.key):\(stored.value)")
            if (fields[namespace.key] ?? "").isEmpty { fields[namespace.key] = stored.value }
          } label: {
            Label("TitleIDs_ThisIsIt", systemImage: "checkmark.circle")
          }
        } else {
          Button(role: .destructive) {
            rejections.insert("\(namespace.key):\(stored.value)")
            if fields[namespace.key] == stored.value { fields[namespace.key] = "" }
          } label: {
            Label("TitleIDs_NotThis", systemImage: "xmark.circle")
          }
          .systemDestructiveTint()
        }
      }
      if let page = rowPage(namespace.key) {
        if stored != nil, !isOwnNumber { Divider() }
        Button {
          openURL(page)
        } label: {
          Label("TitleIDs_OpenPage", systemImage: "safari")
        }
      }
    }
#endif
  }

  private func hasInfo(_ namespace: Namespace, stored: WorkerTitleIDs.Entry?) -> Bool {
    note(for: namespace.key) != nil || stored.flatMap(Self.methodText) != nil || rowPage(namespace.key) != nil
  }

  /// What ⓘ says: the title the id's page gives itself, how the id was found, what a change does.
  @ViewBuilder
  private func rowInfo(_ namespace: Namespace, stored: WorkerTitleIDs.Entry?) -> some View {
    Text(verbatim: namespace.title)
      .font(.headline)
    // Кинопаб's page wants a sign-in: it would say nothing about the title.
    if namespace.key != Self.kinopubRow.key, let page = rowPage(namespace.key) { pageTitleLine(page) }
    if namespace.key != Self.kinopubRow.key || isExternal, let method = stored.flatMap(Self.methodText) {
      Text("TitleIDs_Source \(method)")
        .foregroundStyle(.secondary)
    }
    if let note = note(for: namespace.key) {
      Text(note)
        .foregroundStyle(.secondary)
    }
  }

  private func note(for key: String) -> LocalizedStringKey? {
    switch key {
    case "kinopub": isExternal ? "TitleIDs_KinopubNote" : "TitleIDs_KinopubOwnNote"
    case "imdb", "tmdb":
      "A changed IMDb or TMDB id downloads the title again; its logo pins are dropped. An empty field keeps the stored id."
    default: nil
    }
  }

  /// ⓘ at the row's trailing edge. `warns`: the id was matched by name alone, worth a look.
  /// `isEmpty` keeps its place, so the ids of all rows end on one line.
  @ViewBuilder
  private func infoButton<Info: View>(_ id: String, warns: Bool = false, isEmpty: Bool = false,
                                      @ViewBuilder info: @escaping () -> Info) -> some View {
#if !os(tvOS)
    Button {
      openInfo = id
    } label: {
      Image(systemName: "info.circle")
        .foregroundStyle(warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text("Info"))
    .popover(isPresented: Binding(get: { openInfo == id }, set: { if !$0, openInfo == id { openInfo = nil } })) {
      VStack(alignment: .leading, spacing: 8) { info() }
        .font(.callout)
        // The row's value is secondary, and the popover would inherit it.
        .foregroundStyle(Color.primary)
        .fixedSize(horizontal: false, vertical: true)
        .padding()
        .frame(idealWidth: 280, maxWidth: 320, alignment: .leading)
        .presentationCompactAdaptation(.popover)
    }
    .opacity(isEmpty ? 0 : 1)
    .disabled(isEmpty)
    .accessibilityHidden(isEmpty)
#endif
  }

  /// The page the row's id opens (the worker's table builds it), once the field is left: a
  /// half-typed id is not asked for.
  private func rowPage(_ key: String) -> URL? {
#if os(tvOS)
    return nil
#else
    guard focusedKey != key else { return nil }
    if key == Self.kinopubRow.key {
      return Int(TitleIDInput.normalized(key, fields[key] ?? "")).flatMap(kinopubWebURL(itemID:))
    }
    let value = TitleIDInput.normalized(key, fields[key] ?? "")
    guard !value.isEmpty else { return nil }
    return ServiceCatalog.shared.page(key, value: value, series: kind == "show")
#endif
  }

  /// Found by name, not by another id of the title.
  static func isDoubtful(_ entry: WorkerTitleIDs.Entry) -> Bool {
    entry.method == "title" || entry.method == "search" || (entry.confidence ?? 1) < 0.9
  }

  /// Where a stored id came from, in a few words: «Set by hand», «Fribb», «Wikidata»…, and a
  /// match by name alone flagged to check.
  static func methodText(_ entry: WorkerTitleIDs.Entry) -> String? {
    guard let method = entry.method, !method.isEmpty else { return nil }
    let names: [String: String] = [
      "manual": String(localized: "Set by hand"), "fribb": "Fribb", "wikidata": "Wikidata", "justwatch": "JustWatch",
      "poiskkino": "Кинопоиск", "kinopoisk": "Кинопоиск", "kp": "Кинопоиск", "tmdb": "TMDB", "imdb": "IMDb",
      "card": "Collection_SourceName".localized, "kinopub": "Collection_SourceName".localized,
      "client": "Piratic", "catalog": "Piratic", "trakt": "Trakt", "simkl": "Simkl", "anilist": "AniList",
      "mal": "MyAnimeList", "app": "Piratic", "watch": String(localized: "MediaItem_WhereToWatch"),
      "title": String(localized: "TitleIDs_ByName"), "search": String(localized: "TitleIDs_ByName"),
    ]
    // «tmdb:external_ids», «find:imdb»: whose answer it was.
    let known = names[method] ?? method.split(separator: ":").compactMap { names[String($0)] }.first
    var text = known ?? method
    if method != "manual", method != "title", method != "search", let confidence = entry.confidence, confidence < 1 {
      text += " · " + String(localized: "TitleIDs_ByName")
    }
    return text
  }

  private func tidy(_ key: String) {
    guard let value = fields[key] else { return }
    var tidied = TitleIDInput.normalized(key, value)
    // A pasted page of a service the fixed rules do not know: the worker's table reads it.
    if tidied.contains("://"), let found = ServiceCatalog.shared.parse(tidied, only: key) { tidied = found.value }
    if tidied != value { fields[key] = tidied }
  }

  private var closeButton: some View {
    Button {
      dismiss()
    } label: {
      SheetCloseLabel()
    }
  }

  private var saveButton: some View {
    Button {
      Task { await save() }
    } label: {
      SheetConfirmLabel("Save Images")
    }
    .disabled((changes.isEmpty && rejections.isEmpty && !hasPastedLink) || isSaving || phase != .loaded)
  }

  private var hasPastedLink: Bool {
    !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func load() async {
    guard let client else {
      phase = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      return
    }
    phase = .loading
    // The rows are the worker's table: asked once a day, kept on the device.
    await ServiceCatalog.shared.refresh(baseURL: images.baseURL)
    do {
      let ids = try await client.titleIDs(kinopubID: target.kinopubID)
      loaded = ids
      var values = ids.ids.mapValues(\.value)
      if !isExternal { values["kinopub"] = String(target.kinopubID) }
      // Ids the page knows fill empty rows, but never with a value rejected for this title.
      for (key, value) in knownIDs where (values[key] ?? "").isEmpty && !value.isEmpty
        && !ids.rejected.contains("\(key):\(value)") {
        values[key] = value
      }
      fields = values
      opened = values
      shown = Set(values.filter { !$0.value.isEmpty }.keys)
      if let kind = ids.kind ?? knownKind, kind == "show" || kind == "movie" { self.kind = kind }
      phase = .loaded
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

  /// Links the ids, forgets the rejected ones and closes at once. Re-resolving the title (a
  /// changed IMDb or TMDB id) can take a while, so it runs after the sheet is gone, then the
  /// page reloads.
  private func save() async {
    guard let client else { return }
    // A link still in the field is part of the save; one we cannot keep stops it, with the
    // reason under the field, instead of closing the form without it.
    if hasPastedLink {
      isSaving = true
      let placed = await placePasted()
      isSaving = false
      guard placed else { return }
    }
    let changes = changes
    let reject: [(source: String, value: String)] = rejections.sorted().compactMap { pair in
      guard let colon = pair.firstIndex(of: ":") else { return nil }
      return (String(pair[..<colon]), String(pair[pair.index(after: colon)...]))
    }
    guard !changes.isEmpty || !reject.isEmpty else { return }
    let kinopubID = target.kinopubID
    let resolvesAgain = changes["imdb"] != nil || changes["tmdb"] != nil
    let imdb = changes["imdb"] ?? fields["imdb"]
    let kinopoisk = (changes["kinopoisk"] ?? fields["kinopoisk"]).flatMap(Int.init)
    let onSaved = onSaved
    isSaving = true
    error = nil
    do {
      if !changes.isEmpty {
        _ = try await client.link(kinopubID: kinopubID, ids: changes, kind: kind)
      }
    } catch {
      isSaving = false
      self.error = error.localizedDescription
      return
    }
    do {
      if !reject.isEmpty {
        // Only the rejected values go: an id another editor pinned meanwhile stays.
        _ = try await client.unlink(kinopubID: kinopubID, sources: [], reject: reject)
      }
    } catch {
      // The ids are saved, the rejections are not: the form shows what the worker holds now.
      isSaving = false
      let message = String(localized: "TitleIDs_RejectFailed") + " " + error.localizedDescription
      await load()
      self.error = message
      return
    }
    isSaving = false
    // The next opening goes to Кинопаб's page of the title, or no longer does.
    if let card = changes["kinopub"].flatMap(Int.init) {
      ExternalTitle.kinoPubHints[kinopubID] = card
    } else if reject.contains(where: { $0.source == "kinopub" }) {
      ExternalTitle.kinoPubHints[kinopubID] = 0
    }
    dismiss()
    Task {
      if resolvesAgain {
        _ = try? await client.refresh(kinopubID: kinopubID, kind: .logo,
                                      imdb: imdb, kinopoisk: kinopoisk)
        // This title's cards ask for the new pictures; every other title keeps its own.
        CoverArtwork.refreshTitle(kinopubID)
      }
      // The worker's card answers with max-age=60; without this the reload below reads
      // the card from before the link, and the scores stay as they were.
      URLCache.shared.removeAllCachedResponses()
      await onSaved()
    }
  }
}

/// What a person types or pastes into a Title IDs row, turned into the form the worker
/// stores: a pasted link becomes its id, and a prefix the row does not keep is dropped
/// (Sasha 2026-12-06: Letterboxd «film/trust-me-im-a-doctor» broke the badge's link, and the
/// prompts don't say which rows want a prefix). Anything it cannot read stays as typed.
enum TitleIDInput {
  /// Rows that hold a bare number: a link gives its first all-digit path segment.
  private static let numeric: Set<String> = [
    "kinopub", "kinopoisk", "tvmaze", "trakt", "myshows", "must", "simkl", "douban", "mal", "anilist", "anidb",
  ]
  /// Rows that keep `kind/slug`, and how many path segments that is.
  private static let kindPaths: [String: Int] = [
    "rottentomatoes": 2, "metacritic": 2, "sakhtv": 2, "okko": 2,
  ]
  /// Rows that keep a bare slug, and the kind segments a link puts before it.
  private static let slugPrefixes: [String: Set<String>] = [
    "letterboxd": ["film"],
    "trakt_slug": ["shows", "movies"],
    "plex_slug": ["movie", "show"],
    "tvoe_alias": ["p"], // tvoe.live/p/fonari
    "kinoflex": ["movie"], // kinoflex.ru/movie/friscoking
  ]

  static func normalized(_ key: String, _ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return value }
    let segments = pathSegments(value)
    switch key {
    case "imdb":
      return firstMatch(#"tt\d{5,10}"#, in: value) ?? value
    case "wikidata":
      return firstMatch(#"Q\d+"#, in: value) ?? value
    case "apple":
      // tv.apple.com/ru/show/trust-me-im-a-doctor/umc.cmc.… → umc.cmc.…
      return firstMatch(#"(?i)umc\.cmc\.[a-z0-9]+"#, in: value)?.lowercased() ?? value
    case "tmdb":
      // themoviedb.org/movie/1249202-trust-me-im-a-doctor → movie/1249202
      if let kind = segments.first(where: { $0 == "movie" || $0 == "tv" }),
         let index = segments.firstIndex(of: kind), index + 1 < segments.count,
         let id = segments[index + 1].split(separator: "-").first, id.allSatisfy(\.isNumber) {
        return "\(kind)/\(id)"
      }
      return value
    default:
      break
    }
    if numeric.contains(key) {
      if value.allSatisfy(\.isNumber) { return value }
      return segments.first(where: { !$0.isEmpty && $0.allSatisfy(\.isNumber) }) ?? value
    }
    if let count = kindPaths[key] {
      return segments.isEmpty ? value : segments.prefix(count).joined(separator: "/")
    }
    if let prefixes = slugPrefixes[key] {
      let slug = segments.drop(while: { prefixes.contains($0.lowercased()) }).first
      return slug ?? value
    }
    return value
  }

  /// Whether two values name one page. A row may hold less than the page's address gives:
  /// Apple TV's id without its kind, Иви's number without «compilation».
  static func same(_ key: String, _ one: String, _ other: String?) -> Bool {
    guard let other else { return false }
    func bare(_ raw: String) -> String {
      let value = normalized(key, raw)
      return key == "ivi" ? value.split(separator: "/").last.map(String.init) ?? value : value
    }
    let left = bare(one)
    return !left.isEmpty && left == bare(other)
  }

  /// The path of a link (host dropped) or of a typed `a/b/`, split, without query or fragment.
  private static func pathSegments(_ value: String) -> [String] {
    var path = value
    if let url = URL(string: value), url.scheme != nil, url.host != nil {
      path = url.path
    } else if let range = value.range(of: #"^[a-z0-9.-]+\.[a-z]{2,}/"#, options: [.regularExpression, .caseInsensitive]) {
      path = String(value[range.upperBound...]) // pasted without https://
    }
    path = String(path.split(whereSeparator: { $0 == "?" || $0 == "#" }).first ?? "")
    return path.split(separator: "/").map(String.init)
  }

  private static func firstMatch(_ pattern: String, in value: String) -> String? {
    value.range(of: pattern, options: .regularExpression).map { String(value[$0]) }
  }
}

#if !os(tvOS)
/// The titles pages give themselves, read with LinkPresentation (the page's `og:title`, else its
/// `<title>`), so a Title IDs row says what is behind its id. A few at a time, each once per sheet.
@MainActor @Observable
final class PageTitles {
  private(set) var titles: [URL: String] = [:]
  private(set) var failed: Set<URL> = []
  @ObservationIgnored private var asked: Set<URL> = []
  @ObservationIgnored private var queue: [URL] = []
  @ObservationIgnored private var running = 0

  func request(_ url: URL) {
    guard asked.insert(url).inserted else { return }
    queue.append(url)
    pump()
  }

  private func pump() {
    while running < 4, !queue.isEmpty {
      let url = queue.removeFirst()
      running += 1
      Task {
        let raw = await Self.fetch(url)
        if let title = raw.flatMap({ Self.cleaned($0, host: url.host() ?? "") }) {
          titles[url] = title
        } else {
          failed.insert(url)
        }
        running -= 1
        pump()
      }
    }
  }

  private static func fetch(_ url: URL) async -> String? {
    let provider = LPMetadataProvider()
    provider.timeout = 10
    provider.shouldFetchSubresources = false
    let title: String? = await withCheckedContinuation { continuation in
      provider.startFetchingMetadata(for: url) { metadata, _ in
        continuation.resume(returning: metadata?.title)
      }
    }
    withExtendedLifetime(provider) {}
    return title
  }

  /// «Spider-Man: Brand New Day | Rotten Tomatoes» → «Spider-Man: Brand New Day»: the site's own
  /// name goes, and a robot check or an error page says nothing about the title.
  nonisolated static func cleaned(_ raw: String, host: String) -> String? {
    var title = raw.replacingOccurrences(of: "\u{200E}", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let junk = ["вы не робот", "captcha", "just a moment", "attention required", "access denied", "page not found",
                "404 not found", "страница не найдена", "ошибка 404"]
    let lower = title.lowercased()
    guard !title.isEmpty, lower != "ой!", !junk.contains(where: { lower.contains($0) }) else { return nil }
    // «Title | Site», «Title • Reviews • Letterboxd»: the title comes first.
    for separator in [" | ", " • "] {
      if let range = title.range(of: separator) { title = String(title[..<range.lowerBound]) }
    }
    // «Title — Okko», «Title - Metacritic»: only a tail that names the site goes.
    let site = host.split(separator: ".").dropLast().last.map { $0.lowercased() } ?? ""
    for separator in [" — ", " – ", " - "] {
      guard let range = title.range(of: separator, options: .backwards) else { continue }
      let tail = title[range.upperBound...].lowercased()
      if !site.isEmpty, tail.contains(site) || site.contains(tail.replacingOccurrences(of: " ", with: "")) {
        title = String(title[..<range.lowerBound])
      }
    }
    title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return title.isEmpty ? nil : title
  }
}
#endif
