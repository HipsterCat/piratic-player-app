//
//  ConnectionTestSection.swift
//  Piratic
//
//  Settings › Network › «Тест соединения»: whether Кинопаб, the pictures and the video get
//  through, and what to do when one does not. The checks are `ConnectionTest`'s.
//

import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMetadata
import SwiftUI

/// One run of the test, shared by the iOS / macOS section and the tvOS rows.
@MainActor
@Observable
final class ConnectionTestModel {
  enum Part: CaseIterable, Identifiable {
    case api, pictures, video, netherlands, russia
    var id: Self { self }
    var titleKey: String {
      switch self {
      case .api: "ConnectionTest_API"
      case .pictures: "ConnectionTest_Pictures"
      case .video: "ConnectionTest_Video"
      case .netherlands: "ConnectionTest_Server_Netherlands"
      case .russia: "ConnectionTest_Server_Russia"
      }
    }

    init(_ server: ConnectionTest.VideoServer) {
      self = switch server {
      case .netherlands: .netherlands
      case .russia: .russia
      }
    }
  }

  private(set) var outcomes: [Part: ConnectionTest.Outcome] = [:]
  private(set) var verdict: ConnectionTest.Verdict?
  private var servers: [ConnectionTest.VideoServer: ConnectionTest.Outcome] = [:]
  private(set) var isRunning = false
  /// The video needs an account, which there was none of.
  private(set) var skippedVideo = false

  /// `update` runs after each part (tvOS redraws its rows by hand).
  func run(isSignedIn: Bool, content: VideoContentService, settings: DeviceSettings?,
           update: () -> Void = {}) async {
    guard !isRunning else { return }
    isRunning = true
    outcomes = [:]
    servers = [:]
    verdict = nil
    skippedVideo = false
    update()

    async let apiOutcome = ConnectionTest.api(AppContext.apiHosts.hosts)
    async let pictureOutcomes = ConnectionTest.pictures(Self.pictures)
    let api = await apiOutcome
    withAnimation { outcomes[.api] = api }
    update()
    let pictures = await pictureOutcomes
    withAnimation { outcomes[.pictures] = ConnectionTest.summary(pictures) }
    update()

    // After the rest, so that they do not share the line with it. Its link comes from the API.
    var video: ConnectionTest.Outcome?
    if let url = Self.debugVideo {
      video = await ConnectionTest.video(url)
    } else if isSignedIn, api.isWorking {
      if let url = await Self.videoURL(content) {
        video = await ConnectionTest.video(url)
      } else {
        video = .failed(host: nil, .noLink)
      }
    } else {
      skippedVideo = true
    }
    withAnimation { outcomes[.video] = video }
    update()

    func show(_ server: ConnectionTest.VideoServer, _ speed: ConnectionTest.Outcome) {
      withAnimation { outcomes[Part(server)] = speed }
      update()
    }
    if sample == nil {
      servers = await ConnectionTest.servers(current: settings.flatMap(ServerLocationAuto.current), update: { show($0, $1) })
    } else {
      servers = [.netherlands: .works(host: "nl.example.com", milliseconds: 90, megabitsPerSecond: 90),
                 .russia: .works(host: "ru.example.com", milliseconds: 90, megabitsPerSecond: 9)]
      servers.forEach { show($0.key, $0.value) }
    }
    let verdict = ConnectionTest.verdict(api: api, pictures: pictures, video: video)
    withAnimation {
      self.verdict = verdict
      isRunning = false
    }
    update()
    // Shared logs must not name the viewer's own mirror.
    let result = LogRedaction.hidingHosts(in: "api=\(api) pictures=\(pictures) video=\(String(describing: video)) servers=\(servers)")
    Logger.app.notice("connection test: \(result, privacy: .public)")
  }

  /// One poster from each place pictures come from: our server under its two names, then
  /// Кинопаб's own hosts.
  private static var pictures: [[URL]] {
    let item = 113263
    let ours = ["ImageBaseURL", "TMDBProxyBaseURL"].compactMap {
      (Bundle.main.object(forInfoDictionaryKey: $0) as? String).flatMap(URL.init(string:))?
        .appending(path: "img/poster/by/kinopub/\(item)")
        .appending(queryItems: [URLQueryItem(name: "w", value: "342")])
    }
    let kinopub = KinoPubArtworkCDN.hosts.compactMap { URL(string: "https://\($0)/poster/item/big/\(item).jpg") }
    return [ours, kinopub]
  }

  /// A popular film's file. The link is asked for anew: it is signed for the IP address.
  private static func videoURL(_ content: VideoContentService) async -> URL? {
    guard let film = try? await content.fetch(shortcut: .popular, contentType: .movie, page: nil, perPage: 1).items.first,
          let media = try? await content.fetchDetails(for: String(film.id), excludeLinks: true).item.videos?.first?.id,
          let links = try? await content.fetchMediaLinks(mediaId: media) else { return nil }
    return ConnectionTest.videoFile(in: links.files)
  }

  /// `-PIRATICConnectionTestVideo <url>`: the video part without an account.
  private static var debugVideo: URL? {
#if DEBUG
    UserDefaults.standard.string(forKey: "PIRATICConnectionTestVideo").flatMap(URL.init(string:))
#else
    nil
#endif
  }

  /// `-PIRATICConnectionTestServers YES`: a made-up account on the slower server, to see the
  /// choice without signing in. The servers are not measured and the choice is not sent; the
  /// other checks run as usual.
  private var sample: DeviceSettings? = {
#if DEBUG
    guard UserDefaults.standard.bool(forKey: "PIRATICConnectionTestServers") else { return nil }
    return DeviceSettings(serverLocation: 2, serverLocationOptions: [.init(id: 1, label: "Нидерланды"),
                                                                     .init(id: 2, label: "Россия")])
#else
    return nil
#endif
  }()

  /// Only ever after a press. `save` puts the choice into the account.
  func choose(_ server: Int, save: (Int) -> Void) {
    if sample == nil { save(server) } else { sample?.serverLocation = server }
  }

  // MARK: - Words

  /// «120 мс», «85 Мбит/с», «Нет ответа». Nil: nothing to say yet.
  func value(_ part: Part) -> String? {
    guard let outcome = outcomes[part] else {
      guard part == .video, skippedVideo else { return nil }
      return String(localized: "ConnectionTest_NotChecked")
    }
    switch outcome {
    case .works(_, let milliseconds, let speed):
      if let speed {
        return String(format: String(localized: "ConnectionTest_Speed %@"),
                      speed.formatted(.number.precision(.fractionLength(speed < 10 ? 1 : 0))))
      }
      return String(format: String(localized: "Settings_Network_Milliseconds %lld"), Int64(milliseconds))
    case .failed(_, let failure):
      return Self.text(failure)
    }
  }

  func host(_ part: Part) -> String? {
    switch outcomes[part] {
    case .works(let host, _, _): host
    case .failed(let host, _): host
    case nil: nil
    }
  }

  func isFailed(_ part: Part) -> Bool { outcomes[part]?.isWorking == false }

  private static func text(_ failure: ConnectionTest.Failure) -> String {
    switch failure {
    case .offline: String(localized: "ConnectionTest_Offline")
    case .addressNotFound: String(localized: "ConnectionTest_AddressNotFound")
    case .cannotConnect: String(localized: "ConnectionTest_CannotConnect")
    case .notSecure: String(localized: "ConnectionTest_NotSecure")
    case .silent: String(localized: "Settings_Network_NoAnswer")
    case .cutOff: String(localized: "ConnectionTest_CutOff")
    case .refused(let status): String(format: String(localized: "ConnectionTest_Refused %lld"), Int64(status))
    case .foreignPage: String(localized: "ConnectionTest_ForeignPage")
    case .noLink: String(localized: "ConnectionTest_NoLink")
    }
  }

  /// The server worth changing to, when it is one of the account's and not in use already.
  func serverToChoose(_ settings: DeviceSettings?) -> DeviceSettingOption? {
    guard !isRunning, let settings = settings ?? sample, let current = ServerLocationAuto.current(in: settings),
          case .choose(let server) = ConnectionTest.advice(servers, current: current) else { return nil }
    return ServerLocationAuto.option(for: server, in: settings)
  }

  static func chooseTitle(_ option: DeviceSettingOption) -> String {
    String(format: String(localized: "ConnectionTest_ChooseServer %@"), option.label)
  }

  /// Under the rows: what the test does, then what it found and what helps. `settings` are the
  /// account's, nil without one.
  func note(_ settings: DeviceSettings?) -> String {
    guard !isRunning, verdict != .nothingAnswers else { return finding }
    return [finding, serverHint((settings ?? sample).flatMap(ServerLocationAuto.current))].compactMap { $0 }.joined(separator: " ")
  }

  private func serverHint(_ current: ConnectionTest.VideoServer?) -> String? {
    switch ConnectionTest.advice(servers, current: current) {
    case .keep(.netherlands): String(localized: "ConnectionTest_Keep_Netherlands")
    case .keep(.russia): String(localized: "ConnectionTest_Keep_Russia")
    case .choose(.netherlands): String(localized: "ConnectionTest_Choose_Netherlands")
    case .choose(.russia): String(localized: "ConnectionTest_Choose_Russia")
    case .either: String(localized: "ConnectionTest_EitherServer")
    case .allSlow: String(localized: "ConnectionTest_ServersSlow")
    case .noneAnswers: String(localized: "ConnectionTest_NoServerAnswers")
    case nil: nil
    }
  }

  private var finding: String {
    switch verdict {
    case nil: String(localized: "ConnectionTest_Footer")
    case .allWorks where skippedVideo: String(localized: "ConnectionTest_AllWorksNoVideo")
    case .allWorks: String(localized: "ConnectionTest_AllWorks")
    case .nothingAnswers: String(localized: "ConnectionTest_NothingAnswers")
    case .kinopubDoesNotAnswer: String(localized: "ConnectionTest_KinopubDoesNotAnswer")
    case .noPictures: String(localized: "ConnectionTest_NoPictures")
    case .noVideo: String(localized: "ConnectionTest_NoVideo")
    case .noPicturesNoVideo: String(localized: "ConnectionTest_NoPicturesNoVideo")
    case .slowVideo: String(localized: "ConnectionTest_SlowVideo")
    }
  }
}

#if !os(tvOS)
struct ConnectionTestSection: View {
  let isSignedIn: Bool
  let content: VideoContentService
  /// The account's video server and its choices, once known.
  let settings: DeviceSettings?
  let chooseServer: (Int) -> Void

  @State private var test = ConnectionTestModel()

  var body: some View {
    Section {
      ForEach(ConnectionTestModel.Part.allCases) { part in
        LabeledContent {
          value(part)
        } label: {
          Text(LocalizedStringKey(part.titleKey))
          if let host = test.host(part) {
            Text(verbatim: host)
          }
        }
      }
    } header: {
      Text("ConnectionTest_Title")
    } footer: {
#if os(macOS)
      SettingsGroupFooter { note } buttons: { buttons }
#else
      note
#endif
    }
#if !os(macOS)
    Section { buttons }
#endif
  }

  @ViewBuilder
  private func value(_ part: ConnectionTestModel.Part) -> some View {
    if let text = test.value(part) {
      Text(verbatim: text)
        .monospacedDigit()
        .foregroundStyle(test.isFailed(part) ? Color.red : Color.secondary)
    } else if test.isRunning {
      ProgressView()
        .controlSize(.small)
    }
  }

  private var note: some View {
    Text(verbatim: test.note(settings))
      .contentTransition(.opacity)
  }

  @ViewBuilder
  private var buttons: some View {
    if let option = test.serverToChoose(settings) {
      Button(ConnectionTestModel.chooseTitle(option)) { test.choose(option.id, save: chooseServer) }
    }
    Button("ConnectionTest_Run") {
      Task { await test.run(isSignedIn: isSignedIn, content: content, settings: settings) }
    }
    .disabled(test.isRunning)
  }
}

#Preview {
  Form {
    ConnectionTestSection(isSignedIn: false, content: VideoContentServiceMock(), settings: nil) { _ in }
  }
  .formStyle(.grouped)
}
#endif
