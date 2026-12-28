#if os(tvOS) && DEBUG
//
//  TVSearchFixtureRoot.swift
//  Piratic
//
//  DEBUG `-PIRATICSearchFixture`: the tvOS search screen as production has it — first tab
//  of a `.tabBarOnly` `TabView`, the system keyboard, suggestions, our results page — with
//  the templates gallery's posters for any query and no session. For layout tests of the
//  results against both system keyboards (`-ForceGridKeyboard YES` puts it on the left).
//
//  With `-tvNavigationStyle sidebar` it is the sidebar shell instead
//  (`TVSearchSidebarFixtureRoot`).
//

import Network
import PiraticLogging
import PiraticUI
import SwiftUI

struct TVSearchFixtureRoot: View {
  @State private var tab = DebugLaunch.searchFixtureStartOnWatchNow ? 1 : 0
  @State private var text = DebugLaunch.searchQuery ?? "ма"

  var body: some View {
    if TVNavigationStyle.current == .sidebar {
      TVSearchSidebarFixtureRoot()
    } else {
      tabRoot
    }
  }

  /// Pre-warm runs before the `TabView` builds Search, so the keyboard is already stood up.
  private var tabRoot: some View {
    TVSearchChrome.prewarm()
    return TabView(selection: $tab) {
      Tab(value: 0) {
        if tab == 0 {
          TVSearchPage(
            sections: DebugLaunch.searchFixtureTopCards
              ? TVPageTemplatesGallery.searchSectionsWithTopCards
              : TVPageTemplatesGallery.searchSections,
            text: text,
            placeholder: "Search".localized,
            suggestions: [TVSearchSuggestion("Нолан", kind: .recent),
                          TVSearchSuggestion("Тарантино", kind: .suggested),
                          TVSearchSuggestion("Вильнёв", kind: .suggested)],
            // As `SearchView`: the sources come with the third letter.
            scopes: text.count >= 3 ? ["Все", "TMDB", "Filmix"] : [],
            onTextChange: { text = $0 },
            onSelect: { _, _ in }
          )
        }
      } label: {
        Image(systemName: "magnifyingglass")
      }
      Tab(value: 1) {
        Color.clear
      } label: {
        Text("Watch Now")
      }
    }
    .tabViewStyle(.tabBarOnly)
  }
}

/// Search in the sidebar shell (`TabsNavigationView.tvSidebar`), as a signed-in viewer opens it
/// from Home: filters, then a skeleton, then a grid whose covers come one by one, and the
/// suggestion row replaced once. The covers are served by the app itself, each with its own delay.
///
/// `-PIRATICSearchFixtureGridDelay s`: the grid after Search appears (0.7), 0 = there already.
/// `-PIRATICSearchFixtureCoverDelay s`: the slowest cover (1.5).
/// `-PIRATICSearchFixtureAdded n`: the list was kept too long, and on the visit
/// `-PIRATICSearchFixtureAddedVisit` (1) its fresh answer has n new titles in front,
/// `-PIRATICSearchFixtureAddedDelay s` after Search appears. Their covers take a second.
private struct TVSearchSidebarFixtureRoot: View {
  @Environment(NavigationState.self) private var navigationState
  @State private var covers: FixtureCovers?
  @State private var showsGrid = Self.gridDelay == 0
  @State private var chromeReady = false
  @State private var visits = 0
  @State private var added = 0
  @State private var suggestions = ["Нолан", "Тарантино", "Вильнёв", "Киану Ривз"]

  private static var gridDelay: Double { value("PIRATICSearchFixtureGridDelay", 0.7) }
  private static var coverDelay: Double { value("PIRATICSearchFixtureCoverDelay", 1.5) }
  private static func value(_ key: String, _ standard: Double) -> Double {
    UserDefaults.standard.object(forKey: key) == nil ? standard : UserDefaults.standard.double(forKey: key)
  }

  var body: some View {
    if let covers {
      shell(covers)
        .overlay(alignment: .topTrailing) { PosterProbeView().frame(width: 2, height: 2) }
    } else {
      Color.clear.task {
        TVSearchChrome.prewarm()
        covers = await FixtureCovers.start()
      }
    }
  }

  private func shell(_ covers: FixtureCovers) -> some View {
    TabView(selection: Binding(get: { navigationState.shownTab }, set: { tab in
      if tab == .search { measureStall(); navigationState.enterSearch() } else { navigationState.selectedTab = tab }
    })) {
      Tab("Search", systemImage: "magnifyingglass", value: NavigationTabs.search, role: .search) {
        search(covers)
      }
      Tab("Home", systemImage: "house", value: NavigationTabs.home) {
        RouteStack(tab: .home) {
          TVPage(sections: [.posters(id: "home", title: "Home", cards: cards(covers, from: 9000, count: 8)),
                            .posters(id: "home2", title: "More", cards: cards(covers, from: 9100, count: 8))],
                 accessibilityID: "piratic.page.home",
                 onSelect: { _, _ in })
        }
      }
      Tab("Settings", systemImage: "gear", value: NavigationTabs.settings) {
        Button("Settings") {}
      }
    }
    .tabViewStyle(.sidebarAdaptable)
    .onChange(of: navigationState.selectedTab, initial: true) { navigationState.showSelectedPlace() }
    .onChange(of: navigationState.shownTab) { navigationState.shownPlaceDidAppear() }
  }

  /// What the main thread could not answer in the two seconds after Search is asked for.
  private func measureStall() {
    let meter = MainThreadStallMeter()
    meter.start()
    Task {
      try? await Task.sleep(for: .seconds(2))
      NSLog("TVSEARCH stall: %@", meter.stop().description)
    }
  }

  /// Wrapped as `SearchView.tvBody` wraps it.
  private func search(_ covers: FixtureCovers) -> some View {
    RouteStack(tab: .search) {
      TVSearchPage(
        sections: sections(covers),
        text: "",
        placeholder: "Search".localized,
        suggestions: suggestions.map { TVSearchSuggestion($0, kind: .suggested) },
        onTextChange: { _ in },
        onSelect: { _, item in
          if case .card(let card) = item { navigationState.push(.detailsById(card.itemID)) }
        }
      )
      .onAppear {
        chromeReady = true
        visits += 1
        guard visits == Int(Self.value("PIRATICSearchFixtureAddedVisit", 1)) else { return }
        Task {
          try? await Task.sleep(for: .seconds(Self.value("PIRATICSearchFixtureAddedDelay", 0)))
          added = Int(Self.value("PIRATICSearchFixtureAdded", 0))
        }
      }
      .focusSection()
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
      .task {
        try? await Task.sleep(for: .seconds(Self.gridDelay))
        showsGrid = true
        guard Self.value("PIRATICSearchFixtureAdded", 0) == 0 else { return }
        suggestions = ["Клинт Иствуд", "Avengers: Doomsday", "Джессика Белкин", "Дюна"]
      }
    }
  }

  private func sections(_ covers: FixtureCovers) -> [TVPageSection] {
    let filters = TVPageTemplatesGallery.searchSections.first { $0.kind == .chip }
    guard chromeReady else { return [filters].compactMap { $0 } }
    let grid: TVPageSection = showsGrid
      ? .posters(id: "browse", title: nil, flow: .grid, caption: .always,
               cards: cards(covers, from: 4000, count: added, delay: 1) + cards(covers, from: 5000, count: 60 - added))
      : .placeholder(id: "results", title: nil, kind: .poster, columns: 6, flow: .grid)
    return [filters, grid].compactMap { $0 }
  }

  private func cards(_ covers: FixtureCovers, from first: Int, count: Int, delay: Double? = nil) -> [MediaCard] {
    (0..<count).map { n in
      // Out of order, as a CDN answers: neighbours come at different times.
      let delay = delay ?? Self.coverDelay * Double((n * 7 + 3) % 11) / 10
      return MediaCard(id: first + n, posterURL: covers.url(first + n, delay: delay),
                       title: "Название номер \(n + 1)", year: 2020 + n % 7)
    }
  }
}

/// `TVPosterProbe.report`, read by the UI tests as this element's value.
private struct PosterProbeView: UIViewRepresentable {
  final class Probe: UIView {
    override var accessibilityValue: String? {
      get { window.map(TVPosterProbe.report(in:)) }
      set {}
    }
  }

  func makeUIView(context: Context) -> Probe {
    let view = Probe()
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = true
    view.accessibilityIdentifier = "piratic.poster.probe"
    return view
  }

  func updateUIView(_ view: Probe, context: Context) {}
}

/// Covers from `http://127.0.0.1`, each after the delay its address asks for.
private final class FixtureCovers: Sendable {
  private let listener: NWListener
  private let port: UInt16
  private static let queue = DispatchQueue(label: "piratic.fixture-covers", attributes: .concurrent)

  private init(listener: NWListener, port: UInt16) {
    self.listener = listener
    self.port = port
  }

  /// A new address every launch, so nothing comes from the disk cache.
  private static let run = UUID().uuidString

  func url(_ id: Int, delay: Double) -> String {
    "http://127.0.0.1:\(port)/\(Self.run)/\(id)/\(Int(delay * 1000)).jpg"
  }

  static func start() async -> FixtureCovers? {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    guard let listener = try? NWListener(using: parameters) else { return nil }
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, _, _ in
        let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
        let parts = path.split(separator: "/")
        let id = parts.dropFirst().first.flatMap { Int($0) } ?? 0
        let delay = parts.last.flatMap { Int($0.prefix { $0 != "." }) } ?? 0
        queue.asyncAfter(deadline: .now() + .milliseconds(delay)) {
          let body = picture(id)
          var answer = Data("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
          answer.append(body)
          connection.send(content: answer, contentContext: .finalMessage, isComplete: true,
                          completion: .contentProcessed { _ in connection.cancel() })
        }
      }
    }
    return await withCheckedContinuation { continuation in
      listener.stateUpdateHandler = { [weak listener] state in
        guard case .ready = state, let listener, let port = listener.port?.rawValue else { return }
        listener.stateUpdateHandler = nil
        continuation.resume(returning: FixtureCovers(listener: listener, port: port))
      }
      listener.start(queue: queue)
    }
  }

  private static func picture(_ id: Int) -> Data {
    let size = CGSize(width: 500, height: 750)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
      UIColor(hue: CGFloat(id * 37 % 100) / 100, saturation: 0.6, brightness: 0.7, alpha: 1).setFill()
      context.fill(CGRect(origin: .zero, size: size))
      ("\(id % 1000 + 1)" as NSString).draw(at: CGPoint(x: 180, y: 280), withAttributes: [
        .font: UIFont.systemFont(ofSize: 180, weight: .bold), .foregroundColor: UIColor.white
      ])
    }
  }
}
#endif
