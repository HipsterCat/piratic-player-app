//
//  TitleIDsForm.swift
//  Piratic
//
//  "Title IDs": the external ids the worker stores for a title, as a form: the KV card's
//  and our own title table's (D1 title_key). A link pasted on top goes to its service, any of
//  the worker's table (`/v1/services`, `ServiceCatalog`), and only the services that have an id
//  get a row (Sasha 2026-12-25: «не надо сразу все поля… просто через ссылку норм будет»), after
//  Кинопаб's own, which is always there; how each was found is behind its ⓘ. On open it looks
//  again at every page the page's sources point at (the scores' pages, «Где смотреть», Trakt)
//  and has the worker ask the sites themselves (`POST /admin/kinopub/{id}/find`: Wikidata,
//  Douban, Letterboxd, Simkl, TVmaze, MyShows by the title's ids; Must, HDRezka, Rutube, VK Видео
//  by its name; Sasha 2026-12-30: «приходится мне самому чаще всего гуглить»). What a site gave
//  by an id of the title, or surely the title by name and year, is filed by the worker and sits in
//  its row at once; the rest is listed as «Найдено сейчас», each with the title its page
//  gives itself. Each find has a blue checkmark that takes it for Save and a cross that rejects it
//  (Sasha 2027-01-01, when it was only in the menu: «жесть действительно спрятано… лучше две кнопки
//  тогда галочка и крестик а галочка синяя круглая»); a press opens the page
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
import UniformTypeIdentifiers
#endif

/// The «Title IDs» section of the title editor (`TitleEditorSheet`).
struct TitleIDsForm: View {
  @Bindable var model: TitleIDsModel
#if os(tvOS)
  /// The find whose ⓘ is open.
  @State private var shownFind: TitleIDCandidate?
#endif
  @FocusState private var focusedKey: String?
#if !os(tvOS)
  @Environment(\.openURL) private var openURL
#endif

  var body: some View {
    Form {
      switch model.phase {
      case .loading:
        ProgressView()
          .frame(maxWidth: .infinity)
      case .failed(let message):
        Section {
          Text(verbatim: message)
            .foregroundStyle(.secondary)
          Button("Try Again") { Task { await model.load() } }
        }
      case .loaded:
        Section {
          Picker("Type", selection: $model.kind) {
            Text("Series Kind").tag("show")
            Text("Movie Kind").tag("movie")
          }
          .titleEditorChoice("Type")
        }
        pasteSection
        if model.searches, model.newCandidates?.isEmpty != true { foundSection }
        ForEach(model.sections, id: \.id) { group in
          Section {
            ForEach(group.rows, id: \.key) { namespace in
              idRow(namespace)
            }
#if !os(tvOS)
            if group.id == TitleIDsModel.referenceGroup { wikipediaRow }
#endif
          } header: {
            if let title = group.title {
              Label { Text(verbatim: title) } icon: { Image(systemName: group.symbol) }
                .labelStyle(.titleAndIcon)
                .tvFieldName()
            }
          }
        }
      }
    }
    .formStyle(.grouped)
#if os(tvOS)
    .sheet(item: $shownFind) { find in
      let name = ServiceCatalog.shared.service(find.source)?.name ?? find.source
      TitleFindCard(service: name, origin: originText(find), source: find.source, facts: find.facts)
        .frame(width: TitleFindCard.width)
        .padding(60)
        // Nothing to press inside: Menu closes it, and focus has to be somewhere for that.
        .focusable()
    }
#endif
    .task { await model.load() }
    .task { await model.search() }
  }

  // MARK: - Paste a page

  /// Any service's page pasted here goes to its own row (the worker's table reads it).
  private var pasteSection: some View {
    Section {
      HStack(spacing: 8) {
        pasteField
        infoButton {
          Text("TitleIDs_PasteFooter")
        }
      }
      .tvFieldRow()
      if let pasteNote = model.pasteNote {
        Text(verbatim: pasteNote.text)
          .font(.callout)
          .foregroundStyle(pasteNote.isError ? Color.red : Color.secondary)
      }
    } header: {
      Text("TitleIDs_PasteLink")
        .tvFieldName()
    }
  }

  private var pasteField: some View {
    TextField(text: $model.pasted, prompt: Text(verbatim: "https://…")) {
      Text("TitleIDs_PasteLink")
    }
    // The section's header already says it; on the Mac the label would repeat it.
    .labelsHidden()
    .autocorrectionDisabled()
#if os(iOS) || os(visionOS)
    .textInputAutocapitalization(.never)
    .keyboardType(.URL)
#endif
    .onSubmit { Task { await model.placePasted() } }
    // A pasted address (many characters at once) is read right away: its row, or what is
    // wrong with it. A typed one waits for Return or Save.
    .onChange(of: model.pasted) { old, new in
      guard !new.isEmpty else { return }
      model.pasteNote = nil
      if new.count > old.count + 1 { Task { await model.placePasted() } }
    }
  }

  // MARK: - Found now

  private var foundSection: some View {
    Section {
      if let newCandidates = model.newCandidates {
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
    let isCurrent = TitleIDInput.same(key, candidate.value, model.fields[key])
    let pair = "\(candidate.source):\(candidate.value)"
    let rejected = model.rejections.contains(pair) || (model.loaded.rejected.contains(pair) && !model.accepted.contains(pair))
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
      }
      // Under the name, past the icon.
      pageTitleLine(candidate.url, known: candidate.facts?.name, rejected: rejected)
        .padding(.leading, ServiceIDIcon.side + 8)
      if chosen || rejected {
        Text(chosen ? "TitleIDs_WillSave" : "TitleIDs_WillNotReturn")
          .font(.caption)
          .foregroundStyle(chosen ? Color.blue : Color.red)
          .padding(.leading, ServiceIDIcon.side + 8)
      }
    }
#if os(tvOS)
    HStack(spacing: 24) {
      content
      if candidate.facts != nil {
        Button { shownFind = candidate } label: { Image(systemName: "info") }
          .buttonStyle(.bordered)
          .buttonBorderShape(.circle)
          .accessibilityLabel(Text("Info"))
          .accessibilityIdentifier("piratic.title-ids.find-info")
      }
      decision(name: name, value: candidate.value, key: key, pair: pair, isDecided: chosen || rejected)
    }
    // Up from a cross stops at a decided row too, whose one button is not right above it.
    .focusSection()
    .tvFieldRow()
#else
    HStack(spacing: 8) {
      Button { [openURL] in
        openURL(candidate.url)
      } label: {
        content.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      infoButton(isCard: true) {
        TitleFindCard(service: name, origin: originText(candidate), source: candidate.source, facts: candidate.facts,
                      pageTitle: model.pageTitles.titles[candidate.url], pagePicture: model.pageTitles.pictures[candidate.url])
          // Only a page whose search gave no picture is asked for its own.
          .task { if candidate.facts?.picture == nil { await model.pageTitles.requestPicture(candidate.url) } }
      }
      .accessibilityIdentifier("piratic.title-ids.find-info")
      decision(name: name, value: candidate.value, key: key, pair: pair, isDecided: chosen || rejected)
    }
    // Weak, and never `self`: an opened menu outlives the form (`TitleImagePickerModel.languageMark`).
    .contextMenu {
      Button { [weak model] in
        model?.take(candidate.value, for: key, pair: pair)
      } label: {
        Label("TitleIDs_ThisIsIt", systemImage: "checkmark.circle")
      }
      .disabled(chosen)
      Button(role: .destructive) { [weak model] in
        model?.reject(candidate.value, for: key, pair: pair)
      } label: {
        Label("TitleIDs_NotThis", systemImage: "xmark.circle")
      }
      .systemDestructiveTint()
      .disabled(rejected)
      Divider()
      Button { [openURL] in
        openURL(candidate.url)
      } label: {
        Label("TitleIDs_OpenPage", systemImage: "safari")
      }
    }
#endif
  }

  /// The cross and the checkmark of a find; once decided, the way back.
  @ViewBuilder
  private func decision(name: String, value: String, key: String, pair: String, isDecided: Bool) -> some View {
    HStack(spacing: 14) {
      if isDecided {
        Button { [weak model] in
          model?.undecide(value, for: key, pair: pair)
        } label: {
          decisionMark("arrow.uturn.backward")
        }
        .accessibilityLabel(Text("TitleIDs_Undecide"))
      } else {
        Button { [weak model] in
          model?.reject(value, for: key, pair: pair)
        } label: {
          decisionMark("xmark")
        }
        .accessibilityLabel(Text("TitleIDs_NotThis"))
        Button { [weak model] in
          model?.take(value, for: key, pair: pair)
        } label: {
#if os(tvOS)
          decisionMark("checkmark")
#else
          Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .blue)
            .contentShape(Rectangle())
#endif
        }
#if os(tvOS)
        .buttonStyle(.borderedProminent)
        .tint(.blue)
#endif
        .accessibilityLabel(Text("TitleIDs_ThisIsIt"))
      }
    }
    .accessibilityHint(Text(verbatim: name))
#if os(tvOS)
    // A style of their own: buttons with the form's default one give their focus to the whole row.
    .buttonStyle(.bordered)
    .buttonBorderShape(.circle)
#else
    .font(.title2)
    .buttonStyle(.borderless)
#endif
  }

  /// On Apple TV the button's own plate is the circle.
  private func decisionMark(_ symbol: String) -> some View {
#if os(tvOS)
    Image(systemName: symbol)
#else
    Image(systemName: symbol + ".circle")
      .foregroundStyle(.secondary)
      .contentShape(Rectangle())
#endif
  }

  /// The title the page gives itself, once read; a placeholder while it is being read, nothing
  /// when the page would not say (a captcha, a timeout).
  @ViewBuilder
  private func pageTitleLine(_ url: URL, known: String? = nil, rejected: Bool = false) -> some View {
#if os(tvOS)
    if let known {
      Text(verbatim: known)
        .font(.subheadline)
        .strikethrough(rejected)
        .foregroundStyle(rejected ? Color.secondary : Color.primary)
        .lineLimit(2)
    }
#else
    // The name the search gave already: the page is not asked for it.
    if let title = known ?? model.pageTitles.titles[url] {
      Text(verbatim: title)
        .font(.subheadline)
        .strikethrough(rejected)
        .foregroundStyle(rejected ? Color.secondary : Color.primary)
        .lineLimit(2)
    } else if !model.pageTitles.failed.contains(url) {
      Text(verbatim: "Spider-Man: Brand New Day")
        .font(.subheadline)
        .redacted(reason: .placeholder)
        .task { model.pageTitles.request(url) }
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
    case .search: origin = String(localized: "TitleIDs_FromSearch") + " · " + candidate.via
    case .lookup: origin = String(localized: "TitleIDs_FromLookup") + " · " + candidate.via
    }
    let key = candidate.source == "shikimori" ? "mal" : candidate.source
    guard let stored = model.loaded.ids[key]?.value, !stored.isEmpty else { return origin }
    return TitleIDInput.same(key, candidate.value, stored)
      ? origin + " · " + String(localized: "TitleIDs_Saved")
      : origin + " · " + String(localized: "TitleIDs_StoredOther") + " " + stored
  }

  // MARK: - Rows

#if !os(tvOS)
  /// Its article is not stored: Wikidata's item leads to it in either language.
  @ViewBuilder
  private var wikipediaRow: some View {
    let item = TitleIDInput.normalized("wikidata", model.fields["wikidata"] ?? "")
    if item.hasPrefix("Q") {
      LabeledContent {
        HStack(spacing: 16) {
          ForEach(["ru", "en"], id: \.self) { language in
            if let page = URL(string: "https://www.wikidata.org/wiki/Special:GoToLinkedPage/\(language)wiki/\(item)") {
              Link(TitleImageStack.languageName(language), destination: page)
            }
          }
        }
      } label: {
        HStack(spacing: 8) {
          ServiceIDIcon(key: "wikipedia", name: "Wikipedia")
          Text("TitleIDs_Wikipedia")
        }
      }
    }
  }
#endif

  /// A service's icon, its name, the id. How the id was found and what its page is about sit
  /// behind ⓘ (Sasha 2026-12-26: «ту мач (инфу я не читаю, можно i буковку справа сделать) а
  /// слева иконку»); only an id about to be forgotten says so in the row. No score beside the id
  /// either (Sasha 2026-12-30: «лучше убрать»): the scores have their own section.
  @ViewBuilder
  private func idRow(_ namespace: TitleIDsModel.Namespace) -> some View {
    let stored = model.loaded.ids[namespace.key]
    let forgotten = stored.map { model.rejections.contains("\(namespace.key):\($0.value)") } ?? false
    let isOwnNumber = namespace.key == TitleIDsModel.kinopubRow.key && !model.isExternal
    LabeledContent {
      HStack(spacing: 8) {
        if isOwnNumber {
          Text(verbatim: String(model.target.kinopubID))
            .monospacedDigit()
#if !os(tvOS)
            .textSelection(.enabled)
#endif
        } else {
          TextField(text: Binding(
            get: { model.fields[namespace.key] ?? "" },
            set: { model.fields[namespace.key] = $0 }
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
          .onSubmit { model.tidy(namespace.key) }
          .onChange(of: focusedKey) { old, _ in
            if old == namespace.key { model.tidy(namespace.key) }
          }
          .focused($focusedKey, equals: namespace.key)
        }
        infoButton(warns: stored.map(Self.isDoubtful) ?? false,
                   isEmpty: !hasInfo(namespace, stored: stored),
                   isCard: model.filedFacts(namespace.key) != nil) {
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
#if os(tvOS)
      // The fields start on one line: without the rows' plates their edges are what is seen.
      .frame(width: 340, alignment: .leading)
#endif
    }
    .tvFieldRow()
#if !os(tvOS)
    // «Не то» and the page live in the row's menu (long press, right click), not beside every
    // field (Sasha 2026-12-21).
    .contextMenu {
      if let stored, !isOwnNumber {
        if forgotten {
          Button { [weak model] in
            guard let model else { return }
            model.rejections.remove("\(namespace.key):\(stored.value)")
            if (model.fields[namespace.key] ?? "").isEmpty { model.fields[namespace.key] = stored.value }
          } label: {
            Label("TitleIDs_ThisIsIt", systemImage: "checkmark.circle")
          }
        } else {
          Button(role: .destructive) { [weak model] in
            guard let model else { return }
            model.rejections.insert("\(namespace.key):\(stored.value)")
            if model.fields[namespace.key] == stored.value { model.fields[namespace.key] = "" }
          } label: {
            Label("TitleIDs_NotThis", systemImage: "xmark.circle")
          }
          .systemDestructiveTint()
        }
      }
      if let page = rowPage(namespace.key) {
        if stored != nil, !isOwnNumber { Divider() }
        Button { [openURL] in
          openURL(page)
        } label: {
          Label("TitleIDs_OpenPage", systemImage: "safari")
        }
      }
    }
#endif
  }

  private func hasInfo(_ namespace: TitleIDsModel.Namespace, stored: WorkerTitleIDs.Entry?) -> Bool {
    note(for: namespace.key) != nil || stored.flatMap(Self.methodText) != nil || rowPage(namespace.key) != nil
  }

  /// What ⓘ says: the title the id's page gives itself, how the id was found, what a change does.
  @ViewBuilder
  private func rowInfo(_ namespace: TitleIDsModel.Namespace, stored: WorkerTitleIDs.Entry?) -> some View {
    Text(verbatim: namespace.title)
      .font(.headline)
    // Кинопаб's page wants a sign-in: it would say nothing about the title.
    if namespace.key != TitleIDsModel.kinopubRow.key, model.filedFacts(namespace.key) == nil,
       let page = rowPage(namespace.key) { pageTitleLine(page) }
    if let facts = model.filedFacts(namespace.key) {
      TitleFindCard(service: namespace.title, origin: String(localized: "TitleIDs_FromSearch"), source: namespace.key, facts: facts)
    } else if namespace.key != TitleIDsModel.kinopubRow.key || model.isExternal, let method = stored.flatMap(Self.methodText) {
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
    case "kinopub": model.isExternal ? "TitleIDs_KinopubNote" : "TitleIDs_KinopubOwnNote"
    case "imdb", "tmdb":
      "A changed IMDb or TMDB id downloads the title again; its logo pins are dropped. An empty field keeps the stored id."
    default: nil
    }
  }

  @ViewBuilder
  private func infoButton<Info: View>(warns: Bool = false, isEmpty: Bool = false, isCard: Bool = false,
                                      @ViewBuilder info: @escaping () -> Info) -> some View {
#if !os(tvOS)
    RowInfoButton(warns: warns, isEmpty: isEmpty, isCard: isCard, info: info)
#endif
  }

  /// The page the row's id opens (the worker's table builds it), once the field is left: a
  /// half-typed id is not asked for.
  private func rowPage(_ key: String) -> URL? {
#if os(tvOS)
    return nil
#else
    guard focusedKey != key else { return nil }
    if key == TitleIDsModel.kinopubRow.key {
      return Int(TitleIDInput.normalized(key, model.fields[key] ?? "")).flatMap(kinopubWebURL(itemID:))
    }
    let value = TitleIDInput.normalized(key, model.fields[key] ?? "")
    guard !value.isEmpty else { return nil }
    return ServiceCatalog.shared.page(key, value: value, series: model.kind == "show")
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
}

#if !os(tvOS)
/// ⓘ at a row's trailing edge: what the row's words leave out. `warns`: worth a look.
/// `isEmpty` keeps its place, so the values of all rows end on one line.
struct RowInfoButton<Info: View>: View {
  var warns = false
  var isEmpty = false
  /// A page's card (`TitleFindCard`), too tall to stand beside its button on an iPhone: a sheet
  /// of its height there, a popover wherever there is room.
  var isCard = false
  @ViewBuilder let info: () -> Info
  @State private var isOpen = false
  @State private var cardHeight: CGFloat?

  var body: some View {
    // The binding alone: a row's opened menu keeps the row's buttons for good
    // (`TitleImagePickerModel.languageMark`), and `self` here is `info`, with the whole form.
    Button { [$isOpen] in
      $isOpen.wrappedValue = true
    } label: {
      Image(systemName: "info.circle")
        .foregroundStyle(warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text("Info"))
    .popover(isPresented: $isOpen) {
      if isCard {
#if os(iOS)
        ViewThatFits(in: .vertical) {
          content(maxWidth: .infinity)
          // Large text on a small screen.
          ScrollView { content(maxWidth: .infinity) }
        }
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([cardHeight.map { .height($0) } ?? .medium])
        .presentationDragIndicator(.visible)
#else
        content(maxWidth: 320)
#endif
      } else {
        content(maxWidth: 320)
          .presentationCompactAdaptation(.popover)
      }
    }
    .opacity(isEmpty ? 0 : 1)
    .disabled(isEmpty)
    .accessibilityHidden(isEmpty)
  }

  private func content(maxWidth: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 8) { info() }
      .font(.callout)
      // The row's value is secondary, and the popover would inherit it.
      .foregroundStyle(Color.primary)
      .fixedSize(horizontal: false, vertical: true)
      .padding()
      .padding(.top, isSheet ? 12 : 0)
      .frame(idealWidth: 280, maxWidth: maxWidth, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if isCard { cardHeight = $0 } }
  }

  /// Clear of the sheet's grabber.
  private var isSheet: Bool {
#if os(iOS)
    isCard && UIDevice.current.userInterfaceIdiom == .phone
#else
    false
#endif
  }
}
#endif

/// The Title IDs section's state: it outlives the section, so what was typed stays while an
/// admin looks at the title's pictures.
@Observable
@MainActor
final class TitleIDsModel {
  enum Phase: Equatable { case loading, loaded, failed(String) }

  struct PasteNote: Equatable {
    let text: String
    let isError: Bool
  }

  let target: TitleImagePickerTarget
  private let images: TitleImageRoute
  /// A stand-in for tests.
  private let givenClient: WorkerImageAdminClient?
  /// Ids the app already knows for the title (kino.pub's own, the metadata it loaded):
  /// they fill whatever the worker does not hold yet.
  private let knownIDs: [String: String]
  /// Title type the app knows, `show` / `movie`, when the worker has none.
  private let knownKind: String?
  /// The pages the page's sources point at, asked again now (`MediaItemModel.titleIDCandidates`).
  let findCandidates: (() async -> [TitleIDCandidate])?

  private(set) var phase: Phase = .loading
  @ObservationIgnored private var loading: Task<Void, Never>?
  private(set) var loaded = WorkerTitleIDs(ids: [:], kind: nil)
  var fields: [String: String] = [:]
  /// The fields as the form opened: the worker's ids and the ones the page knows.
  private var opened: [String: String] = [:]
  /// Services with a row: the ones that had an id, and the ones given one here. A field
  /// emptied while editing keeps its row.
  private var shown: Set<String> = []
  var kind = "show"
  private(set) var isSaving = false
  var error: String?
  private(set) var candidates: [TitleIDCandidate]?
  /// What the worker's own search filed under the title while the form was open: it joins the
  /// rows, whichever of the two answers (the ids, the search) comes last.
  private var filed: [WorkerFoundID] = []
  /// The search filed ids under the title: its page has not seen them.
  @ObservationIgnored var onFiled: () -> Void = {}
  /// `source:value` a person said is another title's: forgotten and kept off on save.
  var rejections: Set<String> = []
  /// `source:value` the worker holds as rejected that a person took back («Это оно»).
  var accepted: Set<String> = []
  var pasted = ""
  /// What became of the pasted link: the row it went to, or what is wrong with it.
  var pasteNote: PasteNote?
#if !os(tvOS)
  @ObservationIgnored let pageTitles = PageTitles()
#endif

  init(target: TitleImagePickerTarget, images: TitleImageRoute, knownIDs: [String: String] = [:],
       knownKind: String? = nil, client: WorkerImageAdminClient? = nil,
       findCandidates: (() async -> [TitleIDCandidate])? = nil) {
    self.target = target
    givenClient = client
    self.images = images
    self.knownIDs = knownIDs
    self.knownKind = knownKind
    self.findCandidates = findCandidates
  }

#if DEBUG
  /// Preview / fixture: ids already in hand.
  init(target: TitleImagePickerTarget, ids: WorkerTitleIDs, candidates: [TitleIDCandidate]? = nil) {
    self.target = target
    givenClient = nil
    // The fixture reads the worker's public table, so a pasted link is checked as in the app;
    // without a token nothing is saved.
    images = TitleImageRoute(baseURL: UserDefaults.standard.bool(forKey: "PIRATICImagePickerFixture")
      ? BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:)) : nil)
    knownIDs = [:]
    knownKind = nil
    findCandidates = nil
    self.candidates = candidates
    take(ids)
  }
#endif

  /// Something typed or decided here is not saved yet.
  var hasChanges: Bool {
    phase == .loaded && (fields != opened || !rejections.isEmpty || hasPastedLink)
  }

  /// Also the ids only the page knows: Save hands them to the worker.
  var canSave: Bool { hasChanges || (phase == .loaded && !changes.isEmpty) }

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
      .init(key: "plex_slug", title: "Plex Slug", prompt: "slug"),
    ]),
    .init(id: "ratings", title: String(localized: "Ratings"), rows: [
      .init(key: "rottentomatoes", title: "Rotten Tomatoes", prompt: "m/slug · tv/slug"),
      .init(key: "metacritic", title: "Metacritic", prompt: "movie/slug · tv/slug"),
      .init(key: "letterboxd", title: "Letterboxd", prompt: "slug"),
      .init(key: "trakt", title: "Trakt", prompt: ""),
      .init(key: "trakt_slug", title: "Trakt Slug", prompt: "slug"),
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

  struct Group: Hashable {
    let id: String
    let title: String?
    let rows: [Namespace]

    var symbol: String {
      switch id {
      case TitleIDsModel.referenceGroup: "checkmark.seal"
      case "ratings": "star"
      case "watch": "play.rectangle"
      case "tv": "antenna.radiowaves.left.and.right"
      case "anime": "sparkles"
      default: "number"
      }
    }
  }

  /// Ids that open nothing for a viewer: kept because titles are matched by them.
  static let referenceGroup = "reference"
  private static let reference: Set<String> = ["wikidata", "watchmode", "trakt", "trakt_slug", "plex", "plex_slug", "tvdb_slug"]

  struct Namespace: Hashable {
    let key: String
    let title: String
    let prompt: String
  }

  /// Кинопаб's own page of the title, there even when empty: tying a TMDB page to it is the most
  /// basic id of all (Sasha 2026-12-26: «не хватает базового… привязки кинопаба»).
  static let kinopubRow = Namespace(key: "kinopub", title: "Collection_SourceName".localized,
                                            prompt: "kino.watch/item/view/…")

  /// The page is TMDB's: Кинопаб's card of it is a person's to set. On Кинопаб's own page the
  /// number is what the page is.
  var isExternal: Bool { target.kinopubID <= 0 }

  /// The rows on screen: Кинопаб, and services that have an id.
  var sections: [Group] {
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
        ("base", nil), ("ratings", String(localized: "Ratings")), ("watch", String(localized: "MediaItem_WhereToWatch")),
        ("tv", String(localized: "TitleIDs_TV")), ("anime", String(localized: "Anime")),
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
      // The fixed groups do not name them all: the ids say which more there are.
      let known = Set(groups.flatMap(\.rows).map(\.key))
      let rows = groups[base].rows + loaded.ids.keys.filter { Self.reference.contains($0) && !known.contains($0) }.sorted()
        .map { Namespace(key: $0, title: $0.capitalized, prompt: "") }
      groups[base] = Group(id: "base", title: nil, rows: [Self.kinopubRow] + rows.filter { !Self.reference.contains($0.key) })
      let reference = rows.filter { Self.reference.contains($0.key) }
      if !reference.isEmpty {
        groups.insert(Group(id: Self.referenceGroup, title: String(localized: "TitleIDs_Reference"), rows: reference), at: base + 1)
      }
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
    givenClient ?? WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)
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

  /// Puts the pasted link into its service's row. False when it is no page we can keep: the
  /// link stays in the field with the reason under it.
  @discardableResult
  func placePasted() async -> Bool {
    let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return true }
    let catalog = ServiceCatalog.shared
    var parsed = catalog.parse(text)
    if parsed == nil, let page = ServiceCatalog.wikipediaPage(text), let baseURL = images.baseURL {
      // An article goes in as its Wikidata item (Sasha 2027-01-01).
      let item: String?
      var problem = String(localized: "TitleIDs_PasteNotTitle \(Self.wikipedia)")
      do {
        item = try await ServiceCatalog.wikidataItem(ofWikipedia: page, baseURL: baseURL)
      } catch {
        item = nil
        problem = String(localized: "TitleIDs_PasteNoAnswer \(Self.wikipedia)")
      }
      guard isStillPasted(text) else { return !hasPastedLink }
      guard let item else {
        pasteNote = PasteNote(text: problem, isError: true)
        return false
      }
      parsed = ("wikidata", item)
    } else if parsed == nil, catalog.problem(text) != .notALink || catalog.services.isEmpty {
      // A service the worker learned since the table was read (it is kept for a day).
      await catalog.refresh(baseURL: images.baseURL, force: true)
      guard isStillPasted(text) else { return !hasPastedLink }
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

  /// False once the field holds something else: emptied by the same link's other reading (Save
  /// pressed while a paste was still being read), or edited meanwhile.
  private func isStillPasted(_ text: String) -> Bool {
    text == pasted.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static var wikipedia: String { String(localized: "TitleIDs_Wikipedia") }

  private static func problemText(_ problem: ServiceCatalog.LinkProblem) -> String {
    switch problem {
    case .notALink: String(localized: "TitleIDs_PasteNotLink")
    case .unknownSite(let host): String(localized: "TitleIDs_PasteUnknownSite \(host)")
    case .notATitle(let service) where service.key == "youtube": String(localized: "TitleIDs_PasteYouTube")
    case .notATitle(let service): String(localized: "TitleIDs_PasteNotTitle \(service.name)")
    }
  }

  /// A person said the page is another title's: forgotten and kept off on save.
  func reject(_ value: String, for key: String, pair: String) {
    giveBack(value, for: key)
    rejections.insert(pair)
    accepted.remove(pair)
  }

  /// A find neither taken nor rejected after all: the row holds what it did.
  func undecide(_ value: String, for key: String, pair: String) {
    giveBack(value, for: key)
    rejections.remove(pair)
    accepted.remove(pair)
  }

  private func giveBack(_ value: String, for key: String) {
    guard TitleIDInput.same(key, value, fields[key]) else { return }
    fields[key] = opened[key]
    if opened[key] == nil { shown.remove(key) }
  }

  /// The found pages the form did not open with: an id that is saved (or already in its row)
  /// and one rejected before have nothing left to decide (Sasha 2026-12-25: «переоткрываю… там
  /// все равно "найдено сейчас" после сохранения»). Nor has another value of a service whose id a person
  /// set, or one the title holds beside the row's. Nil while searching.
  var newCandidates: [TitleIDCandidate]? {
    candidates?.filter { candidate in
      let key = candidate.source == "shikimori" ? "mal" : candidate.source
      return !TitleIDInput.same(key, candidate.value, opened[key])
        && !TitleIDInput.isOtherForm(key, candidate.value, opened[key])
        && loaded.ids[key]?.method != "manual"
        && !loaded.also.contains("\(candidate.source):\(candidate.value)")
        && !loaded.rejected.contains("\(candidate.source):\(candidate.value)")
    }
  }

  /// A person said the id is this title's: it goes to its row.
  func take(_ value: String, for key: String, pair: String) {
    fields[key] = value
    shown.insert(key)
    rejections.remove(pair)
    accepted.insert(pair)
  }

  /// The form looks for ids when it opens: the page's own sources, the worker's search, or both.
  var searches: Bool { candidates != nil || findCandidates != nil || client != nil }

  func search() async {
    guard searches, candidates == nil else { return }
    let client = client
    let kinopubID = target.kinopubID
    // The sites themselves, asked by the worker, beside the pages the page already points at.
    async let asked: [WorkerFoundID] = (try? await client?.findIDs(kinopubID: kinopubID)) ?? []
    let pages = await findCandidates?() ?? []
    let found = await asked
    // The section was left meanwhile: a cut-off search is asked again on the next visit.
    guard !Task.isCancelled else { return }
    filed = found.filter(\.saved)
    if !filed.isEmpty { onFiled() }
    if phase == .loaded { placeFiled() }
    let catalog = ServiceCatalog.shared
    var seen = Set(pages.map(\.id))
    let offered: [TitleIDCandidate] = found.filter { !$0.saved }.compactMap { item in
      guard let url = item.url, seen.insert("\(item.source):\(item.value)").inserted else { return nil }
      return TitleIDCandidate(source: item.source, value: item.value, origin: item.byName ? .search : .lookup,
                              via: catalog.service(item.via)?.name ?? Self.viaNames[item.via] ?? item.via, url: url,
                              facts: item.facts)
    }
    candidates = offered + pages
  }

  /// What the search told of an id it found by name and filed by itself just now, while the row
  /// still holds that id.
  func filedFacts(_ key: String) -> TitleIDFacts? {
    filed.first { $0.byName && ($0.source == "shikimori" ? "mal" : $0.source) == key && $0.value == fields[key] }?.facts
  }

  /// Whose answer an id was, where it is not a service of the table.
  private static let viaNames = ["imdb": "IMDb", "kinopoisk": "Кинопоиск", "tmdb": "TMDB"]

  /// Ids the worker filed just now sit in their rows as saved ones: nothing typed is touched.
  private func placeFiled() {
    guard !filed.isEmpty else { return }
    var ids = loaded.ids
    for item in filed {
      let key = item.source == "shikimori" ? "mal" : item.source
      if ids[key] == nil { ids[key] = WorkerTitleIDs.Entry(value: item.value, method: item.via) }
      guard ids[key]?.value == item.value else { continue }
      if (opened[key] ?? "").isEmpty {
        if (fields[key] ?? "").isEmpty { fields[key] = item.value }
        opened[key] = item.value
      }
      shown.insert(key)
    }
    loaded = WorkerTitleIDs(ids: ids, kind: loaded.kind, rejected: loaded.rejected, also: loaded.also)
  }

  func tidy(_ key: String) {
    guard let value = fields[key] else { return }
    var tidied = TitleIDInput.normalized(key, value)
    // A pasted page of a service the fixed rules do not know: the worker's table reads it.
    if tidied.contains("://"), let found = ServiceCatalog.shared.parse(tidied, only: key) { tidied = found.value }
    if tidied != value { fields[key] = tidied }
  }

  private var hasPastedLink: Bool {
    !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// The ask belongs to the editor, not to the section on screen: a section left and opened again
  /// joins it, where its own `.task` cut it off and the form said «cancelled» (Sasha 2027-01-02).
  func load(force: Bool = false) async {
    guard phase != .loaded || force else { return }
    let task = loading ?? Task {
      await ask()
      loading = nil
    }
    loading = task
    await task.value
  }

  private func ask() async {
    guard let client else {
      phase = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      return
    }
    phase = .loading
    // The rows are the worker's table: asked once a day, kept on the device.
    await ServiceCatalog.shared.refresh(baseURL: images.baseURL)
    do {
      take(try await client.titleIDs(kinopubID: target.kinopubID))
    } catch {
      phase = .failed(WorkerAdminErrorText.text(error))
    }
  }

  private func take(_ ids: WorkerTitleIDs) {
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
    placeFiled()
    phase = .loaded
  }

  /// What a save leaves to do once the window is gone.
  struct Saved {
    /// IMDb or TMDB changed: the title is resolved again from them.
    let resolvesAgain: Bool
    let imdb: String?
    let kinopoisk: Int?
  }

  /// Links the ids and forgets the rejected ones. Nil: not all of it was saved, `error` or the
  /// note under the pasted link says why.
  func save() async -> Saved? {
    guard let client else { return nil }
    // A link still in the field is part of the save; one we cannot keep stops it, with the
    // reason under the field, instead of closing the form without it.
    if hasPastedLink {
      isSaving = true
      let placed = await placePasted()
      isSaving = false
      guard placed else { return nil }
    }
    let changes = changes
    let reject: [(source: String, value: String)] = rejections.sorted().compactMap { pair in
      guard let colon = pair.firstIndex(of: ":") else { return nil }
      return (String(pair[..<colon]), String(pair[pair.index(after: colon)...]))
    }
    let saved = Saved(resolvesAgain: changes["imdb"] != nil || changes["tmdb"] != nil,
                      imdb: changes["imdb"] ?? fields["imdb"],
                      kinopoisk: (changes["kinopoisk"] ?? fields["kinopoisk"]).flatMap(Int.init))
    guard !changes.isEmpty || !reject.isEmpty else { return saved }
    let kinopubID = target.kinopubID
    isSaving = true
    error = nil
    do {
      if !changes.isEmpty {
        _ = try await client.link(kinopubID: kinopubID, ids: changes, kind: kind)
      }
    } catch {
      isSaving = false
      self.error = WorkerAdminErrorText.text(error)
      return nil
    }
    do {
      if !reject.isEmpty {
        // Only the rejected values go: an id another editor pinned meanwhile stays.
        _ = try await client.unlink(kinopubID: kinopubID, sources: [], reject: reject)
      }
    } catch {
      // The ids are saved, the rejections are not: the form shows what the worker holds now.
      isSaving = false
      let message = String(localized: "TitleIDs_RejectFailed") + " " + WorkerAdminErrorText.text(error)
      await load(force: true)
      self.error = message
      return nil
    }
    isSaving = false
    // The next opening goes to Кинопаб's page of the title, or no longer does.
    if let card = changes["kinopub"].flatMap(Int.init) {
      ExternalTitle.kinoPubHints[kinopubID] = card
    } else if reject.contains(where: { $0.source == "kinopub" }) {
      ExternalTitle.kinoPubHints[kinopubID] = 0
    }
    // Saved is saved: the next section's failure keeps the window open, and a second Save must
    // not send these again.
    adopt(changes: changes, rejected: reject.map { "\($0.source):\($0.value)" })
    return saved
  }

  private func adopt(changes: [String: String], rejected: [String]) {
    var ids = loaded.ids.filter { !rejected.contains("\($0.key):\($0.value.value)") }
    for (key, value) in changes { ids[key] = WorkerTitleIDs.Entry(value: value, method: "manual") }
    loaded = WorkerTitleIDs(ids: ids, kind: kind, rejected: loaded.rejected.subtracting(accepted).union(rejected),
                            also: loaded.also.subtracting(rejected))
    opened = fields
    rejections = []
    accepted = []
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
    let value = ServiceCatalog.unwrapped(raw).trimmingCharacters(in: .whitespacesAndNewlines)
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

  /// Prime Video gives one title a GTI, a 26-sign id and a store number, and its page opens by any:
  /// Wikidata's and «Где смотреть»'s never meet, so the find came back on every opening. Only two of
  /// one form are two pages.
  static func isOtherForm(_ key: String, _ one: String, _ other: String?) -> Bool {
    guard key == "primevideo", let other, !other.isEmpty else { return false }
    func form(_ value: String) -> Int {
      value.hasPrefix("amzn1.") ? 0 : value.count == 10 && value.hasPrefix("B0") ? 1 : 2
    }
    return form(one) != form(other)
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
  /// The pages' own pictures (`og:image`), asked for when a find's ⓘ opens and its search gave none.
  private(set) var pictures: [URL: Image] = [:]
  @ObservationIgnored private var askedPictures: Set<URL> = []
  @ObservationIgnored private var asked: Set<URL> = []
  @ObservationIgnored private var queue: [URL] = []
  @ObservationIgnored private var running = 0

  func request(_ url: URL) {
    guard asked.insert(url).inserted else { return }
    queue.append(url)
    pump()
  }

  func requestPicture(_ url: URL) async {
    guard askedPictures.insert(url).inserted else { return }
    let provider = LPMetadataProvider()
    provider.timeout = 10
    // The picture's bytes are read in the callback: the item provider itself is not Sendable.
    let data: Data? = await withCheckedContinuation { continuation in
      provider.startFetchingMetadata(for: url) { metadata, _ in
        guard let item = metadata?.imageProvider else { return continuation.resume(returning: nil) }
        _ = item.loadDataRepresentation(for: .image) { data, _ in continuation.resume(returning: data) }
      }
    }
    withExtendedLifetime(provider) {}
#if os(macOS)
    if let image = data.flatMap(NSImage.init(data:)) { pictures[url] = Image(nsImage: image) }
#else
    if let image = data.flatMap(UIImage.init(data:)) { pictures[url] = Image(uiImage: image) }
#endif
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
