//
//  TVSettingsCatalog.swift
//  Piratic
//
//  tvOS Settings content as TVSettingKit pages (`TVSettingKit.swift`): the categories,
//  their rows, and the bindings from each row to where the value already lives —
//  `@AppStorage` keys, `DeviceSettingsPaneModel`, `IntegrationKeySettingsModel`,
//  `FeatureFlag`. Nothing here is stored twice.
//
//  Every row is a focus stop, read-only ones included: TVSettingKit makes them so, and
//  the left column shows the focused row's description.
//

#if os(tvOS)
import Combine
import Integrations
import ProviderAddon
import SwiftUI
import UIKit
import KinoPubBackend
import PiraticMedia
import PiraticKit
import PiraticUI
import PiraticLogging
import PiraticMetadata

@MainActor
final class TVSettingsCatalog {
  let host = TSKSplitHost()

  private let model: ProfileModel
  private let device = DeviceSettingsPaneModel()
  private let storageModel = StorageSettingsModel()
  private var storageCharts: [String: StorageChartController] = [:]
  private var storagePreviewControllers: [String: UIViewController] = [:]
  private var storageOpening = false
  /// The key of each source that takes one.
  private let keyModels: [Integration: IntegrationKeySettingsModel]
  private let deviceService: DeviceService
  private let errorHandler: ErrorHandler
  private let onLogout: () -> Void
  private let onLanguageChange: (String) -> Void
  /// Whether Kinopub is connected: its server and device pages need an account.
  private let isSignedIn: () -> Bool
  /// Settings › Network › Check Servers: each API host's time to answer.
  private let probe = APIHostProbe()
  private let personalMirror = PersonalMirrorEntry()
  private let connectionTest = ConnectionTestModel()
  /// Puts a SwiftUI page in a hosting controller with the environment it needs: hosted
  /// controllers do not inherit SwiftUI's.
  private let host_: (AnyView) -> UIViewController

  // MARK: - Banner Lab State
  private var bannerPreset: BannerLabPreset = .currentDefault
  private var bannerFocusState: BannerLabFocusState = .unfocused
  private var bannerSampleID: Int = TVPageBannerSamples.primaryID
  private var bannerHasLogo: Bool = true
  private var bannerHasBackdrop: Bool = true
  private var bannerHasPoster: Bool = false
  private var bannerLogoPlacement: TVPageBannerLogoPlacement = TVPageBannerChrome.current.logoPlacement
  private var bannerAlignment: TVPageBannerContentAlignment = TVPageBannerChrome.current.alignment
  private var bannerVerticalAlignment: TVPageBannerVerticalAlignment = TVPageBannerChrome.current.verticalAlignment
  private var bannerShowsPoster: Bool = TVPageBannerChrome.current.showsPoster
  private var bannerScrimChoice: BannerLabScrim = .defaultBottom
  private var bannerBlend: TVPageBannerBlend = TVPageBannerChrome.current.blend
  private var bannerVibrance: Double = Double(TVPageBannerChrome.current.textVibrance)
  private var bannerVibranceEnabled: Bool = TVPageBannerChrome.current.vibranceEnabled
  private var bannerShowsVotes: Bool = TVPageBannerChrome.current.showsRatingVotes
  private var bannerRatingLimit: Int = TVPageBannerChrome.current.ratingMaxCount
  private var bannerFilterNoise: Bool = TVPageBannerChrome.current.filterLowTurnout
  private var bannerFilterDominant: Bool = TVPageBannerChrome.current.filterDominantScore
  private var bannerShowsAggregate: Bool = TVPageBannerChrome.current.showsAggregateScore
  private var bannerAggregateOnly: Bool = TVPageBannerChrome.current.aggregateOnly
  private var bannerDedupAggregate: Bool = TVPageBannerChrome.current.deduplicateSingleSourceAggregate
  private var bannerCustomScores: MediaScores? = nil
  private weak var activeBannerHostView: TVPageBannerPreviewHost?
  private var cachedBannerPreviewController: UIViewController?
  /// «Где смотреть» › Services, by country, once asked (`/v1/watch/providers`).
  private var watchProviders: [String: [WatchProvider]] = [:]
  private let whereToWatch = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:))
    .map { WhereToWatchClient(configuration: MetadataConfiguration(proxyBaseURL: $0)) }
  private var encryptedDNSObserver: AnyCancellable?
  /// «Чувствительные сцены» › topics, once asked (`/v1/dtdd/topics`).
  private var contentTopics: [ContentTopic]?
  private let contentTopicsClient = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:))
    .map { ContentTopicsClient(configuration: MetadataConfiguration(proxyBaseURL: $0)) }

  init(model: ProfileModel,
       kinopoiskKeyProvider: IntegrationKeyProvider,
       deviceService: DeviceService,
       errorHandler: ErrorHandler,
       onLogout: @escaping () -> Void,
       onLanguageChange: @escaping (String) -> Void,
       isSignedIn: @escaping () -> Bool,
       hosting: @escaping (AnyView) -> UIViewController) {
    self.model = model
    self.keyModels = IntegrationKeyProvider.all.merging([.kinopoisk: kinopoiskKeyProvider]) { $1 }
      .reduce(into: [:]) { $0[$1.key] = IntegrationKeySettingsModel(keyProvider: $1.value, integration: $1.key) }
    self.deviceService = deviceService
    self.errorHandler = errorHandler
    self.onLogout = onLogout
    self.onLanguageChange = onLanguageChange
    self.isSignedIn = isSignedIn
    self.host_ = hosting
    bindValues()
  }

  // MARK: - Root

  var rootPage: TSKPage {
    TSKPage(
      title: nil,
      idlePreview: { [unowned self] in self.appPreview() },
      sections: { [unowned self] in
        [TSKSection(rows: Category.root.map { category in
          TSKRow(title: category.title,
                 description: category.tip,
                 kind: .action(pushes: true) { [unowned self] in self.open(category) },
                 previewSymbol: category.symbol)
        })]
      }
    )
  }

  func open(_ category: Category) {
    // Storage & Data reads its sizes first, then pushes its own chart page.
    if category == .storage {
      presentStorage()
      return
    }
    if category.usesDeviceSettings, isSignedIn() {
      Task { [weak self] in
        guard let self, !self.device.hasFetched, !self.device.isLoading else { return }
        await self.device.load(deviceService: self.deviceService, errorHandler: self.errorHandler)
        self.host.reloadPages()
      }
    }
    host.push(page(for: category))
  }

  private func page(for category: Category) -> TSKPage {
    switch category {
    case .about:
      return TSKPage(
        title: category.title,
        customPreview: { [unowned self] _ in self.appPreview() },
        idlePreview: { [unowned self] in self.appPreview() },
        sections: { [unowned self] in self.aboutSections() }
      )
    case .account:
      // The focused source's mark on the left, as Settings › Users and Accounts shows
      // the account's picture.
      return TSKPage(
        title: category.title,
        focusedPreview: { [unowned self] key, description in
          guard let provider = key.flatMap(SourceProvider.init(rawValue:)) else {
            return TSKPreview.make(contentView: TSKPreview.symbolView(category.symbol),
                                   description: TSKPreview.description(description)) ?? UIViewController()
          }
          return self.sourcePreview(provider, description: description)
        },
        sections: { [unowned self] in self.accountSections() }
      )
    case .dataSources:
      // Each source's icon on the left, as Internet Accounts shows them.
      return TSKPage(
        title: category.title,
        focusedPreview: { [unowned self] key, description in
          guard let integration = key.flatMap(Integration.withID) else {
            return TSKPreview.make(contentView: TSKPreview.symbolView(category.symbol),
                                   description: TSKPreview.description(description)) ?? UIViewController()
          }
          return self.integrationPreview(integration, description: description)
        },
        sections: { [unowned self] in self.sections(for: category) }
      )
    default:
      return TSKPage(title: category.title, previewSymbol: category.symbol) { [unowned self] in
        self.sections(for: category)
      }
    }
  }

  private func sections(for category: Category) -> [TSKSection] {
    switch category {
    case .account: accountSections()
    case .server: networkSections()
    case .sync: syncSections()
    case .device: deviceSections()
    case .videoAudio: videoAudioSections()
    case .tabs: tabsSections()
    case .appearance: appearanceSections()
    case .dataSources: dataSourcesSections()
    case .advanced: advancedSections()
    case .storage: []
    case .experiments: experimentsSections()
    case .developer: developerSections()
    case .about: aboutSections()
    }
  }

  // MARK: - Pages

  /// Settings › Accounts: every source this Apple TV plays from, one row each with its
  /// mark, as Settings › Users and Accounts lists accounts (Sasha 2026-12-17: the page is
  /// about sources, not Kinopub alone). Each row goes somewhere — a connected source to
  /// its own page with Sign Out, one that is not to its sign-in — so each has the chevron
  /// and none says «Sign In» on the right; a connected one shows its account name.
  private func accountSections() -> [TSKSection] {
    let soap4me = Soap4meAccount.shared
    let filmix = FilmixAccount.shared
    let lampac = LampacAccount.shared
    SourceAccounts.reload()
    let lampacValue: String? = if lampac.usesBuiltIn {
      "Source_Lampac_BuiltIn".localized
    } else {
      lampac.server.map { $0.baseURL.host() ?? $0.baseURL.absoluteString }
    }
    return [TSKSection(rows: [
      sourceRow(.kinopub, value: isSignedIn() ? nonEmpty(model.userData.username) : nil) { [unowned self] in
        if self.isSignedIn() {
          self.host.push(self.kinopubPage())
        } else {
          SourceConnection.shared.connectKinoPub()
        }
      },
      sourceRow(.soap4me, value: soap4me.session?.login) { [unowned self] in
        if soap4me.isSignedIn {
          self.host.push(self.soap4mePage())
        } else {
          self.presentSourceForm(.soap4me)
        }
      },
      sourceRow(.filmix, value: filmix.username.map { filmix.isPro ? "\($0) · PRO" : $0 }) { [unowned self] in
        if filmix.isSignedIn {
          self.host.push(self.filmixPage())
        } else {
          self.presentSourceForm(.filmix)
        }
      },
      sourceRow(.lampac, value: lampacValue) { [unowned self] in
        if lampac.isSignedIn || lampac.hasBuiltIn {
          self.host.push(self.lampacPage())
        } else {
          self.presentSourceForm(.lampac)
        }
      },
      serverRow(.plex),
      serverRow(.jellyfin),
      serverRow(.emby),
    ])]
  }

  /// Plex, Jellyfin and Emby: the connected servers' names, their page, or the sign-in.
  private func serverRow(_ provider: SourceProvider) -> TSKRow {
    let servers = connectedServers(provider)
    return sourceRow(provider, value: servers.isEmpty ? nil : servers.map(\.name).formatted(.list(type: .and, width: .narrow))) { [unowned self] in
      if self.connectedServers(provider).isEmpty {
        self.presentSourceForm(provider)
      } else {
        self.host.push(self.serverPage(provider))
      }
    }
  }

  private func connectedServers(_ provider: SourceProvider) -> [TVSource] {
    TVSourceStore.shared.servers.filter { $0.kind == provider.tvKind }
  }

  private func sourceRow(_ provider: SourceProvider, value: String?,
                         open: @escaping () -> Void) -> TSKRow {
    TSKRow(title: provider.name,
           description: sourceTip(provider),
           kind: .action(pushes: true, perform: open),
           previewKey: provider.rawValue,
           trailingValue: value,
           image: Self.sourceRowImage(provider))
  }

  private func sourceTip(_ provider: SourceProvider) -> String? {
    switch provider {
    case .kinopub: "Settings_Tip_Kinopub".localized
    case .soap4me: "Settings_Tip_Soap4me".localized
    case .filmix: "Source_Filmix_TVFooter".localized
    case .plex, .jellyfin, .emby: "TVSource_Server_Footer".localized
    case .lampac:
      (LampacAccount.shared.usesBuiltIn ? "Source_Lampac_BuiltIn_Footer" : "Settings_Tip_Lampac").localized
    default: nil
    }
  }

  private func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

  /// Kinopub's own page: the account, what was watched, Sign Out.
  private func kinopubPage() -> TSKPage {
    TSKPage(
      title: SourceProvider.kinopub.name,
      customPreview: { [unowned self] description in self.sourcePreview(.kinopub, description: description) },
      sections: { [unowned self] in
        [
          TSKSection(rows: [
            info("User Name", model.userData.username),
            info("User Subscription", model.userData.subscription.settingsValue),
            info("Registration Date", model.userData.registrationDateFormatted),
          ] + watchStatsRows()),
          TSKSection(rows: [
            TSKRow(title: "Sign Out".localized,
                   description: "Settings_Tip_Logout".localized,
                   kind: .action(pushes: false) { [unowned self] in self.onLogout() }),
          ]),
        ]
      }
    )
  }

  private func soap4mePage() -> TSKPage {
    let soap4me = Soap4meAccount.shared
    return sourcePage(.soap4me) { [unowned self] in
      var rows = [info("User Name", soap4me.session?.login ?? "")]
      if let till = soap4me.session?.till {
        rows.append(info("User Subscription", till.formatted(date: .long, time: .omitted)))
      }
      return [TSKSection(rows: rows),
              TSKSection(rows: [self.signOutRow(.soap4me) { soap4me.signOut() }])]
    }
  }

  private func filmixPage() -> TSKPage {
    let filmix = FilmixAccount.shared
    return sourcePage(.filmix) { [unowned self] in
      [TSKSection(rows: [
        info("User Name", filmix.username ?? ""),
      ] + (filmix.isPro ? [info("User Subscription", "PRO")] : [])),
       TSKSection(rows: [self.signOutRow(.filmix) { filmix.signOut() }])]
    }
  }

  /// Lampac's page: the server in use, another one, back to «наш», disconnect.
  private func lampacPage() -> TSKPage {
    let lampac = LampacAccount.shared
    return sourcePage(.lampac) { [unowned self] in
      let server: String = if lampac.usesBuiltIn {
        "Source_Lampac_BuiltIn".localized
      } else {
        lampac.server.map { $0.baseURL.host() ?? $0.baseURL.absoluteString } ?? ""
      }
      var actions = [
        TSKRow(title: "Source_Lampac_Other".localized,
               description: "Settings_Tip_Lampac".localized,
               kind: .action(pushes: true) { [unowned self] in self.presentSourceForm(.lampac) }),
      ]
      if lampac.hasBuiltIn, !lampac.usesBuiltIn {
        actions.append(TSKRow(title: "Source_Lampac_UseBuiltIn".localized,
                              description: "Source_Lampac_BuiltIn_Footer".localized,
                              kind: .action(pushes: false) { [unowned self] in
                                if lampac.ownServer != nil { lampac.signOut() }
                                lampac.useBuiltIn()
                                self.host.reloadPages()
                              }))
      }
      var sections = [TSKSection(rows: [info("Source_Lampac_Server", server)]), TSKSection(rows: actions)]
      if lampac.isSignedIn, !lampac.usesBuiltIn {
        sections.append(TSKSection(rows: [self.signOutRow(.lampac) { lampac.signOut() }]))
      }
      return sections
    }
  }

  /// A Plex, Jellyfin or Emby page: its servers, one more, disconnect.
  private func serverPage(_ provider: SourceProvider) -> TSKPage {
    sourcePage(provider) { [unowned self] in
      let servers = self.connectedServers(provider)
      return [
        TSKSection(rows: servers.map { self.info("Source_Lampac_Server", $0.name) }),
        TSKSection(rows: [
          TSKRow(title: "Source_Server_Another".localized,
                 kind: .action(pushes: true) { [unowned self] in self.presentSourceForm(provider) }),
        ]),
        TSKSection(rows: [self.signOutRow(provider) { [unowned self] in
          self.connectedServers(provider).forEach { TVSourceStore.shared.remove($0.id) }
        }]),
      ]
    }
  }

  private func sourcePage(_ provider: SourceProvider,
                          sections: @escaping @MainActor () -> [TSKSection]) -> TSKPage {
    TSKPage(
      title: provider.name,
      customPreview: { [unowned self] description in self.sourcePreview(provider, description: description) },
      sections: sections
    )
  }

  /// Sign Out, confirmed; back on Accounts once done.
  private func signOutRow(_ provider: SourceProvider, signOut: @escaping @MainActor () -> Void) -> TSKRow {
    TSKRow(title: "Sign Out".localized,
           kind: .action(pushes: false) { [unowned self] in
             self.confirmSourceSignOut(name: provider.name) { [unowned self] in
               signOut()
               self.host.pop()
             }
           })
  }

  /// A source's sign-in form over Settings, as «Добавить источник» opens it on the Mac.
  private func presentSourceForm(_ provider: SourceProvider) {
    let reload: () -> Void = { [weak self] in self?.host.reloadPages() }
    if provider == .filmix {
      present(FilmixSignInSheet().onDisappear(perform: reload), inStack: false)
    } else if let kind = provider.tvKind {
      present(TVSourceSheet(kind: kind).onDisappear(perform: reload), inStack: false)
    } else {
      present(SourceSignInSheet(provider: provider).onDisappear(perform: reload), inStack: false)
    }
  }

  private func confirmSourceSignOut(name: String, signOut: @escaping @MainActor () -> Void) {
    let alert = UIAlertController(
      title: String(format: "Sign out of %@?".localized, name),
      message: nil,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "Sign Out".localized, style: .destructive) { [weak self] _ in
      signOut()
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  /// The source's mark large in the left column, the account picture's place.
  private func sourcePreview(_ provider: SourceProvider, description: String?) -> UIViewController {
    let side: CGFloat = 360
    let image = UIImageView(image: Self.sourceMark(provider, side: side))
    image.contentMode = .scaleAspectFit
    image.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      image.widthAnchor.constraint(equalToConstant: side),
      image.heightAnchor.constraint(equalToConstant: side),
    ])
    return TSKPreview.make(contentView: image, description: TSKPreview.description(description))
      ?? UIViewController()
  }

  /// The row's icon on the left: the source's own mark, as Settings' Apps list shows
  /// app icons.
  private static func sourceRowImage(_ provider: SourceProvider) -> UIImage? {
    sourceMark(provider, side: 56)
  }

  /// The app's square mark for a source (`SourceProvider.markName`), or its symbol on a
  /// tile when there is none, with the system’s app-icon rounding.
  private static func sourceMark(_ provider: SourceProvider, side: CGFloat) -> UIImage? {
    let asset = provider.squareMarkName
    let mark = asset.flatMap(ProviderMark.uiImage(named:))
    let size = CGSize(width: side, height: side)
    return UIGraphicsImageRenderer(size: size).image { _ in
      let rect = CGRect(origin: .zero, size: size)
      UIBezierPath(roundedRect: rect, cornerRadius: side * 0.22).addClip()
      if let mark {
        if asset.map(WatchServiceMark.isAppArtwork) == true {
          mark.draw(in: rect)
          return
        }
        // Aspect-fit on white: the marks are drawn for a light plate. Kinopub's mark is a
        // dark disc with a grey rim: its plate is the disc's own black and the rim is
        // clipped off, or the rounded square shows white corners and a ring.
        let isDisc = provider == .kinopub
        let plate: UIColor = switch provider {
        case .kinopub: UIColor(white: 0.07, alpha: 1)
        default: .white
        }
        plate.setFill()
        UIRectFill(rect)
        if isDisc {
          UIBezierPath(ovalIn: rect.insetBy(dx: side * 0.02, dy: side * 0.02)).addClip()
        }
        // A one-colour glyph has no margins of its own: the plate's corners cut it.
        let fit = mark.renderingMode == .alwaysTemplate ? side * 0.66 : side
        let scale = min(fit / mark.size.width, fit / mark.size.height)
        let fitted = CGSize(width: mark.size.width * scale, height: mark.size.height * scale)
        // Template marks need dark ink against the white plate.
        let drawn = mark.renderingMode == .alwaysTemplate
          ? mark.withTintColor(.black, renderingMode: .alwaysOriginal) : mark
        drawn.draw(in: CGRect(x: (side - fitted.width) / 2, y: (side - fitted.height) / 2,
                             width: fitted.width, height: fitted.height))
      } else {
        UIColor.systemGray.setFill()
        UIRectFill(rect)
        let configuration = UIImage.SymbolConfiguration(pointSize: side * 0.5, weight: .regular)
        if let symbol = UIImage(systemName: provider.symbol, withConfiguration: configuration)?
          .withTintColor(.white, renderingMode: .alwaysOriginal) {
          symbol.draw(in: CGRect(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2,
                                 width: symbol.size.width, height: symbol.size.height))
        }
      }
    }
  }

  /// Every device's watch time, and what speed and Skip saved once there is a minute of it.
  private func watchStatsRows() -> [TSKRow] {
    let total = WatchStatsStore.shared.total
    var rows = [info("Watch_Stats_Watched", RuntimeText(seconds: total.watched).total())]
    if total.saved >= 60 {
      rows.append(info("Watch_Stats_SavedRow", RuntimeText(seconds: total.saved).total()))
    }
    return rows
  }

  /// Kinopub's video server and stream type, saved to the account on change, then the
  /// API hosts with the one in use and, after «Проверить серверы», each one's time.
  private func networkSections() -> [TSKSection] {
    var sections: [TSKSection]
    if !isSignedIn() {
      sections = [TSKSection(title: "Settings_Network_VideoHeader".localized, rows: [
        TSKRow(title: "Settings_Network_NeedsKinopub".localized, kind: .info(value: "")),
      ])]
    } else if let waiting = deviceReadySections() {
      sections = waiting
    } else {
      sections = [TSKSection(title: "Settings_Network_VideoHeader".localized, rows: [
        TSKRow(title: "Server location".localized,
               description: serverTip,
               kind: .choice(key: "deviceServerLocation",
                             values: device.settings.serverLocationOptions.map { NSNumber(value: $0.id) },
                             label: { [unowned self] in self.optionLabel($0, self.device.settings.serverLocationOptions) })),
        TSKRow(title: "Stream type".localized,
               description: serverTip,
               kind: .choice(key: "deviceStreamType",
                             values: device.settings.streamingTypeOptions.map { NSNumber(value: $0.id) },
                             label: { [unowned self] in self.optionLabel($0, self.device.settings.streamingTypeOptions) })),
      ])]
    }
    let snapshot = AppContext.apiHosts.snapshot()
    var apiRows = [apiHostRow()]
    if probe.isRunning || !probe.results.isEmpty {
      apiRows += snapshot.hosts.map { host in
        info(host.label, probe.results[host.id]?.text ?? "…")
      }
    }
    apiRows.append(TSKRow(title: "Settings_Network_Check".localized,
                          description: APIHostStatusText.footer(snapshot),
                          kind: .action(pushes: false) { [unowned self] in
                            guard !self.probe.isRunning else { return }
                            Task {
                              let run = Task { await self.probe.run(snapshot.hosts) }
                              self.host.reloadPages()
                              await run.value
                              self.host.reloadPages()
                            }
                          }))
    sections.append(TSKSection(title: "Settings_KeepAfterSignOut_Header".localized,
                               rows: KeepAfterSignOut.settingsOrder.map { kind in
      TSKRow(title: kind.titleKey.localized,
             description: "Settings_KeepAfterSignOut_Footer".localized,
             kind: .toggle(key: kind.settingsKey))
    }))
    sections.insert(connectionTestSection(), at: 0)
    sections.append(TSKSection(title: "API server".localized, rows: apiRows))
    sections.append(TSKSection(rows: [
      TSKRow(title: "PersonalMirror_Title".localized,
             description: "PersonalMirror_Footer".localized,
             kind: .action(pushes: false) { [unowned self] in
               // An older check ending late would bring back a mirror removed meanwhile.
               guard !self.personalMirror.isChecking else { return }
               if let personal = AppContext.apiHosts.personal {
                 self.confirmMirrorRemoval(personal)
               } else {
                 self.presentMirrorAlert()
               }
             },
             trailingValue: personalMirror.isChecking ? "…" : snapshot.personal?.label),
      TSKRow(title: "EncryptedDNS_Title".localized,
             description: EncryptedDNSText.footer(EncryptedDNS.shared.active),
             kind: .toggle(key: "encryptedDNS")),
    ]))
    return sections
  }

  /// The button first: it takes focus, and its description says what the test found.
  private func connectionTestSection() -> TSKSection {
    let settings = isSignedIn() && device.isReady ? device.settings : nil
    let note = connectionTest.note(settings)
    let run = TSKRow(title: "ConnectionTest_Run".localized, description: note,
                     kind: .action(pushes: false) { [unowned self] in
                       Task {
                         await self.connectionTest.run(isSignedIn: self.isSignedIn(),
                                                       content: AppContext.shared.contentService,
                                                       settings: settings) {
                           self.host.reloadPages()
                         }
                       }
                     })
    var rows = [run]
    rows += ConnectionTestModel.Part.allCases.map { part in
      TSKRow(title: part.titleKey.localized,
             description: [connectionTest.host(part), note].compactMap { $0 }.joined(separator: "\n\n"),
             kind: .info(value: connectionTest.value(part) ?? (connectionTest.isRunning ? "…" : "")))
    }
    if let option = connectionTest.serverToChoose(settings) {
      rows.append(TSKRow(title: ConnectionTestModel.chooseTitle(option), description: note,
                         kind: .action(pushes: false) { [unowned self] in
                           self.connectionTest.choose(option.id, save: { self.chooseServer($0) })
                           self.host.reloadPages()
                         }))
    }
    return TSKSection(title: "ConnectionTest_Title".localized, rows: rows)
  }

  /// The address, typed here or from the iPhone's keyboard. One that does not answer brings
  /// the alert back with the reason and the address still in it.
  private func presentMirrorAlert(draft: String = "", failure: String? = nil) {
    let alert = UIAlertController(title: "PersonalMirror_Title".localized,
                                  message: failure ?? "PersonalMirror_Footer".localized, preferredStyle: .alert)
    alert.addTextField { field in
      field.placeholder = "name.example.com"
      field.text = draft
      field.keyboardType = .URL
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
    }
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    let add = UIAlertAction(title: "PersonalMirror_Add".localized, style: .default) { [weak self, weak alert] _ in
      let text = alert?.textFields?.first?.text ?? ""
      Task { @MainActor in
        guard let self, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let answer = await self.personalMirror.check(text) { self.host.reloadPages() }
        self.host.reloadPages()
        switch answer {
        case .added: break
        case .unfamiliar(let url): self.confirmMirror(url)
        case .notFound: self.presentMirrorAlert(draft: text, failure: "PersonalMirror_NotFound".localized)
        }
      }
    }
    alert.addAction(add)
    alert.preferredAction = add
    host.presentPopup(alert)
  }

  private func confirmMirror(_ url: URL) {
    let alert = UIAlertController(title: "PersonalMirror_Confirm_Title".localized,
                                  message: PersonalMirrorEntry.confirmation(for: url), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "PersonalMirror_Add".localized, style: .default) { [weak self] _ in
      AppContext.apiHosts.setPersonal(url)
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  private func confirmMirrorRemoval(_ mirror: APIHostPool.Host) {
    let alert = UIAlertController(title: "PersonalMirror_Title".localized, message: mirror.label,
                                  preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "PersonalMirror_Remove".localized, style: .destructive) { [weak self] _ in
      AppContext.apiHosts.setPersonal(nil)
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  private func syncSections() -> [TSKSection] {
    let sync = SettingsCloudSync.shared
    var sections = [TSKSection(rows: [
      TSKRow(title: "Settings_ICloudSync".localized,
             description: sync.statusText,
             kind: .toggle(key: "iCloudSync")),
    ])]
    if sync.isEnabled {
      let footer = "Settings_Sync_PerDeviceFooter".localized
      sections.append(TSKSection(title: "Settings_Sync_WhatHeader".localized, rows: [
        TSKRow(title: "Settings_Sync_SettingsCount".localized, description: footer,
               kind: .info(value: sync.syncedCount.formatted())),
        TSKRow(title: "Settings_Sync_Tracks".localized, description: footer,
               kind: .info(value: "On".localized)),
        TSKRow(title: "Settings_Sync_WatchTime".localized, description: footer,
               kind: .info(value: "On".localized)),
      ]))
    }
    return sections
  }

  private var serverTip: String {
    "Settings_Tip_Server".localized + "\n\n" + saveHint
  }

  private func deviceSections() -> [TSKSection] {
    guard isSignedIn() else {
      return [TSKSection(rows: [TSKRow(title: "Settings_Devices_NeedsKinopub".localized, kind: .info(value: ""))])]
    }
    if let waiting = deviceReadySections() { return waiting }
    var rows: [TSKRow] = []
    if !device.deviceTitle.isEmpty {
      rows.append(info("This device", device.deviceTitle))
    }
    let tip = "Settings_Tip_DeviceCapabilities".localized + "\n\n" + saveHint
    rows += [
      TSKRow(title: "4K", description: tip, kind: .toggle(key: "device4K")),
      TSKRow(title: "HEVC", description: tip, kind: .toggle(key: "deviceHEVC")),
      TSKRow(title: "HDR", description: tip, kind: .toggle(key: "deviceHDR")),
      TSKRow(title: "Mixed playlists".localized, description: tip, kind: .toggle(key: "deviceMixedPlaylist")),
    ]
    return [TSKSection(rows: rows)]
  }

  /// Nil once kino.pub has answered; until then a loading row, or Retry after a failure.
  private func deviceReadySections() -> [TSKSection]? {
    guard device.settings.streamingTypeOptions.isEmpty else { return nil }
    if device.isLoading {
      return [TSKSection(rows: [info("Loading…", "")])]
    }
    return [TSKSection(rows: [
      TSKRow(title: "Retry".localized, kind: .action(pushes: false) { [weak self] in
        guard let self else { return }
        Task {
          await self.device.load(deviceService: self.deviceService, errorHandler: self.errorHandler)
          self.host.reloadPages()
        }
      }),
    ])]
  }

  private var saveHint: String {
    (device.didSave ? "Saved. Changes take effect within a minute." : "Changes take effect within a minute.").localized
  }

  private func videoAudioSections() -> [TSKSection] {
    var subtitles: [TSKRow] = [
      TSKRow(title: "Subtitle mode".localized,
             description: "Settings_Tip_SubtitleMode".localized,
             kind: .choice(key: "subtitleMode",
                           values: SubtitleMode.allCases.map { $0.rawValue as NSString },
                           label: { ($0 as? String).flatMap(SubtitleMode.init(rawValue:))?.title })),
      languageListRow(.subtitles),
      TSKRow(title: "Prefer non-CC / non-SDH".localized,
             description: "Settings_Tip_PreferNonCC".localized,
             kind: .toggle(key: "subtitlesNonCC")),
    ]
    // The dual-subtitle stage's rows — parked with the sidecar machinery they feed.
    if FeatureFlags.tvOSSidecarSubtitles {
      subtitles += [
        TSKRow(title: "Dual subtitles".localized,
               description: "Settings_Tip_DualSubtitles".localized,
               kind: .toggle(key: "subtitlesDual")),
        TSKRow(title: "Second subtitle language".localized,
               description: "Settings_Tip_SecondLanguage".localized,
               kind: .choice(key: "subtitlesSecondLanguage",
                             values: SubtitlePreferences.secondLanguageOptions.map { $0 as NSString },
                             label: { ($0 as? String).map(LanguageNames.name(for:)) }),
               isEnabled: SubtitlePreferences.dualSubtitlesEnabled),
      ]
    }
    let skipFooter = "Settings_SkipFooter".localized
    return [
      TSKSection(title: "Settings_Video".localized, rows: [
        TSKRow(title: "Stream quality".localized,
               description: "Settings_Tip_StreamQuality".localized,
               kind: .choice(key: "streamQuality",
                             values: StreamQuality.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(StreamQuality.init(rawValue:))?.title })),
        TSKRow(title: "Remembered tracks".localized,
               description: "Settings_Tip_RememberedTracks".localized,
               kind: .action(pushes: true) { [unowned self] in self.host.push(self.rememberedTracksPage()) }),
      ]),
      TSKSection(title: "Settings_Autoplay".localized, rows: [
        TSKRow(title: "Auto-Play Next Episode".localized,
               description: "Settings_Tip_AutoPlayNextEpisode".localized,
               kind: .toggle(key: "autoPlayNextEpisode")),
        TSKRow(title: "Continue to Next Season".localized,
               description: "Settings_Tip_ContinueToNextSeason".localized,
               kind: .toggle(key: "autoPlayNextSeason"),
               isEnabled: PlaybackPreferences.autoPlayNextEpisode),
      ]),
      // The same three choices as the Mac's and iPhone's Playback › Skip.
      TSKSection(title: "Settings_Skip".localized, rows: [
        TSKRow(title: "Settings_SkipDelay".localized, description: skipFooter,
               kind: .choice(key: "skipDelay",
                             values: SkipChipPreferences.delays.map { NSNumber(value: $0) },
                             label: { value in
                               (value as? NSNumber).map { String(format: "Settings_SkipSeconds".localized, $0.int64Value) }
                             })),
        TSKRow(title: "Settings_SkipStyle".localized, description: skipFooter,
               kind: .choice(key: "skipStyle",
                             values: SkipAutoStyle.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(SkipAutoStyle.init(rawValue:))?.title })),
        TSKRow(title: "Settings_SkipCancel".localized, description: skipFooter,
               kind: .choice(key: "skipCancel",
                             values: SkipCancelStyle.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(SkipCancelStyle.init(rawValue:))?.title })),
      ]),
      TSKSection(title: "Audio".localized, rows: [
        languageListRow(.audio),
        TSKRow(title: "Lowest acceptable dub".localized,
               description: "Below the lowest acceptable dub, the original is played with subtitles instead. Until you change the list, it holds the languages of all your devices.".localized,
               kind: .choice(key: "minimumDubKind",
                             values: ([PlaybackLanguagePreferences.noDubFloor] + Array(0...4)).map { NSNumber(value: $0) },
                             label: { value in
                               guard let rank = (value as? NSNumber)?.intValue else { return nil }
                               return rank == PlaybackLanguagePreferences.noDubFloor
                                 ? "Any".localized : AudioTracks.localizedKindLabel(rank: rank)
                             })),
        TSKRow(title: "Anime in the original".localized,
               description: "Below the lowest acceptable dub, the original is played with subtitles instead. Until you change the list, it holds the languages of all your devices.".localized,
               kind: .toggle(key: "animeOriginalAudio")),
      ]),
      TSKSection(title: "Subtitles".localized, rows: subtitles),
    ]
  }

  // MARK: Language lists

  private func languageListTitle(_ kind: PlaybackLanguageList.Kind) -> String {
    (kind == .audio ? "Prefer audio in" : "Prefer subtitles in").localized
  }

  private func languageListRow(_ kind: PlaybackLanguageList.Kind) -> TSKRow {
    TSKRow(title: languageListTitle(kind),
           description: "Settings_Tip_LanguageList".localized,
           kind: .action(pushes: true) { [unowned self] in self.host.push(self.languageListPage(kind)) },
           previewSymbol: kind == .audio ? "speaker.wave.2" : "captions.bubble",
           trailingValue: PlaybackLanguageList.languages(kind).prefix(2)
             .map { LanguageNames.name(for: $0) }.joined(separator: ", "))
  }

  /// The list in order, edited the way Settings › Apple TV Languages is: *Edit*, then the
  /// table's own trash and ≡ on each row (`TSKEditing`); *Add Language…* under it.
  private func languageListPage(_ kind: PlaybackLanguageList.Kind) -> TSKPage {
    let symbol = kind == .audio ? "speaker.wave.2" : "captions.bubble"
    let editing = TSKEditing(
      move: { from, to in
        var codes = PlaybackLanguageList.languages(kind)
        codes.insert(codes.remove(at: from), at: to)
        PlaybackLanguageList.set(kind, codes)
      },
      delete: { index in
        var codes = PlaybackLanguageList.languages(kind)
        guard codes.indices.contains(index), codes.count > 1 else { return }
        codes.remove(at: index)
        PlaybackLanguageList.set(kind, codes)
      },
      begin: {
        let stored = PlaybackLanguageList.stored(kind)
        return { PlaybackLanguageList.restore(kind, stored) }
      })
    return TSKPage(title: languageListTitle(kind), previewSymbol: symbol, editing: editing) { [unowned self] in
      let rows = PlaybackLanguageList.languages(kind).map { code in
        TSKRow(title: LanguageNames.name(for: code),
               description: "Settings_Tip_LanguageList".localized,
               kind: .action(pushes: false) {})
      }
      let manage = [
        TSKRow(title: "Add Language…".localized,
               description: "Settings_Tip_LanguageList".localized,
               kind: .action(pushes: true) { [unowned self] in self.host.push(self.addLanguagePage(kind)) }),
      ]
      return [TSKSection(title: languageListTitle(kind), rows: rows), TSKSection(rows: manage)]
    }
  }

  private func addLanguagePage(_ kind: PlaybackLanguageList.Kind) -> TSKPage {
    TSKPage(title: "Add Language…".localized,
            previewSymbol: kind == .audio ? "speaker.wave.2" : "captions.bubble") { [unowned self] in
      let rows = PlaybackLanguageList.addable(to: kind).map { code in
        TSKRow(title: LanguageNames.name(for: code),
               kind: .action(pushes: false) { [unowned self] in
                 PlaybackLanguageList.add(code, to: kind)
                 self.host.reloadPages()
                 self.host.pop()
               })
      }
      return [TSKSection(rows: rows)]
    }
  }

  private func tabsSections() -> [TSKSection] {
    let store = SectionVisibilityStore.shared
    let filterRows: [TSKRow] = [
      TSKRow(
        title: "Без концертов на Главной: \(store.excludeConcertsOnHome ? "Вкл" : "Выкл")",
        description: "Исключает концерты из общих подборок и рейтинговых секций на Главной (Watch Now). Нажмите Select для переключения.",
        kind: .action(pushes: false) { [unowned self] in
          SectionVisibilityStore.shared.excludeConcertsOnHome.toggle()
          self.host.reloadPages()
        },
        previewSymbol: "music.mic.slash"
      ),
      TSKRow(
        title: "Баннер на Главной: \(FeatureFlag.homeBanner.storedValue ? "Вкл" : "Выкл")",
        description: "Широкие карточки вверху Главной, Фильмов и Сериалов. Нажмите Select, чтобы скрыть или вернуть. Сразу, без перезапуска.",
        kind: .action(pushes: false) { [unowned self] in
          let flag = FeatureFlag.homeBanner
          flag.set(!flag.storedValue)
          self.host.reloadPages()
        },
        previewSymbol: "rectangle.stack"
      ),
      TSKRow(
        title: "Settings_Sections_HideAnime".localized,
        description: "Settings_Sections_HideAnimeFooter".localized,
        kind: .action(pushes: false) { [unowned self] in
          AnimeVisibility.set(!AnimeVisibility.isHidden)
          self.host.reloadPages()
        },
        previewSymbol: "eye.slash",
        trailingValue: AnimeVisibility.isHidden ? "Вкл" : "Выкл"
      ),
    ]

    let continueWatchingRows: [TSKRow] = [
      TSKRow(
        title: "Сколько недель учитывать",
        description: "Что не смотрели, не обновлялось и не добавлялось в закладки столько недель, в «Продолжить просмотр» не попадает.",
        kind: .choice(key: "continueWatchingWeeks",
                      values: ContinueWatchingOrder.Rules.weekOptions.map { NSNumber(value: $0) },
                      label: { ($0 as? NSNumber).map { Self.weeksLabel($0.intValue) } }),
        previewSymbol: "calendar"
      ),
      TSKRow(
        title: "Добавлять закладки",
        description: "Подмешивает в «Продолжить просмотр» то, что недавно добавлено в закладки и ещё не начато, по дате добавления — не больше четырёх.",
        kind: .toggle(key: "continueWatchingBookmarks"),
        previewSymbol: "bookmark"
      ),
    ]

    let lists = ServiceListStore.shared
    let isGuest = !isSignedIn()
    // kino.pub's shelves of a page only where the page shows them.
    let listRows = orderedLists.prefix(isGuest ? 1 : lists.replacesKinopub ? 2 : 4).map { list in
      TSKRow(title: list.title,
             description: list.description,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.orderedListPage(list)) },
             previewSymbol: list.symbol,
             trailingValue: list.summary())
    }

    var serviceRows: [TSKRow] = []
    if !isGuest {
      serviceRows.append(TSKRow(
        title: "Service_Source".localized,
        description: "Service_SourceFooter".localized,
        kind: .action(pushes: false) { [unowned self] in
          ServiceListStore.shared.replacesKinopub.toggle()
          self.host.reloadPages()
        },
        previewSymbol: "square.stack.3d.up",
        trailingValue: lists.replacesKinopub ? "Service_SourceOthers".localized : "Service_SourceKinopub".localized))
    }
    if isGuest {
      serviceRows.append(TSKRow(
        title: "Service_DigitalOnly".localized,
        description: "Service_DigitalOnlyFooter".localized,
        kind: .action(pushes: false) { [unowned self] in
          ServiceListStore.shared.digitalOnly.toggle()
          self.host.reloadPages()
        },
        previewSymbol: "play.tv",
        trailingValue: lists.digitalOnly ? "Вкл" : "Выкл"))
    }
    if isGuest || lists.replacesKinopub {
      serviceRows += ServiceListStore.Page.allCases.filter { isGuest || $0 != .home }.map { page in
        let list = serviceOrderedList(page)
        return TSKRow(title: list.title,
                      description: list.description,
                      kind: .action(pushes: true) { [unowned self] in self.host.push(self.orderedListPage(list)) },
                      previewSymbol: list.symbol,
                      trailingValue: list.summary())
      }
    }

    let resetRows: [TSKRow] = [
      TSKRow(
        title: "Сбросить вкладки и секции по умолчанию",
        description: "Восстанавливает стандартный набор и порядок вкладок верхнего меню и секций Главной, Фильмов и Сериалов.",
        kind: .action(pushes: false) { [unowned self] in
          SectionVisibilityStore.shared.resetToDefaults()
          ServiceListStore.shared.resetToDefaults()
          self.host.reloadPages()
        },
        previewSymbol: "arrow.counterclockwise"
      ),
    ]

    let sidebar = sidebarPlacesList
    let services = sidebarServicesList
    let navigationRows: [TSKRow] = [
      TSKRow(
        title: "Навигация",
        description: "Вкладки сверху или боковое меню слева, как в приложении Apple TV. В боковом меню — Поиск, Главная, разделы каталога, Библиотека и папки закладок. Сразу, без перезапуска.",
        kind: .choice(key: TVNavigationStyle.storageKey,
                      values: TVNavigationStyle.allCases.map { $0.rawValue as NSString },
                      label: { ($0 as? String).flatMap(TVNavigationStyle.init(rawValue:))?.localizedTitle }),
        previewSymbol: "sidebar.left"
      ),
      TSKRow(title: sidebar.title,
             description: sidebar.description,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.orderedListPage(sidebar)) },
             previewSymbol: sidebar.symbol,
             trailingValue: sidebar.summary()),
      TSKRow(title: services.title,
             description: services.description,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.orderedListPage(services)) },
             previewSymbol: services.symbol,
             trailingValue: services.summary()),
    ]

    return [
      TSKSection(title: "Навигация", rows: navigationRows),
      TSKSection(title: "Порядок и видимость", rows: listRows),
      TSKSection(title: "Service_Lists".localized, rows: serviceRows),
      TSKSection(title: "Фильтры Главной", rows: filterRows),
      TSKSection(title: "Продолжить просмотр", rows: continueWatchingRows),
      TSKSection(title: "Сброс", rows: resetRows),
    ]
  }

  // MARK: Ordered lists — tabs and sections

  /// A list whose order and visibility the viewer sets: the tab bar, and the sections of
  /// Watch Now, Movies and Series. One page shape for all four (`orderedListPage`).
  private struct OrderedList {
    struct Item {
      let id: String
      let title: String
      let description: String
      let symbol: String?
    }
    let title: String
    let description: String
    let symbol: String
    let items: @MainActor () -> [Item]
    let isVisible: @MainActor (String) -> Bool
    /// A tab that is the only one left, or one that cannot be hidden, stays.
    let canToggle: @MainActor (String) -> Bool
    let toggle: @MainActor (String) -> Void
    /// The whole order, by id. `nil`: a list with no order of its own (the sidebar's
    /// places keep the Mac's), so its page has no Edit.
    let setOrder: (@MainActor ([String]) -> Void)?

    @MainActor func summary() -> String {
      let items = items()
      return "\(items.filter { isVisible($0.id) }.count) из \(items.count)"
    }
  }

  private var orderedLists: [OrderedList] {
    let store = SectionVisibilityStore.shared
    let moveHint = "«Изменить» — порядок и удаление."
    return [
      OrderedList(
        title: "Вкладки верхнего меню",
        description: "Какие вкладки видны в верхнем меню и в каком порядке.",
        symbol: "menubar.rectangle",
        items: {
          store.orderedBrowseTabs.map {
            .init(id: $0.id, title: $0.localizedTitle,
                  description: $0.canHide ? "Вкладка «\($0.localizedTitle)». \(moveHint)"
                    : "Вкладка «\($0.localizedTitle)» — основная, она всегда в меню. «Изменить» — порядок.",
                  symbol: $0.symbol)
          }
        },
        isVisible: { id in
          store.orderedBrowseTabs.first { $0.id == id }.map { store.isTabVisible($0.tab) } ?? false
        },
        canToggle: { id in
          guard let spec = store.orderedBrowseTabs.first(where: { $0.id == id }) else { return false }
          return spec.canHide && (!store.isTabVisible(spec.tab) || store.visibleBrowseTabs.count > 1)
        },
        toggle: { store.toggleTabVisibility(id: $0) },
        setOrder: { store.setTabOrder($0) }),
      OrderedList(
        title: "Секции Главной",
        description: "Ряды вкладки Watch Now: какие видны и в каком порядке.",
        symbol: "rectangle.grid.1x2",
        items: {
          store.orderedHomeSections.map {
            .init(id: $0.id, title: $0.title,
                  description: "\($0.subtitle)\nСортировка: \($0.sortingDescription)\n\(moveHint)",
                  symbol: nil)
          }
        },
        isVisible: { store.isHomeSectionVisible($0) },
        canToggle: { _ in true },
        toggle: { store.toggleHomeSectionVisibility(id: $0) },
        setOrder: { store.setHomeSectionOrder($0) }),
      OrderedList(
        title: "Секции Фильмов",
        description: "Ряды вкладки Фильмы: какие видны и в каком порядке.",
        symbol: "movieclapper",
        items: {
          store.orderedMovieSections.map {
            .init(id: $0.id, title: $0.title, description: "\($0.subtitle)\n\(moveHint)", symbol: nil)
          }
        },
        isVisible: { store.isMovieSectionVisible($0) },
        canToggle: { _ in true },
        toggle: { store.toggleMovieSectionVisibility(id: $0) },
        setOrder: { store.setMovieSectionOrder($0) }),
      OrderedList(
        title: "Секции Сериалов",
        description: "Ряды вкладки Сериалы: какие видны и в каком порядке.",
        symbol: "rectangle.stack",
        items: {
          store.orderedSeriesSections.map {
            .init(id: $0.id, title: $0.title, description: "\($0.subtitle)\n\(moveHint)", symbol: nil)
          }
        },
        isVisible: { store.isSeriesSectionVisible($0) },
        canToggle: { _ in true },
        toggle: { store.toggleSeriesSectionVisibility(id: $0) },
        setOrder: { store.setSeriesSectionOrder($0) }),
    ]
  }

  /// One page's lists of TMDB, MyAnimeList and TheTVDB, or the streaming services.
  private func serviceOrderedList(_ page: ServiceListStore.Page) -> OrderedList {
    let store = ServiceListStore.shared
    let moveHint = "«Изменить» — порядок и удаление."
    return OrderedList(
      title: page.title,
      description: page == .streaming ? "Карточки стримингов внизу Фильмов и Сериалов."
        : "Разделы из TMDB, Иви, Trakt и других сервисов: какие видны и в каком порядке.",
      symbol: page == .streaming ? "play.tv" : "rectangle.stack",
      items: {
        store.ordered(page).map {
          .init(id: $0.id, title: $0.title,
                description: [$0.source, moveHint].compactMap { $0 }.joined(separator: "\n"), symbol: nil)
        }
      },
      isVisible: { store.isVisible($0, on: page) },
      canToggle: { _ in true },
      toggle: { store.setVisible(!store.isVisible($0, on: page), id: $0, on: page) },
      setOrder: { store.setOrder($0, on: page) })
  }

  /// Select shows or hides a row; *Edit* reorders, the way Settings › Apple TV Languages
  /// does (`TSKEditing`, move only — a tab is hidden, never removed).
  /// The places the optional sidebar shows (`TVNavigationStyle.sidebar`): the
  /// catalogue's. What is the viewer's is inside «Моё». The same ticks as the Mac and iPad sidebars.
  private var sidebarPlacesList: OrderedList {
    let store = SectionVisibilityStore.shared
    let places = SidebarPlace.places(in: .browse)
    return OrderedList(
      title: "Боковое меню",
      description: "Какие разделы видны в боковом меню. Поиск, Главная, Моё и Настройки там всегда.",
      symbol: "sidebar.left",
      items: {
        places.map {
          .init(id: $0.rawValue, title: $0.title,
                description: "Раздел «\($0.title)» в боковом меню. Select включает и выключает.",
                symbol: $0.systemImage)
        }
      },
      isVisible: { id in SidebarPlace(rawValue: id).map { store.isSidebarPlaceVisible($0) } ?? false },
      canToggle: { id in
        guard let place = SidebarPlace(rawValue: id) else { return false }
        // A browse tab shared with the top bar keeps the bar's rule: never the last one.
        guard let tabID = place.browseTabID else { return true }
        return store.canHideTab(tabID)
      },
      toggle: { id in
        guard let place = SidebarPlace(rawValue: id) else { return }
        store.setSidebarPlaceVisible(!store.isSidebarPlaceVisible(place), place)
      },
      setOrder: nil)
  }

  /// «Сервисы» of the sidebar: which have a row, and in what order.
  private var sidebarServicesList: OrderedList {
    let store = SectionVisibilityStore.shared
    return OrderedList(
      title: "SidebarServices".localized,
      description: "У каждого сервиса своя страница в боковом меню. Какие видны и в каком порядке.",
      symbol: "play.rectangle.on.rectangle",
      items: {
        store.orderedServices.map {
          .init(id: $0.rawValue, title: $0.title,
                description: "Страница «\($0.title)» в боковом меню.\n«Изменить» — порядок и удаление.",
                symbol: $0.systemImage)
        }
      },
      isVisible: { id in SidebarPlace(rawValue: id).map { store.isSidebarPlaceVisible($0) } ?? false },
      canToggle: { _ in true },
      toggle: { id in
        guard let place = SidebarPlace(rawValue: id) else { return }
        store.setSidebarPlaceVisible(!store.isSidebarPlaceVisible(place), place)
      },
      setOrder: { store.setServiceOrder(shown: $0) })
  }

  /// The way the page of languages does it (`languageListPage`): the shown ones, *Edit*
  /// with the system's delete and reorder controls, and «Add…» for the rest. A list with no
  /// order of its own keeps On and Off.
  private func orderedListPage(_ list: OrderedList) -> TSKPage {
    guard let setOrder = list.setOrder else { return toggleListPage(list) }
    func shown() -> [OrderedList.Item] { list.items().filter { list.isVisible($0.id) } }
    func hidden() -> [OrderedList.Item] { list.items().filter { !list.isVisible($0.id) } }
    let editing = TSKEditing(
      move: { from, to in
        var ids = shown().map(\.id)
        ids.insert(ids.remove(at: from), at: to)
        setOrder(SectionOrder.merged(list.items().map(\.id), shown: ids))
      },
      delete: { index in
        let items = shown()
        guard items.indices.contains(index), items.count > 1, list.canToggle(items[index].id) else { return }
        list.toggle(items[index].id)
      },
      begin: {
        let order = list.items().map(\.id)
        let visible = Set(shown().map(\.id))
        return {
          setOrder(order)
          for id in order where list.isVisible(id) != visible.contains(id) { list.toggle(id) }
        }
      })
    return TSKPage(title: list.title, previewSymbol: list.symbol, editing: editing) { [unowned self] in
      let rows = shown().map { item in
        TSKRow(title: item.title, description: item.description, kind: .action(pushes: false) {},
               previewSymbol: item.symbol)
      }
      var sections = [TSKSection(title: list.title, rows: rows)]
      if !hidden().isEmpty {
        sections.append(TSKSection(rows: [
          TSKRow(title: "Settings_List_Add".localized,
                 description: list.description,
                 kind: .action(pushes: true) { [unowned self] in
                   self.host.push(TSKPage(title: "Settings_List_Add".localized,
                                          previewSymbol: list.symbol) { [unowned self] in
                     [TSKSection(rows: hidden().map { item in
                       TSKRow(title: item.title, kind: .action(pushes: false) { [unowned self] in
                         list.toggle(item.id)
                         self.host.reloadPages()
                         self.host.pop()
                       })
                     })]
                   })
                 }),
        ]))
      }
      return sections
    }
  }

  /// Select shows or hides a row.
  private func toggleListPage(_ list: OrderedList) -> TSKPage {
    TSKPage(title: list.title, previewSymbol: list.symbol) { [unowned self] in
      let rows = list.items().map { item in
        TSKRow(title: item.title,
               description: item.description,
               kind: .action(pushes: false) { [unowned self] in
                 guard list.canToggle(item.id) else { return }
                 list.toggle(item.id)
                 self.host.reloadPages()
               },
               previewSymbol: item.symbol,
               trailingValue: list.isVisible(item.id) ? "Вкл" : "Выкл")
      }
      return [TSKSection(title: list.title, rows: rows)]
    }
  }

  /// «1 неделя», «2 недели», «8 недель».
  static func weeksLabel(_ weeks: Int) -> String {
    let lastTwo = weeks % 100
    let last = weeks % 10
    let word: String
    if (11...14).contains(lastTwo) {
      word = "недель"
    } else if last == 1 {
      word = "неделя"
    } else if (2...4).contains(last) {
      word = "недели"
    } else {
      word = "недель"
    }
    return "\(weeks) \(word)"
  }

  private func appearanceSections() -> [TSKSection] {
    var sections: [TSKSection] = [
      TSKSection(rows: [
        TSKRow(title: "Language".localized,
               description: "Settings_Tip_Language".localized,
               kind: .choice(key: "language",
                             values: model.availableLanguages.keys.sorted().map { $0 as NSString },
                             label: { [unowned self] in ($0 as? String).map { self.model.availableLanguages[$0] ?? $0 } })),
        TSKRow(title: "Covers and images".localized,
               description: "Settings_Tip_Covers".localized,
               kind: .choice(key: "coverLanguage",
                             values: CoverArtworkLanguage.allCases.map { $0.rawValue as NSString },
                             label: { value in
                               (value as? String).flatMap(CoverArtworkLanguage.init(rawValue:))?.titleKey.localized
                             })),
        TSKRow(title: "Theme".localized,
               description: "Settings_Tip_Theme".localized,
               kind: .choice(key: "appearancePreference",
                             values: AppearancePreference.allCases.map { $0.rawValue as NSString },
                             label: { value in
                               (value as? String).flatMap(AppearancePreference.init(rawValue:))?.localizedTitle
                             })),
        TSKRow(title: "Title page background".localized,
               description: "Settings_Tip_TitlePageBackground_TV".localized,
               kind: .choice(key: "titlePageBackground",
                             values: TitlePageBackgroundStyle.allCases.map { $0.rawValue as NSString },
                             label: { value in
                               (value as? String).flatMap(TitlePageBackgroundStyle.init(rawValue:))?.shortTitle
                             })),
        TSKRow(title: "Вкладки и Главная",
               description: "Включение, отключение и сортировка вкладок верхнего меню и секций Главной страницы.",
               kind: .action(pushes: true) { [unowned self] in self.open(.tabs) },
               previewSymbol: "square.grid.2x2"),
      ])
    ]
    sections.append(TSKSection(title: "Posters".localized, rows: [
      TSKRow(title: "TVPoster.entry".localized,
             description: "TVPoster.entry.footer".localized,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.posterLookPage()) },
             previewSymbol: "rectangle.portrait"),
    ]))
    sections.append(TSKSection(title: "Ratings".localized, rows: [
      TSKRow(title: "Scores.style".localized,
             description: "Scores.style.footer".localized,
             kind: .choice(key: "scoreStyle",
                           values: MediaScoreStyle.allCases.map { $0.rawValue as NSString },
                           label: { ($0 as? String).flatMap(MediaScoreStyle.init(rawValue:))?.titleKey.localized })),
      TSKRow(title: "Scores.plates".localized,
             description: "Scores.plates.footer".localized,
             kind: .toggle(key: "scorePlates")),
      TSKRow(title: "Scores.services".localized,
             description: "Scores.services.footer".localized,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.scoreServicesPage()) },
             previewSymbol: "star"),
    ]))
    return sections
  }

  /// What a poster says, with two of the viewer's own posters beside the choices, as the Mac's
  /// Appearance shows its cards (Sasha, 2026-12-26). `TVPosterLook`.
  private func posterLookPage() -> TSKPage {
    let sample = TVPosterLookPreview(cards: Self.posterSamples(),
                                     focused: "TVPoster.sample.focused".localized,
                                     atRest: "TVPoster.sample.atRest".localized)
    @MainActor func choice<T: RawRepresentable & CaseIterable & Sendable>(
      _ title: String, _ tip: String, key: String, _ type: T.Type, name: @escaping @Sendable (T) -> String
    ) -> TSKRow where T.RawValue == String {
      TSKRow(title: title.localized, description: tip.localized,
             kind: .choice(key: key, values: T.allCases.map { $0.rawValue as NSString },
                           label: { ($0 as? String).flatMap(T.init(rawValue:)).map { name($0).localized } }))
    }
    let moment: @Sendable (TVPosterLook.Moment) -> String = { $0 == .onFocus ? "TVPoster.moment.onFocus" : "Always" }
    return TSKPage(
      title: "TVPoster.entry".localized,
      focusedPreview: { _, description in
        TSKPreview.make(contentView: sample, description: TSKPreview.description(description)) ?? UIViewController()
      },
      sections: {
        // The same rows whatever is chosen: a row coming or going reloads the page, and the
        // focus then lands on its first row.
        [
          TSKSection(title: "TVPoster.caption".localized, rows: [
            choice("TVPoster.caption", "TVPoster.caption.footer", key: "tvPosterCaption",
                   TVPosterLook.Caption.self) { "TVPoster.caption.\($0.rawValue)" },
            choice("When to show", "TVPoster.captionMoment.footer", key: "tvPosterCaptionMoment",
                   TVPosterLook.Moment.self, name: moment),
          ]),
          TSKSection(title: "TVPoster.badge".localized, rows: [
            choice("TVPoster.badge", "TVPoster.badge.footer", key: "tvPosterBadge",
                   TVPosterLook.Badge.self) { "TVPoster.badge.\($0.rawValue)" },
            choice("When to show", "TVPoster.badgeMoment.footer", key: "tvPosterBadgeMoment",
                   TVPosterLook.Moment.self, name: moment),
            choice("TVPoster.badgeSide", "TVPoster.badgeSide.footer", key: "tvPosterBadgeSide",
                   TVPosterLook.Side.self) { "TVPoster.badgeSide.\($0.rawValue)" },
          ]),
          TSKSection(title: "Ratings".localized, rows: [
            TSKRow(title: "TVPoster.sources".localized,
                   description: "Scores.covers.footer".localized,
                   kind: .choice(key: "tvPosterSources",
                                 values: MediaCardCoverScores.allCases.filter { $0 != .none }.map { $0.rawValue as NSString },
                                 label: { ($0 as? String).flatMap(MediaCardCoverScores.init(rawValue:))?.titleKey.localized })),
            choice("TVPoster.marks", "TVPoster.marks.footer", key: "tvPosterMarks",
                   TVPosterLook.Marks.self) { "TVPoster.marks.\($0.rawValue)" },
            TSKRow(title: "Sort by vote count".localized,
                   description: "Larger audience first under the poster.".localized,
                   kind: .toggle(key: "cardSortRatingsByVotes")),
          ]),
        ]
      }
    )
  }

  /// Two posters from the rails in memory, rated ones first; a guest's Home keeps its rows
  /// out of the store.
  private static func posterSamples() -> [MediaCard] {
    let guest = HomeCatalog.guestListSeeds.sorted { $0.key < $1.key }.flatMap { $0.value.cards }
    let posters = (AppContext.shared.contentStore.allCards + guest).filter {
      !$0.isLandscape && !$0.opensCollection && !$0.posterURL.isEmpty
    }
    var seen = Set<String>()
    var picked: [MediaCard] = []
    // A loop, not a lazy filter: that runs its closure more than once, and `seen` changes in it.
    for poster in posters where picked.count < 2 {
      guard poster.scores.imdbScore != nil, poster.scores.kinopoiskScore != nil,
            seen.insert(poster.title).inserted else { continue }
      picked.append(poster)
    }
    let scores = [MediaScores(imdb: 8.4, imdbVotes: 412_000, kinopoisk: 8.1, kinopoiskVotes: 265_000),
                  MediaScores(imdb: 7.6, imdbVotes: 98_000, kinopoisk: 7.9, kinopoiskVotes: 143_000)]
    for poster in posters where picked.count < 2 && seen.insert(poster.title).inserted {
      picked.append(poster.withScores(scores[picked.count]))
    }
    while picked.count < 2 {
      picked.append(MediaCard(id: -200 - picked.count, posterURL: "", title: "Card title".localized)
        .withScores(scores[picked.count]))
    }
    return picked
  }

  /// The services whose scores the title page shows, each on or off: the phone's tiles.
  private func scoreServicesPage() -> TSKPage {
    TSKPage(title: "Scores.services".localized, previewSymbol: "star") { [unowned self] in
      @MainActor func row(_ family: TitleScoreFamily) -> TSKRow {
        let key = "scoreService_\(family.rawValue)"
        self.host.store.bindBool(key,
                                 get: { TitleScoresPreference.current.isOn(family) },
                                 set: { on in
                                   var next = TitleScoresPreference.current
                                   guard next.isOn(family) != on else { return }
                                   next.toggle(family)
                                   next.save()
                                 })
        return TSKRow(title: family.title, description: "Scores.services.footer".localized, kind: .toggle(key: key))
      }
      return [
        TSKSection(rows: TitleScoreFamily.allCases.filter { !$0.isAnime }.map(row)),
        TSKSection(title: "Scores.anime".localized, rows: TitleScoreFamily.allCases.filter(\.isAnime).map(row)),
      ]
    }
  }

  /// Settings › Integrations — the same catalog as the Mac and iOS pane (`Integration`).
  private func dataSourcesSections() -> [TSKSection] {
    func row(_ integration: Integration) -> TSKRow {
      TSKRow(title: integration.name,
             description: integration.about,
             kind: .action(pushes: true) { [unowned self] in self.open(integration) },
             // «Дополнительно» rows are there, disabled: nothing to open yet.
             isEnabled: integration.isSupported,
             previewKey: integration.id,
             trailingValue: integration.status.isShownInList ? integration.status.title : nil)
    }
    let tracking = TSKRow(title: "Tracking.title".localized,
                          description: "Tracking.entry.footer".localized,
                          kind: .action(pushes: true) { [unowned self] in self.host.push(self.watchTrackingPage()) },
                          previewSymbol: "checkmark.circle",
                          trailingValue: Integration.trackingSummary)
    let watch = TSKRow(title: "MediaItem_WhereToWatch".localized,
                       description: "Settings_WhereToWatch_Footer".localized,
                       kind: .action(pushes: true) { [unowned self] in self.host.push(self.whereToWatchPage()) },
                       previewSymbol: "play.tv",
                       trailingValue: WhereToWatchPreferences.countryName(WhereToWatchPreferences.country))
    let watched = SensitiveTopicsPreferences.watched.count
    let topics = TSKRow(title: "MediaItem_SensitiveContent".localized,
                        description: "Settings_SensitiveTopics_Explain".localized,
                        kind: .action(pushes: true) { [unowned self] in self.host.push(self.sensitiveTopicsPage()) },
                        previewSymbol: "exclamationmark.bubble",
                        trailingValue: watched > 0 ? "\(watched)" : nil)
    return [
      TSKSection(rows: [tracking, watch, topics]),
      TSKSection(title: "Available".localized, rows: Integration.available.map(row)),
      TSKSection(title: "Integrations_Section_Additional".localized, rows: Integration.additional.map(row)),
    ] + (FeatureFlags.addonsByLink ? [addonsSection()] : [])
  }

  // MARK: Plugins added by a link (`AddonStore`)

  private func addonsSection() -> TSKSection {
    let rows = AddonStore.shared.addons.map { addon in
      TSKRow(title: addon.manifest.name,
             description: addon.about.isEmpty ? addon.disclosure : addon.about,
             kind: .action(pushes: true) { [unowned self] in self.open(addon) },
             previewSymbol: "puzzlepiece.extension")
    }
    let add = TSKRow(title: "Addons.add".localized,
                     description: "Addons.footer".localized,
                     kind: .action(pushes: false) { [unowned self] in self.presentAddonAlert() },
                     previewSymbol: "puzzlepiece.extension")
    return TSKSection(title: "Addons.title".localized, rows: rows + [add])
  }

  private func open(_ addon: Addon) {
    host.push(TSKPage(title: addon.manifest.name, previewSymbol: "puzzlepiece.extension") { [unowned self] in
      let uses = addon.uses.map { use in
        TSKRow(title: use.titleKey.localized, description: addon.disclosure, kind: .info(value: ""))
      }
      let server = TSKRow(title: "Addons.server".localized, description: addon.disclosure,
                          kind: .info(value: addon.address.host))
      let disconnect = TSKRow(title: "Disconnect…".localized,
                              description: "Addons.disconnect.message".localized,
                              kind: .action(pushes: false) { [unowned self] in self.confirmRemoval(of: addon) })
      return [TSKSection(rows: uses + [server]), TSKSection(rows: [disconnect])]
    })
  }

  /// The link: typed here or from the iPhone's keyboard. A plugin added on an iPhone or a Mac
  /// comes by itself (`AccountRelay`). What answers is shown before it is connected.
  private func presentAddonAlert(draft: String = "", failure: String? = nil) {
    let alert = UIAlertController(title: "Addons.add.title".localized,
                                  message: failure ?? "Addons.link.footer".localized, preferredStyle: .alert)
    alert.addTextField { field in
      field.placeholder = "https://…/manifest.json"
      field.text = draft
      field.keyboardType = .URL
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
    }
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    let verify = UIAlertAction(title: "Verify".localized, style: .default) { [weak self, weak alert] _ in
      let link = alert?.textFields?.first?.text ?? ""
      Task { @MainActor in
        guard let self, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch await AddonStore.check(link) {
        case .found(let addon): self.confirmConnection(of: addon, link: link)
        case .refused(let reason): self.presentAddonAlert(draft: link, failure: reason)
        }
      }
    }
    alert.addAction(verify)
    alert.preferredAction = verify
    host.presentPopup(alert)
  }

  private func confirmConnection(of addon: Addon, link: String) {
    let uses = addon.uses.map(\.titleKey.localized).joined(separator: "\n")
    let alert = UIAlertController(title: String(format: "Connect %@".localized, addon.manifest.name),
                                  message: uses + "\n\n" + addon.disclosure, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    let connect = UIAlertAction(title: "Addons.connect".localized, style: .default) { [weak self] _ in
      let failure = AddonStore.shared.add(addon)
      self?.host.reloadPages()
      if let failure { self?.presentAddonAlert(draft: link, failure: failure) }
    }
    alert.addAction(connect)
    alert.preferredAction = connect
    host.presentPopup(alert)
  }

  private func confirmRemoval(of addon: Addon) {
    let alert = UIAlertController(title: String(format: "Disconnect %@?".localized, addon.manifest.name),
                                  message: "Addons.disconnect.message".localized, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Disconnect".localized, style: .destructive) { [weak self] _ in
      AddonStore.shared.remove(addon)
      self?.host.pop()
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  /// The accounts told what the viewer watches: what goes where now, the services signed in
  /// to with their switches, then the rest (`WatchTrackingSettingsView` elsewhere).
  private func watchTrackingPage() -> TSKPage {
    TSKPage(
      title: "Tracking.title".localized,
      focusedPreview: { [unowned self] key, description in
        guard let integration = key.flatMap(Integration.withID) else {
          return TSKPreview.make(contentView: TSKPreview.symbolView("checkmark.circle"),
                                 description: TSKPreview.description(description)) ?? UIViewController()
        }
        return self.integrationPreview(integration, description: description)
      },
      sections: { [unowned self] in
        @MainActor func row(_ integration: Integration) -> TSKRow {
          TSKRow(title: integration.name,
                 description: integration.trackingBenefitKey.localized,
                 kind: .action(pushes: true) { [unowned self] in self.open(integration) },
                 previewKey: integration.id,
                 trailingValue: integration.isConnected ? integration.status.title : nil)
        }
        var sections = [TSKSection(title: "Tracking.where".localized, rows: Integration.Tracked.allCases.map { tracked in
          let names = tracked.trackers.filter { $0.isTracking(tracked) }.map(\.name)
          return TSKRow(title: tracked.titleKey.localized, description: "Tracking.oneWay".localized,
                        kind: .info(value: names.isEmpty ? "Tracking.nowhere".localized : names.joined(separator: ", ")))
        })]
        sections += Integration.trackers.filter(\.isConnected).map { integration in
          TSKSection(title: integration.name, rows: [row(integration)] + self.trackingRows(integration))
        }
        let others = Integration.trackers.filter { !$0.isConnected }
        if !others.isEmpty {
          sections.append(TSKSection(title: "Tracking.connect".localized, rows: others.map(row)))
        }
        return sections
      }
    )
  }

  private func trackingRows(_ integration: Integration) -> [TSKRow] {
    integration.trackingSwitches.map { item in
      TSKRow(title: item.titleKey.localized, description: item.footerKey.localized,
             kind: .toggle(key: item.key), previewKey: integration.id)
    }
  }

  /// «Где смотреть»: on or off, the country (Russia by default, any, «Все страны»), and the
  /// services — every one on until the viewer turns it off (Sasha, 2026-11-29).
  private func whereToWatchPage() -> TSKPage {
    TSKPage(title: "MediaItem_WhereToWatch".localized, previewSymbol: "play.tv") { [unowned self] in
      let country = WhereToWatchPreferences.country
      var sections = [
        TSKSection(rows: [
          TSKRow(title: "Enabled".localized, description: "Settings_WhereToWatch_Footer".localized,
                 kind: .toggle(key: "whereToWatchEnabled")),
          TSKRow(title: "Settings_WhereToWatch_Country".localized,
                 description: "Settings_WhereToWatch_CountryFooter".localized,
                 kind: .choice(key: "whereToWatchCountry",
                               values: WhereToWatchPreferences.countryOptions.map { $0.code as NSString },
                               label: { ($0 as? String).map(WhereToWatchPreferences.countryName) })),
        ]),
      ]
      guard let providers = self.watchProviders[country] else {
        self.loadWatchProviders(country)
        sections.append(TSKSection(title: "Settings_WhereToWatch_Services".localized, rows: [
          TSKRow(title: "Settings_WhereToWatch_Loading".localized, kind: .info(value: "")),
        ]))
        return sections
      }
      let hidden = WhereToWatchPreferences.hiddenProviders
      let allOn = !providers.contains { hidden.contains($0.id) }
      var rows = [TSKRow(title: (allOn ? "Settings_WhereToWatch_DeselectAll" : "Settings_WhereToWatch_SelectAll").localized,
                         description: "Settings_WhereToWatch_ServicesFooter".localized,
                         kind: .action(pushes: false) { [unowned self] in
                           WhereToWatchPreferences.hiddenProviders = allOn ? Set(providers.map(\.id)) : []
                           self.host.store.refreshAll()
                           self.host.reloadPages()
                         })]
      for (index, provider) in providers.enumerated() {
        let key = "watchProvider\(index)"
        self.host.store.bindBool(key,
                                 get: { !WhereToWatchPreferences.hiddenProviders.contains(provider.id) },
                                 set: { on in
                                   var next = WhereToWatchPreferences.hiddenProviders
                                   if on { next.remove(provider.id) } else { next.insert(provider.id) }
                                   WhereToWatchPreferences.hiddenProviders = next
                                 })
        rows.append(TSKRow(title: provider.name, description: "Settings_WhereToWatch_ServicesFooter".localized,
                           kind: .toggle(key: key)))
      }
      sections.append(TSKSection(title: "Settings_WhereToWatch_Services".localized, rows: rows))
      return sections
    }
  }

  /// «Темы, которые меня волнуют»: on or off, then every Does the Dog Die? topic, the ticked
  /// ones first, the rest by DTDD's group (Sasha, 2026-11-29).
  private func sensitiveTopicsPage() -> TSKPage {
    TSKPage(title: "Settings_SensitiveTopics_Title".localized, previewSymbol: "exclamationmark.bubble") { [unowned self] in
      var sections = [
        TSKSection(rows: [
          TSKRow(title: "Enabled".localized, description: "Settings_SensitiveTopics_Footer".localized,
                 kind: .toggle(key: "sensitiveContentEnabled")),
        ]),
      ]
      guard let topics = self.contentTopics else {
        self.loadContentTopics()
        sections.append(TSKSection(rows: [TSKRow(title: "Settings_WhereToWatch_Loading".localized, kind: .info(value: ""))]))
        return sections
      }
      if topics.isEmpty {
        sections.append(TSKSection(rows: [TSKRow(title: "Settings_SensitiveTopics_Unavailable".localized, kind: .info(value: ""))]))
        return sections
      }
      let language = Bundle.main.preferredLocalizations.first
      let watched = SensitiveTopicsPreferences.watched
      @MainActor func row(_ topic: ContentTopic) -> TSKRow {
        let key = "dtddTopic\(topic.id)"
        self.host.store.bindBool(key,
                                 get: { SensitiveTopicsPreferences.watched.contains(topic.id) },
                                 set: { on in
                                   var next = SensitiveTopicsPreferences.watched
                                   if on { next.insert(topic.id) } else { next.remove(topic.id) }
                                   SensitiveTopicsPreferences.watched = next
                                 })
        return TSKRow(title: topic.displayName(language: language),
                      description: "Settings_SensitiveTopics_Explain".localized,
                      kind: .toggle(key: key))
      }
      let byName: (ContentTopic, ContentTopic) -> Bool = {
        $0.displayName(language: language).localizedStandardCompare($1.displayName(language: language)) == .orderedAscending
      }
      let picked = topics.filter { watched.contains($0.id) }.sorted(by: byName)
      if !picked.isEmpty {
        sections.append(TSKSection(title: "Settings_SensitiveTopics_Picked".localized, rows: picked.map(row) + [
          TSKRow(title: "Settings_SensitiveTopics_Clear".localized, kind: .action(pushes: false) { [unowned self] in
            SensitiveTopicsPreferences.watched = []
            self.host.store.refreshAll()
            self.host.reloadPages()
          }),
        ]))
      }
      let groups = Dictionary(grouping: topics.filter { !watched.contains($0.id) }, by: { $0.group ?? "" })
      let groupName = SensitiveTopicsPreferences.groupName
      for name in groups.keys.sorted(by: { groupName($0).localizedStandardCompare(groupName($1)) == .orderedAscending }) {
        sections.append(TSKSection(title: groupName(name), rows: (groups[name] ?? []).sorted(by: byName).map(row)))
      }
      return sections
    }
  }

  private func loadContentTopics() {
    guard let client = contentTopicsClient else { contentTopics = []; return }
    Task { [weak self] in
      let list = await client.topics() ?? []
      guard let self else { return }
      self.contentTopics = list
      self.host.reloadPages()
    }
  }

  private func loadWatchProviders(_ country: String) {
    guard let client = whereToWatch else { watchProviders[country] = []; return }
    Task { [weak self] in
      let list = await client.providers(country: country, near: WhereToWatchPreferences.near)
      guard let self else { return }
      self.watchProviders[country] = list
      self.host.reloadPages()
    }
  }

  private func open(_ integration: Integration) {
    host.push(TSKPage(
      title: integration.name,
      focusedPreview: { [unowned self] _, description in
        self.integrationPreview(integration, description: description)
      },
      idlePreview: { [unowned self] in
        self.integrationPreview(integration, description: integration.about)
      },
      sections: { [unowned self] in self.integrationSections(integration) }
    ))
  }

  private func integrationSections(_ integration: Integration) -> [TSKSection] {
    let model = keyModels[integration]
    let hasKey = integration.keyProvider?.isConnected == true
    var statusValue = integration.status.title
    switch model?.validationState {
    case .checking: statusValue = "Checking…".localized
    case .validButQuotaExceeded where integration.status == .apiKey:
      statusValue = "Integration_Status_APIKey_Quota".localized
    default: break
    }

    var about = [TSKRow(title: "Status".localized, description: integration.about,
                        kind: .info(value: statusValue))]
    about += integration.notes.map { note in
      TSKRow(title: note.titleKey.localized, description: note.textKey.localized, kind: .info(value: ""))
    }
    var sections = [TSKSection(rows: about)]
    let provided = integration.provides.map { item in
      TSKRow(title: item.titleKey.localized, description: integration.about, kind: .info(value: ""),
             isFocusable: false)
    }
    if !provided.isEmpty {
      sections.append(TSKSection(title: "Integration_Provides".localized, rows: provided))
    }

    if integration == .tmdb {
      sections.append(TSKSection(rows: [
        TSKRow(title: "KinoPub proxy".localized,
               description: (hasKey ? "Integration_TMDB_ProxyFooter" : "Integration_TMDB_ProxyFooter_NoKey").localized,
               kind: .toggle(key: "tmdbProxy"),
               isEnabled: hasKey),
      ]))
    } else if integration.hasDataSwitch, let data = integration.dataSwitch {
      sections.append(TSKSection(rows: [
        TSKRow(title: data.titleKey.localized,
               description: data.footerKey.localized,
               kind: .toggle(key: data.key)),
      ]))
    } else if hasKey {
      sections.append(TSKSection(rows: [
        TSKRow(title: "Integration_Status_APIKey".localized,
               description: "Integration_KeyToggle_Footer".localized,
               kind: .toggle(key: "\(integration.id)KeyEnabled")),
      ]))
    }

    // The account's watch history and the watchlist copy, once signed in (Sasha, 2026-12-18).
    if integration.isConnected, !integration.trackingSwitches.isEmpty {
      sections.append(TSKSection(rows: trackingRows(integration)))
    }

    var actions: [TSKRow] = []
    if integration.isBuiltIn {
      // Nothing to connect: the switch above is the whole page.
    } else if let account = integration.accountEntry {
      if integration.isConnected {
        actions.append(TSKRow(title: "Sign Out…".localized,
                              description: account.signOutKey.localized,
                              kind: .action(pushes: false) { [unowned self] in
                                self.confirmSignOut(integration)
                              }))
      } else {
        actions.append(TSKRow(title: "Sign In…".localized,
                              description: integration.connectHelp,
                              kind: .action(pushes: false) { [unowned self] in
                                if integration.tokenEntry != nil {
                                  self.presentTokenAlert(for: integration)
                                } else {
                                  self.presentSignIn(integration)
                                }
                              },
                              isEnabled: integration.isSupported))
      }
    } else if hasKey {
      actions.append(TSKRow(title: "Change Key…".localized,
                            description: integration.connectHelp,
                            kind: .action(pushes: false) { [unowned self] in
                              self.presentKeyAlert(for: integration)
                            }))
      actions.append(TSKRow(title: "Disconnect…".localized,
                            description: "Integration_Disconnect_Message".localized,
                            kind: .action(pushes: false) { [unowned self] in
                              self.confirmDisconnect(integration)
                            }))
    } else {
      actions.append(TSKRow(title: "Add Key…".localized,
                            description: integration.connectHelp,
                            kind: .action(pushes: false) { [unowned self] in
                              self.presentKeyAlert(for: integration)
                            },
                            isEnabled: model != nil && model?.validationState != .checking))
    }
    // The "?" of the other platforms: a link cannot be opened here, so the address is
    // written out for the phone.
    var help = integration.connectHelp
    if let page = integration.keyPage {
      help += "\n\n" + page.absoluteString
    }
    actions.append(TSKRow(title: "Website".localized, description: help,
                          kind: .info(value: integration.host)))
    sections.append(TSKSection(rows: actions))
    return sections
  }

  /// The key alert: a field, what the key is for, and Verify as the confirming action.
  /// A key that fails brings the alert back with the reason and the key still in it.
  private func presentKeyAlert(for integration: Integration, draft: String = "", failure: String? = nil) {
    guard let model = keyModels[integration], let entry = integration.keyEntry else { return }
    let alert = UIAlertController(
      title: String(format: "Connect %@".localized, integration.name),
      message: failure ?? entry.promptKey.localized,
      preferredStyle: .alert
    )
    alert.addTextField { field in
      field.placeholder = "API key".localized
      field.text = draft
      field.isSecureTextEntry = true
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
    }
    if entry.takesLogin {
      // The account is optional: it lifts the daily download quota.
      alert.addTextField { field in
        field.placeholder = "Integration_OpenSubtitles_Username".localized
        field.text = model.storedUsername
        field.textContentType = .username
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
      }
      alert.addTextField { field in
        field.placeholder = "Integration_OpenSubtitles_Password".localized
        field.isSecureTextEntry = true
        field.textContentType = .password
      }
    }
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    let verify = UIAlertAction(title: "Verify".localized, style: .default) { [weak self, weak alert] _ in
      let fields = alert?.textFields ?? []
      let key = fields.first?.text ?? ""
      let username = fields.count > 1 ? fields[1].text ?? "" : ""
      let password = fields.count > 2 ? fields[2].text ?? "" : ""
      Task { @MainActor in
        guard let self, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        self.host.reloadPages()
        await model.check(key: key, username: username, password: password)
        self.host.reloadPages()
        if let failure = model.failureText {
          self.presentKeyAlert(for: integration, draft: key, failure: failure)
        }
      }
    }
    alert.addAction(verify)
    alert.preferredAction = verify
    host.presentPopup(alert)
  }

  /// A token (MyShows): typed here, pasted from the iPhone's keyboard, or already brought by
  /// iCloud Keychain from another device.
  private func presentTokenAlert(for integration: Integration, draft: String = "", failure: String? = nil) {
    guard let account = integration.tokenAccount, let prompt = integration.tokenEntry?.promptKey else { return }
    let alert = UIAlertController(
      title: String(format: "Connect %@".localized, integration.name),
      message: failure ?? prompt.localized,
      preferredStyle: .alert
    )
    alert.addTextField { field in
      field.placeholder = "Integration_Token".localized
      field.text = draft
      field.isSecureTextEntry = true
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
    }
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    let verify = UIAlertAction(title: "Verify".localized, style: .default) { [weak self, weak alert] _ in
      let token = alert?.textFields?.first?.text ?? ""
      Task { @MainActor in
        guard let self, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let failure = await account.connect(token: token)
        self.host.reloadPages()
        if let failure { self.presentTokenAlert(for: integration, draft: token, failure: failure) }
      }
    }
    alert.addAction(verify)
    alert.preferredAction = verify
    host.presentPopup(alert)
  }

  /// The code sign-in page over Settings; it closes itself once the service confirms.
  private func presentSignIn(_ integration: Integration) {
    present(AccountSignInView(integration: integration)
      .onDisappear { [weak self] in self?.host.reloadPages() }, inStack: false)
  }

  private func confirmSignOut(_ integration: Integration) {
    let alert = UIAlertController(
      title: String(format: "Sign out of %@?".localized, integration.name),
      message: integration.accountEntry?.signOutKey.localized,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "Sign Out".localized, style: .destructive) { [weak self] _ in
      integration.signOut()
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  private func confirmDisconnect(_ integration: Integration) {
    let alert = UIAlertController(
      title: String(format: "Disconnect %@?".localized, integration.name),
      message: "Integration_Disconnect_Message".localized,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "Disconnect".localized, style: .destructive) { [weak self] _ in
      self?.keyModels[integration]?.disconnect()
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  /// The source's logo over the description; a source with no mark of its own shows the
  /// description alone (Sasha, 2026-11-09).
  private func integrationPreview(_ integration: Integration, description: String?) -> UIViewController {
    let side: CGFloat = 240
    var plate: UIView?
    if let mark = integration.icon.mark {
      let artwork = ProviderMark.integrationArtwork(named: mark)
      if let logo = ProviderMark.uiImage(named: artwork) {
        let image = UIImageView(image: logo)
        image.contentMode = .scaleAspectFit
        image.translatesAutoresizingMaskIntoConstraints = false
        let isWide = WatchServiceMark.isWideAppArtwork(artwork)
        let height = isWide ? side * logo.size.height / logo.size.width : side
        if isWide {
          image.layer.cornerCurve = .continuous
          image.layer.cornerRadius = height * 0.14
          image.clipsToBounds = true
        }
        NSLayoutConstraint.activate([
          image.widthAnchor.constraint(equalToConstant: side),
          image.heightAnchor.constraint(equalToConstant: height),
        ])
        plate = image
      }
    }
    return TSKPreview.make(contentView: plate, description: TSKPreview.description(description))
      ?? UIViewController()
  }

  private func advancedSections() -> [TSKSection] {
    [TSKSection(title: "Diagnostics".localized, rows: [
      TSKRow(title: "Network log".localized,
             description: "Settings_Tip_NetworkLog".localized,
             kind: .action(pushes: true) { [unowned self] in self.presentPulseConsole() }),
      TSKRow(title: "Stream to Pulse on Mac".localized,
             description: "Settings_Tip_StreamToPulse".localized,
             kind: .toggle(key: "streamToPulse")),
      TSKRow(title: "Show in-flight requests".localized,
             description: "Settings_Tip_ActivityOverlay".localized,
             kind: .toggle(key: "activityOverlay")),
      TSKRow(title: "Show where focus goes".localized,
             description: "Settings_Tip_FocusOverlay".localized,
             kind: .toggle(key: "focusOverlay")),
    ]),
     TSKSection(rows: [Category.experiments, .developer].map { category in
       TSKRow(title: category.title,
              description: category.tip,
              kind: .action(pushes: true) { [unowned self] in self.open(category) },
              previewSymbol: category.symbol)
     })]
  }

  private func experimentsSections() -> [TSKSection] {
    let flags = FeatureFlag.allCases.filter(\.isRelevantHere)
    func rows(appliesAtLaunch: Bool) -> [TSKRow] {
      flags.filter { $0.appliesAtLaunch == appliesAtLaunch }.map { flag in
        let shipped = flag.defaultValue ? "on" : "off"
        return TSKRow(title: flag.title,
                      description: flag.summary + (flag.isOverridden ? " Ships \(shipped)." : ""),
                      kind: .toggle(key: Self.flagKey(flag)))
      }
    }
    var defaults: [TSKRow] = []
    if flags.contains(where: \.isPendingApply) {
      defaults.append(TSKRow(title: "Apply".localized,
                             description: "Shell switches rebuild the tabs and pages. Apply remounts the interface without quitting.".localized,
                             kind: .action(pushes: false) { FeatureFlag.applyPending() }))
    }
    defaults.append(TSKRow(title: "Reset to defaults".localized,
                           description: "Stored on this device only. A build ships with the defaults.",
                           kind: .action(pushes: false) { [unowned self] in
                             FeatureFlag.resetAll()
                             self.host.store.refreshAll()
                             self.host.reloadPages()
                           }))
    return [
      TSKSection(title: "Needs apply".localized, rows: rows(appliesAtLaunch: true)),
      TSKSection(title: "Applies when next opened".localized, rows: rows(appliesAtLaunch: false)),
      TSKSection(title: "Defaults".localized, rows: defaults),
    ]
  }

  private func developerSections() -> [TSKSection] {
    [TSKSection(rows: [
      TSKRow(title: "Worker admin token".localized,
             description: "Settings_Tip_WorkerAdminToken".localized,
             kind: .action(pushes: false) { [unowned self] in self.presentWorkerAdminTokenEntry() }),
    ]),
     TSKSection(rows: OnboardingVariant.allCases.map { variant in
       TSKRow(title: variant.title, kind: .action(pushes: true) {
         OnboardingCoordinator.shared.variant = variant
       })
     }),
     TSKSection(rows: Lab.allCases.map { lab in
      TSKRow(title: lab.title,
             description: lab.description,
             kind: .action(pushes: true) { [unowned self] in
               if lab == .bannerLab {
                 self.cachedBannerPreviewController = nil
                 self.host.push(self.bannerLabPage())
               } else {
                 self.present(lab.page)
               }
             })
    })]
  }

  // MARK: - Banner Lab

  private var currentBannerChrome: TVPageBannerChrome {
    var draft = TVPageBannerChrome.current
    draft.logoPlacement = bannerLogoPlacement
    draft.alignment = bannerAlignment
    draft.verticalAlignment = bannerVerticalAlignment
    draft.showsPoster = bannerShowsPoster
    draft.blend = bannerBlend
    draft.textVibrance = CGFloat(bannerVibrance)
    draft.vibranceEnabled = bannerVibranceEnabled
    draft.isFocusedState = (bannerFocusState == .focused)
    draft.showsRatingVotes = bannerShowsVotes
    draft.ratingMaxCount = bannerRatingLimit
    draft.filterLowTurnout = bannerFilterNoise
    draft.filterDominantScore = bannerFilterDominant
    draft.showsAggregateScore = bannerShowsAggregate
    draft.aggregateOnly = bannerAggregateOnly
    draft.deduplicateSingleSourceAggregate = bannerDedupAggregate
    if let scrim = bannerScrimChoice.value {
      draft.scrim = scrim
    }
    return draft
  }

  private var currentBannerFeature: TVPageFeature {
    TVPageBannerSamples.makeFeature(
      id: bannerSampleID,
      title: bannerSampleID == TVPageBannerSamples.primaryID ? "Паук-Нуар" : "Фильм #\(bannerSampleID)",
      overview: bannerSampleID == TVPageBannerSamples.primaryID
        ? TVPageBannerSamples.primaryOverview
        : "Арт и постер загружаются напрямую из каталога staticpop по ID \(bannerSampleID).",
      hasLogo: bannerHasLogo && bannerSampleID == TVPageBannerSamples.primaryID,
      hasBackdrop: bannerHasBackdrop,
      hasPoster: bannerHasPoster,
      scores: bannerCustomScores
    )
  }

  private func updateBannerState() {
    activeBannerHostView?.isSimulatedFocused = (bannerFocusState == .focused)
    activeBannerHostView?.configure(feature: currentBannerFeature, chrome: currentBannerChrome)
  }

  private func applyBannerPreset(_ preset: BannerLabPreset) {
    bannerPreset = preset
    switch preset {
    case .currentDefault:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
      bannerLogoPlacement = .top
      bannerAlignment = .leading
      bannerVerticalAlignment = .bottom
      bannerFocusState = .unfocused
      bannerVibranceEnabled = false
      bannerCustomScores = nil
      bannerShowsVotes = false
      bannerRatingLimit = 2
      bannerFilterNoise = true
      bannerFilterDominant = true
      bannerShowsAggregate = false
      bannerAggregateOnly = false
      bannerDedupAggregate = true
      bannerScrimChoice = .defaultBottom
      bannerBlend = .normal
    case .previousFull:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = true
      bannerHasPoster = true
      bannerShowsPoster = true
      bannerLogoPlacement = .top
      bannerAlignment = .leading
      bannerVerticalAlignment = .bottom
      bannerFocusState = .unfocused
      bannerVibranceEnabled = true
      bannerVibrance = 0.65
      bannerCustomScores = nil
      bannerShowsVotes = true
      bannerScrimChoice = .edgesBlack
      bannerBlend = .normal
    case .focusedState:
      bannerFocusState = .focused
    case .noisyScores:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 8.5, imdbVotes: 6, kinopoisk: 8.1, kinopoiskVotes: 4200)
    case .unknownScore:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 7.9, imdbVotes: 45, kinopoisk: nil, kinopoiskVotes: 2500)
    case .dominantScore:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 8.0, imdbVotes: 1000, kinopoisk: 8.4, kinopoiskVotes: 50_000)
    case .fallbackSources:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: nil, kinopoisk: nil, tmdb: 7.5, tmdbVotes: 800, kinopubLikes: 135, kinopubDislikes: 15)
    case .kinopub100:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 8.2, imdbVotes: 5000, kinopubLikes: 100, kinopubDislikes: 0)
    case .aggregateDedup:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerShowsAggregate = true
      bannerAggregateOnly = false
      bannerDedupAggregate = true
      bannerCustomScores = MediaScores(imdb: 8.5, imdbVotes: 38)
    case .typographyOnly:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = false
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
    case .noPoster:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
    case .noBackdrop:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = false
      bannerHasPoster = false
      bannerShowsPoster = false
    case .catalog125268:
      bannerSampleID = 125268
      bannerHasLogo = false
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
      bannerCustomScores = nil
    case .catalog125260:
      bannerSampleID = 125260
      bannerHasLogo = false
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
      bannerCustomScores = nil
    }
  }

  private func resetBannerDefaults() {
    let defaults = TVPageBannerChrome.current
    bannerLogoPlacement = defaults.logoPlacement
    bannerAlignment = defaults.alignment
    bannerVerticalAlignment = defaults.verticalAlignment
    bannerShowsPoster = defaults.showsPoster
    bannerBlend = defaults.blend
    bannerVibrance = Double(defaults.textVibrance)
    bannerVibranceEnabled = defaults.vibranceEnabled
    bannerScrimChoice = .edgesBlack
    bannerPreset = .currentDefault
    bannerFocusState = .unfocused
    bannerSampleID = TVPageBannerSamples.primaryID
    bannerHasLogo = true
    bannerHasBackdrop = true
    bannerHasPoster = false
  }

  private func bannerPreviewController() -> UIViewController {
    if let cached = cachedBannerPreviewController {
      return cached
    }
    let container = makeBannerContainerView()
    let controller = TSKPreview.make(contentView: container, description: nil) ?? UIViewController()
    self.cachedBannerPreviewController = controller
    return controller
  }

  private func makeBannerContainerView() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let host = TVPageBannerPreviewHost(frame: CGRect(x: 0, y: 0, width: 720, height: 450))
    host.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(host)
    NSLayoutConstraint.activate([
      container.widthAnchor.constraint(equalToConstant: 720),
      container.heightAnchor.constraint(equalToConstant: 450),
      host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      host.topAnchor.constraint(equalTo: container.topAnchor),
      host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    host.isSimulatedFocused = (bannerFocusState == .focused)
    host.configure(feature: currentBannerFeature, chrome: currentBannerChrome)
    self.activeBannerHostView = host
    return container
  }

  private func bannerLabPage() -> TSKPage {
    TSKPage(
      title: "Home Banner Lab",
      customPreview: { [unowned self] _ in
        self.bannerPreviewController()
      },
      idlePreview: { [unowned self] in
        self.bannerPreviewController()
      },
      sections: { [unowned self] in
        self.bannerLabSections()
      }
    )
  }

  private func bannerLabSections() -> [TSKSection] {
    [
      TSKSection(
        title: "Состояние фокуса".localized,
        rows: [
          TSKRow(
            title: "Фокус карточки: \(bannerFocusState.label)".localized,
            description: "Симуляция фокуса на баннере: в фокусе описание приобретает primary белый оттенок, вне фокуса — вторичный (70%). Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerFocusState = (self.bannerFocusState == .unfocused ? .focused : .unfocused)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Пресеты фильма".localized,
        rows: [
          TSKRow(
            title: "Сценарий: \(bannerPreset.label)".localized,
            description: "Выбор готового сценария (нажмите Select для переключения): Новый дефолт, Пример 2, без логотипа, шум, доминанта и др.",
            kind: .action(pushes: false) { [unowned self] in
              let all = BannerLabPreset.allCases
              let nextIndex = (all.firstIndex(of: self.bannerPreset).map { $0 + 1 } ?? 0) % all.count
              self.applyBannerPreset(all[nextIndex])
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Каталог staticpop".localized,
        rows: [
          TSKRow(
            title: "ID фильма: #\(bannerSampleID)".localized,
            description: "Загрузка арта из каталога staticpop по ID. Нажмите Select для циклического выбора популярных фильмов.",
            kind: .action(pushes: false) { [unowned self] in
              let samples = [125269, 125268, 125267, 125266, 125265, 125260]
              let nextIndex = (samples.firstIndex(of: self.bannerSampleID).map { $0 + 1 } ?? 0) % samples.count
              self.bannerSampleID = samples[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Следующий ID (+1)".localized,
            description: "Переключить на следующий фильм каталога staticpop (#\(bannerSampleID + 1)).",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerSampleID += 1
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Предыдущий ID (−1)".localized,
            description: "Переключить на предыдущий фильм каталога staticpop (#\(max(1, bannerSampleID - 1))).",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerSampleID = max(1, self.bannerSampleID - 1)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Сброс к 125269 (Паук-Нуар)".localized,
            description: "Возврат к основному тестовому фильму 125269 с логотипом и высоким разрешением бэкдропа.",
            kind: .action(pushes: false) { [unowned self] in
              self.applyBannerPreset(.currentDefault)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Раскладка".localized,
        rows: [
          TSKRow(
            title: "Размещение логотипа: \(bannerLogoPlacement == .top ? "Top" : "Above copy")".localized,
            description: "Top — логотип закреплен в верхнем инсете карточки. Above copy — логотип находится в колонке контента над синопсисом. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerLogoPlacement = (self.bannerLogoPlacement == .top ? .aboveCopy : .top)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Выравнивание контента: \(bannerAlignment == .leading ? "Leading" : "Center")".localized,
            description: "Leading — текст слева, постер справа. Center — сгруппированный блок контента по центру карточки. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerAlignment = (self.bannerAlignment == .leading ? .center : .leading)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Вертикальное выравнивание: \(bannerVerticalAlignment.title)".localized,
            description: "Позиционирование блока контента по вертикали: Снизу (дефолт), По центру, Сверху. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let all = TVPageBannerVerticalAlignment.allCases
              let nextIndex = (all.firstIndex(of: self.bannerVerticalAlignment).map { $0 + 1 } ?? 0) % all.count
              self.bannerVerticalAlignment = all[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Показывать постер: \(bannerShowsPoster ? "Вкл" : "Выкл")".localized,
            description: "Включение или отключение вертикальной плашки постера справа от текста. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerShowsPoster.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Стилизация и наложение".localized,
        rows: [
          TSKRow(
            title: "Затемнение (Scrim): \(bannerScrimChoice.label)".localized,
            description: "Градиентные полосы по краям, сплошная заливка (wash) или радиальное затемнение черным цветом либо доминантным оттенком #C80202. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let all = BannerLabScrim.allCases
              let nextIndex = (all.firstIndex(of: self.bannerScrimChoice).map { $0 + 1 } ?? 0) % all.count
              self.bannerScrimChoice = all[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Режим наложения (Blend): \(bannerBlend.title)".localized,
            description: "Compositing-фильтр режима наложения (Normal, Multiply, Screen, Overlay, Soft light, Darken) поверх бэкдропа. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let all = TVPageBannerBlend.allSupportedCases
              let nextIndex = (all.firstIndex(of: self.bannerBlend).map { $0 + 1 } ?? 0) % all.count
              self.bannerBlend = all[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Высветление (Vibrance): \(bannerVibranceEnabled ? "Вкл" : "Выкл")".localized,
            description: "Включение программного высветления вторичного текста к белому. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerVibranceEnabled.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Яркость текста (Vibrance): \(String(format: "%.2f", bannerVibrance))".localized,
            description: "Смешивание цвета вторичного текста к чистому белому для читаемости на темном фоне. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let options: [Double] = [0.0, 0.25, 0.50, 0.65, 0.85, 1.0]
              let nextIndex = (options.firstIndex(where: { abs($0 - self.bannerVibrance) < 0.01 }).map { $0 + 1 } ?? 0) % options.count
              self.bannerVibrance = options[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Рейтинги и оценки".localized,
        rows: [
          TSKRow(
            title: "Голоса в скобках (12K): \(bannerShowsVotes ? "Вкл" : "Выкл")".localized,
            description: "Показывать количество проголосовавших в скобках после оценки. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerShowsVotes.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Лимит оценок: \(bannerRatingLimit)".localized,
            description: "Максимальное количество плашек оценок в строке метаданных баннера (1 или 2). Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerRatingLimit = (self.bannerRatingLimit == 1 ? 2 : 1)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Фильтр шума (< 10 голосов): \(bannerFilterNoise ? "Вкл" : "Выкл")".localized,
            description: "Отбрасывать оценки с менее чем 10 голосами, если присутствуют более крупные источники. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerFilterNoise.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Фильтр доминанты (> 90%): \(bannerFilterDominant ? "Вкл" : "Выкл")".localized,
            description: "Оставлять только одну оценку, если один из источников дает более 90% всех голосов. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerFilterDominant.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Агрегированная оценка: \(bannerShowsAggregate ? "Вкл" : "Выкл")".localized,
            description: "Показывать объединенную взвешенную оценку (плашка с оценкой 0...10). Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerShowsAggregate.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Только агрегат (без источников): \(bannerAggregateOnly ? "Вкл" : "Выкл")".localized,
            description: "Отображать только агрегированную оценку без разбивки по источникам. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerAggregateOnly.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Не дублировать цифру при 1 источнике: \(bannerDedupAggregate ? "Вкл" : "Выкл")".localized,
            description: "Если агрегат состоит из одного источника (например только IMDb 8.5), скрывать повторяющуюся цифру у источника. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerDedupAggregate.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Дефолты".localized,
        rows: [
          TSKRow(
            title: "Сбросить к новому дефолту".localized,
            description: "Сбросить все параметры баннера к новому базовому варианту (без постера, компактный нижний отступ 22pt, чистое описание).",
            kind: .action(pushes: false) { [unowned self] in
              self.applyBannerPreset(.currentDefault)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Восстановить пример 2 (Как было)".localized,
            description: "Восстановить параметры предыдущей версии (с постером 42%, нижний отступ 32pt, vibrance 0.65).",
            kind: .action(pushes: false) { [unowned self] in
              self.applyBannerPreset(.previousFull)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
    ]
  }


  private func aboutSections() -> [TSKSection] {
    [TSKSection(rows: [
      TSKRow(title: "Version".localized,
             kind: .info(value: "\(Bundle.main.appVersionLong) (\(Bundle.main.appBuild))"),
             isFocusable: false),
      TSKRow(title: "What's new".localized,
             kind: .action(pushes: false) { [unowned self] in self.presentPopup(.history) }),
      TSKRow(title: "Licenses".localized,
             kind: .action(pushes: false) { [unowned self] in self.presentPopup(.licenses) }),
    ])]
  }

  enum AboutPopup: String {
    case history, licenses
  }

  func presentPopup(_ popup: AboutPopup) {
    let controller: UIViewController
    switch popup {
    case .history:
      let language = changelogLanguage
      controller = InfoPopupPresenter.controller(title: Text("What's new")) {
        ChangelogHistory(languageCode: language)
      }
    case .licenses:
      controller = InfoPopupPresenter.controller(title: Text("Licenses")) {
        OpenSourceLicensesView()
      }
    }
    host.presentPopup(controller)
  }

  private var changelogLanguage: String {
    UserDefaults.standard.string(forKey: "selectedLanguage")
      ?? Locale.current.language.languageCode?.identifier
      ?? "ru"
  }

  private func rememberedTracksPage() -> TSKPage {
    TSKPage(title: "Remembered tracks".localized, previewSymbol: "captions.bubble") { [unowned self] in
      let digest = TrackPreferenceDigest.sections(from: AppContext.shared.trackPreferences.storedScopes)
      let sections = digest.compactMap { section -> TSKSection? in
        let rows = section.groups.compactMap { group -> TSKRow? in
          guard let leader = group.audio.first ?? group.subtitles.first else { return nil }
          return TSKRow(title: self.scopeLabel(group.scope),
                        description: "Settings_Tip_RememberedTracks".localized,
                        kind: .info(value: "\(leader.label) · \(leader.weight)"))
        }
        return rows.isEmpty ? nil : TSKSection(title: RememberedTitleNames.shared.heading(for: section), rows: rows)
      }
      Task { [weak self] in
        guard await RememberedTitleNames.shared.loadMissing(in: digest)
        else { return }
        self?.host.reloadPages()
      }
      guard !sections.isEmpty else {
        return [TSKSection(rows: [
          TSKRow(title: "Nothing remembered yet. Pick a dub or a subtitle track in the player and it will show up here.".localized,
                 kind: .info(value: "")),
        ])]
      }
      return sections
    }
  }

  // MARK: - Previews

  /// The app plate, name, version and build. Nothing longer: TVSettingKit shrinks a long
  /// description to fit, and this build's notes under the plate came out unreadable —
  /// they are What's New's.
  private func appPreview() -> UIViewController {
    let text = NSMutableAttributedString(
      string: Bundle.main.appDisplayName + "\n",
      attributes: [.font: UIFont.preferredFont(forTextStyle: .title3).withWeight(.bold)]
    )
    let versionLine = String(format: "Version %@ • Build %@".localized,
                             Bundle.main.appVersionLong, Bundle.main.appBuild)
    text.append(NSAttributedString(
      string: versionLine,
      attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1),
                   .foregroundColor: UIColor.secondaryLabel]
    ))
    return TSKPreview.make(contentView: Self.appPlate(), description: text) ?? UIViewController()
  }

  /// Brand, not chrome: the mark is drawn on a black disc, so the plate is black too.
  private static func appPlate() -> UIView {
    let plate = UIView()
    plate.backgroundColor = .black
    plate.layer.cornerRadius = 44
    plate.layer.cornerCurve = .continuous
    let mark = UIImageView(image: UIImage(named: "piratic_icon"))
    mark.contentMode = .scaleAspectFit
    mark.translatesAutoresizingMaskIntoConstraints = false
    plate.addSubview(mark)
    plate.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      plate.widthAnchor.constraint(equalToConstant: 400),
      plate.heightAnchor.constraint(equalToConstant: 240),
      mark.centerXAnchor.constraint(equalTo: plate.centerXAnchor),
      mark.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
      mark.widthAnchor.constraint(equalToConstant: 132),
      mark.heightAnchor.constraint(equalToConstant: 132),
    ])
    return plate
  }

  // MARK: - Helpers

  private func info(_ titleKey: String, _ value: String) -> TSKRow {
    TSKRow(title: titleKey.localized, kind: .info(value: value))
  }

  private func optionLabel(_ value: Any?, _ options: [DeviceSettingOption]) -> String? {
    guard let id = (value as? NSNumber)?.intValue else { return nil }
    return options.first { $0.id == id }?.label
  }

#if DEBUG
  func presentForDebugging(_ lab: Lab) {
    present(lab.page)
  }

  /// `-PIRATICSettingsSourceForm soap4me|lampac|filmix|plex|jellyfin|emby`: a source's sign-in screen over Settings.
  func openSourceFormForDebugging(_ raw: String) {
    guard let provider = SourceProvider(rawValue: raw) else { return }
    presentSourceForm(provider)
  }

  /// `-PIRATICSettingsLanguages audio|subtitles` pushes that list; with
  /// `-PIRATICSettingsEditing YES` it opens in editing.
  func openLanguageListForDebugging(_ raw: String, editing: Bool) {
    let kind: PlaybackLanguageList.Kind = raw == "audio" ? .audio : .subtitles
    pushForDebugging(languageListPage(kind), editing: editing)
  }

  /// `-PIRATICSettingsOrderedList 0…3` — tabs, then Watch Now, Movies and Series sections.
  func openOrderedListForDebugging(_ index: Int, editing: Bool) {
    guard orderedLists.indices.contains(index) else { return }
    pushForDebugging(orderedListPage(orderedLists[index]), editing: editing)
  }

  private func pushForDebugging(_ page: TSKPage, editing: Bool) {
    host.push(page)
    guard editing else { return }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(1.5))
      self?.host.topController.map(TSKPageController.beginEditing)
    }
  }
#endif

  /// Full-screen tools get their own stack: some push routes (Player cases opens the real
  /// player routes), and a presented page is outside every other one.
  ///
  /// `inStack: false` is for pages that bring their own navigation container. Pulse's tvOS
  /// `ConsoleView` nests a `NavigationView` and injects its view models inside it; under an
  /// outer stack its links push onto ours, outside that injection, and `ConsoleFiltersView`
  /// traps on the missing `ConsoleFiltersViewModel`.
  private func present(_ view: some View, inStack: Bool = true) {
    host.present(host_(inStack ? AnyView(NavigationStack { view }) : AnyView(view)))
  }
  
  /// Pushed into the settings split. The left column is the chart and the
  /// budget bar. The right column starts with iCloud, then one row per colour.
  private func presentStorage() {
    guard !storageOpening else { return }
    storageOpening = true
    Task { @MainActor in
      await self.storageModel.refresh(appContext: AppContext.shared)
      self.storageOpening = false
      self.storageCharts = [:]
      self.storagePreviewControllers = [:]
      self.host.push(self.storagePage())
    }
  }

  private func storagePage() -> TSKPage {
    TSKPage(
      title: "Storage & Data".localized,
      focusedPreview: { [unowned self] key, _ in
        self.storagePreview(page: "root", key: key)
      },
      idlePreview: { [unowned self] in
        self.storagePreview(page: "root", key: nil)
      },
      sections: { [unowned self] in
        self.storageSections()
      }
    )
  }

  /// `key` nil is the whole chart. A slice id isolates that piece. Nothing is
  /// written under the chart; the bar under it is part of the chart view.
  private func storagePreview(page: String, key: String?) -> UIViewController {
    let highlight = (key == nil || key == "all") ? nil : key
    let chart = storageCharts[page] ?? StorageChartController()
    storageCharts[page] = chart
    let slices = storageChartSlices()
    chart.model.apply(
      slices: slices,
      highlightedID: highlight,
      capacity: storageCapacity(highlight: highlight, slices: slices)
    )
    if let controller = storagePreviewControllers[page] {
      controller.perform(NSSelectorFromString("setAttributedDescriptionText:"), with: nil)
      return controller
    }
    let controller = TSKPreview.make(contentView: chart.view, description: nil) ?? UIViewController()
    storagePreviewControllers[page] = controller
    return controller
  }

  private func storageChartSlices() -> [StorageChartSlice] {
    let model = storageModel
    var rows: [(String, Int64)] = [
      ("artwork", Int64(model.artworkDiskBytes)),
      ("catalog", model.catalogBytes),
      ("metadata", model.metadataBytes),
      ("log", model.log.totalBytes),
      ("other", Int64(model.urlCacheDiskBytes) + model.apiResponseBytes + model.hlsTempBytes),
    ]
    if FeatureFlags.downloadsEnabled {
      rows.append(("downloads", model.downloadsBytes))
    }
    return rows.map { id, bytes in
      StorageChartSlice(
        id: id,
        title: Self.storageSliceTitle(id),
        color: Self.storageSliceColor(id),
        bytes: bytes
      )
    }
  }

  /// Pictures and the network log have a real cap. Everything else is bounded
  /// by the disk, which is what the bar shows so a full cache is obvious
  /// against the free space.
  private func storageCapacity(highlight: String?, slices: [StorageChartSlice]) -> StorageCapacity {
    let free = storageModel.freeBytes
    switch highlight {
    case "artwork":
      return StorageCapacity(
        used: Int64(storageModel.artworkDiskBytes),
        limit: Int64(Artwork.diskByteLimit),
        free: free,
        capped: true
      )
    case "log":
      return StorageCapacity(
        used: storageModel.log.totalBytes,
        limit: Int64(NetworkDiagnostics.storeByteLimit),
        free: free,
        capped: true
      )
    default:
      let used = slices.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
      let volume = storageModel.volumeBytes
      let ceiling = volume > 0 ? volume : used + max(free, 0)
      return StorageCapacity(used: used, limit: max(ceiling, 1), free: free, capped: false)
    }
  }

  private static func storageSliceTitle(_ id: String) -> String {
    switch id {
    case "artwork": "Pictures".localized
    case "catalog": "Catalog".localized
    case "metadata": "Metadata".localized
    case "log": "Network log".localized
    case "downloads": "Downloads".localized
    default: "Other".localized
    }
  }

  /// The row's colour, so the list and the chart use the same piece.
  private static func storageSliceMark(_ id: String) -> String {
    switch id {
    case "artwork": "🔵"
    case "catalog": "🟢"
    case "metadata": "🟠"
    case "log": "🟣"
    case "downloads": "🔷"
    default: "⚪️"
    }
  }

  private static func storageSliceColor(_ id: String) -> Color {
    switch id {
    case "artwork": .blue
    case "catalog": .green
    case "metadata": .orange
    case "log": .purple
    case "downloads": .teal
    default: .gray
    }
  }

  private func storageSections() -> [TSKSection] {
    let slices = storageChartSlices()
    let caches = slices.map { slice in
      TSKRow(
        title: "\(Self.storageSliceMark(slice.id))  \(slice.title)",
        kind: .action(pushes: true) { [unowned self] in
          self.host.push(self.storageDetailPage(id: slice.id))
        },
        previewKey: slice.id,
        trailingValue: StorageByteFormat.string(slice.bytes)
      )
    }
    return [
      TSKSection(rows: [
        TSKRow(
          title: "iCloud".localized,
          kind: .choice(
            key: "libraryPlace",
            values: [LibraryPlace.device as NSString, LibraryPlace.iCloud as NSString],
            label: { value in
              let raw = value as? String
              return raw == LibraryPlace.iCloud ? "iCloud" : "On this device".localized
            }
          )
        ),
      ]),
      TSKSection(rows: caches),
    ]
  }

  private func storageDetailPage(id: String) -> TSKPage {
    TSKPage(
      title: Self.storageSliceTitle(id),
      focusedPreview: { [unowned self] _, _ in self.storagePreview(page: id, key: id) },
      idlePreview: { [unowned self] in self.storagePreview(page: id, key: id) },
      sections: { [unowned self] in self.storageDetailSections(id) }
    )
  }

  private func storageDetailSections(_ id: String) -> [TSKSection] {
    let model = storageModel
    let localOnly = "This only affects local caches — nothing on your account changes.".localized
    switch id {
    case "artwork":
      var rows = model.artworkGroups.map { group in
        storageInfo(Self.artworkGroupTitle(group.id), Self.countAndSize(group.count, group.bytes))
      }
      let classified = model.artworkGroups.reduce(Int64(0)) { $0 + $1.bytes }
      let rest = Int64(model.artworkDiskBytes) - classified
      if rest > 64 * 1024 {
        rows.append(storageInfo("Also on disk", StorageByteFormat.string(rest)))
      }
      rows.append(storageInfo(
        "Memory",
        "\(StorageByteFormat.string(Int64(model.artworkMemoryBytes))) · \("Limit".localized) \(StorageByteFormat.string(Int64(Artwork.memoryByteLimit)))"
      ))
      rows.append(storageClear(
        "Clear pictures",
        enabled: model.artworkDiskBytes > 0 || model.artworkMemoryBytes > 0,
        confirm: "Clear pictures?",
        message: localOnly
      ) { [weak self] in
        self?.storageModel.clearArtworkCache()
      })
      return [TSKSection(rows: rows)]
    case "catalog":
      return [TSKSection(rows: [
        storageInfo("Catalog rows", Self.countAndSize(model.rowCount, model.rowSnapshotBytes)),
        storageInfo("Title records", Self.countAndSize(model.recordCount, model.recordBytes)),
        storageClear("Clear catalog cache", enabled: model.catalogBytes > 0,
                     confirm: "Clear catalog cache?", message: localOnly) { [weak self] in
          self?.storageModel.clearRowSnapshots()
        },
      ])]
    case "metadata":
      var rows = model.metadataGroups.map { group in
        storageInfo(Self.metadataGroupTitle(group.id), Self.countAndSize(group.count, group.bytes))
      }
      if rows.isEmpty, model.metadataBytes > 0 {
        rows.append(storageInfo("Also on disk", StorageByteFormat.string(model.metadataBytes)))
      }
      rows.append(storageClear("Clear metadata cache", enabled: model.metadataBytes > 0,
                               confirm: "Clear metadata cache?", message: localOnly) { [weak self] in
        await self?.storageModel.clearMetadata()
      })
      return [TSKSection(rows: rows)]
    case "log":
      return [TSKSection(rows: [
        storageInfo("Logs", "\(model.log.messageCount) · \(StorageByteFormat.string(model.log.logsBytes))"),
        storageInfo("Blobs", StorageByteFormat.string(model.log.blobsBytes)),
        storageInfo("Requests", "\(model.log.requestCount)"),
        TSKRow(title: "Open network log".localized,
               kind: .action(pushes: true) { [unowned self] in self.presentPulseConsole() }),
        storageClear("Clear network log", enabled: model.log.totalBytes > 0,
                     confirm: "Clear network log?", message: localOnly) { [weak self] in
          self?.storageModel.clearNetworkLog()
        },
      ])]
    case "downloads":
      return [TSKSection(rows: [
        storageInfo("Downloaded files", "\(model.downloadsCount)"),
        storageInfo("Downloads size", StorageByteFormat.string(model.downloadsBytes)),
      ])]
    default:
      var rows = [
        storageInfo(
          "URL cache, disk",
          "\(StorageByteFormat.string(Int64(model.urlCacheDiskBytes))) · \("Limit".localized) \(StorageByteFormat.string(Int64(URLCache.shared.diskCapacity)))"
        ),
        storageInfo(
          "URL cache, memory",
          "\(StorageByteFormat.string(Int64(model.urlCacheMemoryBytes))) · \("Limit".localized) \(StorageByteFormat.string(Int64(URLCache.shared.memoryCapacity)))"
        ),
        storageInfo("API responses", StorageByteFormat.string(model.apiResponseBytes)),
        storageClear("Clear URL cache", enabled: model.urlCacheDiskBytes > 0 || model.urlCacheMemoryBytes > 0,
                     confirm: "Clear URL cache?", message: localOnly) { [weak self] in
          self?.storageModel.clearURLCache()
        },
        storageClear("Clear API responses", enabled: model.apiResponseBytes > 0,
                     confirm: "Clear API responses?", message: localOnly) { [weak self] in
          self?.storageModel.clearAPIResponses()
        },
        storageInfo("Recent searches", "\(model.searchRecents)"),
        storageClear("Clear search recents", enabled: model.searchRecents > 0,
                     confirm: "Clear search recents?", message: "Recent searches on this device are removed.".localized) { [weak self] in
          self?.storageModel.clearSearchRecents()
        },
      ]
      if model.hlsTempBytes > 0 {
        rows.append(storageInfo("HLS temp files", StorageByteFormat.string(model.hlsTempBytes)))
        rows.append(storageClear("Clear HLS temp files", enabled: true,
                                 confirm: "Clear HLS temp files?", message: localOnly) { [weak self] in
          self?.storageModel.clearHLSTemp()
        })
      }
      return [TSKSection(rows: rows)]
    }
  }

  private static func countAndSize(_ count: Int, _ bytes: Int64) -> String {
    let size = StorageByteFormat.string(bytes)
    if count > 0, bytes > 0 { return "\(count) · \(size)" }
    if count > 0 { return "\(count)" }
    return size
  }

  private static func artworkGroupTitle(_ id: String) -> String {
    switch id {
    case "logos": "Logos"
    case "posters": "Posters"
    case "backdrops": "Backdrops"
    case "stills": "Stills"
    case "people": "Cast photos"
    default: "Other pictures"
    }
  }

  private static func metadataGroupTitle(_ id: String) -> String {
    switch id {
    case "tmdb_find": "TMDB matches"
    case "tmdb_details": "TMDB titles"
    case "tmdb_season": "TMDB seasons"
    case "tmdb_person": "TMDB people"
    case "kinopoisk_details": "Kinopoisk titles"
    case "kinopoisk_staff": "Kinopoisk cast"
    case "kinopoisk_awards": "Kinopoisk awards"
    case "kinopoisk_images": "Kinopoisk images"
    case "kinopoisk_facts": "Kinopoisk facts"
    case "kinopoiskProxy_reviews": "Kinopoisk reviews"
    case "kinopoiskProxy_staff": "Proxy cast"
    case "kinopoiskProxy": "Kinopoisk proxy"
    default: "Other metadata"
    }
  }

  private func storageInfo(_ title: String, _ value: String) -> TSKRow {
    TSKRow(title: title.localized, kind: .info(value: value), previewKey: "all")
  }

  private func storageClear(
    _ title: String,
    enabled: Bool,
    confirm: String,
    message: String,
    work: @escaping () async -> Void
  ) -> TSKRow {
    TSKRow(
      title: title.localized,
      kind: .action(pushes: false) { [weak self] in
        self?.confirmStorageClear(title: confirm.localized, message: message, work: work)
      },
      isEnabled: enabled
    )
  }

  private func confirmStorageClear(title: String, message: String, work: @escaping () async -> Void) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Clear".localized, style: .destructive) { [weak self] _ in
      guard let self else { return }
      Task { @MainActor in
        await work()
        await self.storageModel.refresh(appContext: AppContext.shared)
        let slices = self.storageChartSlices()
        for chart in self.storageCharts.values {
          chart.model.apply(
            slices: slices,
            highlightedID: chart.model.highlightedID,
            capacity: self.storageCapacity(highlight: chart.model.highlightedID, slices: slices)
          )
        }
        self.host.reloadPages()
      }
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  /// kino.pub's API hosts as the system's choice list: the checked one is in use, each
  /// row says what that host did last, the description carries the fallback rule.
  private func apiHostRow() -> TSKRow {
    let snapshot = AppContext.apiHosts.snapshot()
    let outcomes = snapshot.outcomes
    let labels = Dictionary(uniqueKeysWithValues: snapshot.hosts.map { ($0.id, $0.label) })
    // Кинопаб's status page (kinopub.online) first: when every host says 502, it says why.
    let status = KinopubStatusMonitor.shared.current
    Task.detached(priority: .utility) { await KinopubStatusMonitor.shared.refresh() }
    let statusLine = String(localized: "Kinopub status") + ": " + KinopubOutageText.summary(status)
      + (KinopubOutageText.lastOutage(status).map { "\n" + $0 } ?? "")
    return TSKRow(title: "API server".localized,
                  description: statusLine + "\n\n" + APIHostStatusText.footer(snapshot),
                  kind: .choice(key: "apiHost",
                                values: snapshot.hosts.map { $0.id as NSString },
                                label: { value in
                                  guard let id = value as? String, let label = labels[id] else { return nil }
                                  return "\(label) · \(APIHostStatusText.outcome(outcomes[id]))"
                                }))
  }

  /// Pulse's ConsoleView sets up its own environment internally, and wrapping it
  /// in our custom hosting closure prevents that initialization.
  private func presentPulseConsole() {
    let consoleView = NetworkConsoleView()
    // Create a plain UIHostingController without custom environment injection
    let controller = UIHostingController(rootView: consoleView)
    host.present(controller)
  }

  private func presentWorkerAdminTokenEntry() {
    let entry = WorkerAdminTextEntryViewController(
      initialText: WorkerImageAdminTokenStore.token ?? "",
      onCommit: { [unowned self] text in
        let filtered = WorkerAdminTokenSanitizer.filter(text)
        WorkerImageAdminTokenStore.token = filtered.isEmpty ? nil : filtered
        self.host.reloadPages()
      }
    )
    host.presentPopup(entry)
  }

  private func scopeLabel(_ scope: TrackMemoryScope) -> String {
    scope.displayLabel
  }

  private static func flagKey(_ flag: FeatureFlag) -> String { "flag_\(flag.rawValue)" }

  // MARK: - Bindings

  private func bindValues() {
    let store = host.store
    let defaults = UserDefaults.standard

    store.bind("language",
               get: { (defaults.string(forKey: "selectedLanguage")
                       ?? Locale.current.language.languageCode?.identifier ?? "en") as NSString },
               set: { [unowned self] value in
                 guard let code = value as? String else { return }
                 defaults.set(code, forKey: "selectedLanguage")
                 self.onLanguageChange(code)
               })
    store.bind("apiHost",
               get: { AppContext.apiHosts.current.id as NSString },
               set: { value in
                 guard let id = value as? String,
                       let host = AppContext.apiHosts.hosts.first(where: { $0.id == id }) else { return }
                 AppContext.apiHosts.select(host)
               })
    store.bindBool("sensitiveContentEnabled",
                   get: { SensitiveTopicsPreferences.isEnabled },
                   set: { defaults.set($0, forKey: DetailsEnrichmentItem.sensitiveContent.enabledKey) })
    store.bindBool("whereToWatchEnabled",
                   get: { WhereToWatchPreferences.isEnabled },
                   set: { defaults.set($0, forKey: DetailsEnrichmentItem.whereToWatch.enabledKey) })
    store.bind("whereToWatchCountry",
               get: { WhereToWatchPreferences.country as NSString },
               set: { [unowned self] value in
                 guard let code = value as? String else { return }
                 WhereToWatchPreferences.country = code
                 self.host.reloadPages()
               })
    store.bind("coverLanguage",
               get: { CoverArtworkPreferences.language.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String,
                       let language = CoverArtworkLanguage(rawValue: raw) else { return }
                 CoverArtworkPreferences.set(language)
               })
    store.bind(TVNavigationStyle.storageKey,
               get: { TVNavigationStyle.current.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String, TVNavigationStyle(rawValue: raw) != nil else { return }
                 defaults.set(raw, forKey: TVNavigationStyle.storageKey)
               })
    store.bind("appearancePreference",
               get: { AppearancePreference.current.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String,
                       AppearancePreference(rawValue: raw) != nil else { return }
                 defaults.set(raw, forKey: AppearancePreference.storageKey)
               })
    store.bind("titlePageBackground",
               get: { TitlePageBackgroundStyle.current.rawValue as NSString },
               set: { value in
                 guard let style = (value as? String).flatMap(TitlePageBackgroundStyle.init(rawValue:)) else { return }
                 TitlePageBackgroundStyle.current = style
               })
    @MainActor func bindLook(_ row: String, _ key: String, _ value: @escaping (TVPosterLook) -> String) {
      store.bind(row,
                 get: { value(.stored()) as NSString },
                 set: { defaults.set($0 as? String, forKey: key) })
    }
    // Ratings stand in one place: chosen for one, they leave the other, and its row says so.
    store.bind("tvPosterCaption",
               get: { TVPosterLook.stored().caption.rawValue as NSString },
               set: { [unowned store] value in
                 guard let choice = (value as? String).flatMap(TVPosterLook.Caption.init(rawValue:)) else { return }
                 if choice.isRating { defaults.set(TVPosterLook.Badge.none.rawValue, forKey: TVPosterLook.badgeKey) }
                 defaults.set(choice.rawValue, forKey: TVPosterLook.captionKey)
                 store.refresh("tvPosterBadge")
               })
    store.bind("tvPosterBadge",
               get: { TVPosterLook.stored().badge.rawValue as NSString },
               set: { [unowned store] value in
                 guard let choice = (value as? String).flatMap(TVPosterLook.Badge.init(rawValue:)) else { return }
                 if choice != .none, TVPosterLook.stored().caption.isRating {
                   defaults.set(TVPosterLook.Caption.title.rawValue, forKey: TVPosterLook.captionKey)
                 }
                 defaults.set(choice.rawValue, forKey: TVPosterLook.badgeKey)
                 store.refresh("tvPosterCaption")
               })
    bindLook("tvPosterCaptionMoment", TVPosterLook.captionMomentKey) { $0.captionMoment.rawValue }
    bindLook("tvPosterMarks", TVPosterLook.marksKey) { $0.marks.rawValue }
    bindLook("tvPosterBadgeSide", TVPosterLook.badgeSideKey) { $0.badgeSide.rawValue }
    bindLook("tvPosterBadgeMoment", TVPosterLook.badgeMomentKey) { $0.badgeMoment.rawValue }
    store.bind("tvPosterSources",
               get: { TVPosterLook.stored().sources.rawValue as NSString },
               set: { value in
                 guard let choice = (value as? String).flatMap(MediaCardCoverScores.init(rawValue:)) else { return }
                 defaults.set(choice.showsIMDb, forKey: MediaCardDisplayPreferences.showIMDbRatingKey)
                 defaults.set(choice.showsKinopoisk, forKey: MediaCardDisplayPreferences.showKinopoiskRatingKey)
               })
    store.bindBool("scorePlates",
                   get: { MediaScorePlates.isOn },
                   set: { defaults.set($0, forKey: MediaScorePlates.storageKey) })
    store.bind("scoreStyle",
               get: { MediaScoreStyle.current.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: MediaScoreStyle.storageKey) })
    store.bindBool("cardSortRatingsByVotes",
                   get: { MediaCardDisplayPreferences.sortRatingsByVotes },
                   set: { defaults.set($0, forKey: MediaCardDisplayPreferences.sortRatingsByVotesKey) })
    store.bind("streamQuality",
               get: { (defaults.string(forKey: StreamQuality.userDefaultsKey) ?? StreamQuality.auto.rawValue) as NSString },
               set: { defaults.set($0 as? String, forKey: StreamQuality.userDefaultsKey) })
    store.bind("skipDelay",
               get: { NSNumber(value: Int(SkipChipPreferences.delaySeconds)) },
               set: { defaults.set(($0 as? NSNumber)?.intValue, forKey: SkipChipPreferences.delayKey) })
    store.bind("skipStyle",
               get: { SkipChipPreferences.style.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: SkipChipPreferences.styleKey) })
    store.bind("skipCancel",
               get: { SkipChipPreferences.cancel.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: SkipChipPreferences.cancelKey) })
    store.bind("minimumDubKind",
               get: { NSNumber(value: defaults.object(forKey: PlaybackLanguagePreferences.minimumDubKindKey) as? Int
                                 ?? PlaybackLanguagePreferences.noDubFloor) },
               set: { defaults.set(($0 as? NSNumber)?.intValue, forKey: PlaybackLanguagePreferences.minimumDubKindKey) })
    store.bindBool("animeOriginalAudio",
                   get: { defaults.bool(forKey: PlaybackLanguagePreferences.animeOriginalAudioKey) },
                   set: { defaults.set($0, forKey: PlaybackLanguagePreferences.animeOriginalAudioKey) })
    store.bindBool("autoPlayNextEpisode",
                   get: { PlaybackPreferences.autoPlayNextEpisode },
                   set: { defaults.set($0, forKey: PlaybackPreferences.autoPlayNextEpisodeKey) })
    store.bindBool("autoPlayNextSeason",
                   get: { PlaybackPreferences.autoPlayNextSeason },
                   set: { defaults.set($0, forKey: PlaybackPreferences.autoPlayNextSeasonKey) })
    store.bind("continueWatchingWeeks",
               get: { NSNumber(value: ContinueWatchingPreferences.weeks) },
               set: { value in
                 guard let weeks = (value as? NSNumber)?.intValue else { return }
                 ContinueWatchingPreferences.setWeeks(weeks)
               })
    store.bindBool("continueWatchingBookmarks",
                   get: { ContinueWatchingPreferences.includesBookmarks },
                   set: { ContinueWatchingPreferences.setIncludesBookmarks($0) })
    store.bindBool("iCloudSync",
                   get: { SettingsCloudSync.shared.isEnabled },
                   set: { [unowned self] in
                     SettingsCloudSync.shared.setEnabled($0)
                     self.host.reloadPages()
                   })
    store.bind("subtitleMode",
               get: { PlaybackLanguagePreferences.subtitleMode.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String, let mode = SubtitleMode(rawValue: raw) else { return }
                 PlaybackLanguagePreferences.setSubtitleMode(mode)
               })
    store.bindBool("subtitlesNonCC", get: { SubtitlePreferences.preferNonCCSubtitles },
                   set: { defaults.set($0, forKey: SubtitlePreferences.preferNonCCKey) })
    store.bindBool("subtitlesDual", get: { SubtitlePreferences.dualSubtitlesEnabled },
                   set: { defaults.set($0, forKey: SubtitlePreferences.dualSubtitlesKey) })
    store.bind("subtitlesSecondLanguage",
               get: { SubtitlePreferences.secondSubtitleLanguage as NSString },
               set: { defaults.set($0 as? String, forKey: SubtitlePreferences.secondSubtitleLanguageKey) })
    store.bindBool("streamToPulse", get: { defaults.bool(forKey: DiagnosticsSettings.remoteLoggingKey) },
                   set: { isOn in
                     defaults.set(isOn, forKey: DiagnosticsSettings.remoteLoggingKey)
                     NetworkDiagnostics.setRemoteLoggingEnabled(isOn)
                   })
    store.bindBool("activityOverlay", get: { defaults.bool(forKey: DiagnosticsSettings.activityOverlayKey) },
                   set: { defaults.set($0, forKey: DiagnosticsSettings.activityOverlayKey) })
    store.bindBool("focusOverlay", get: { defaults.bool(forKey: DiagnosticsSettings.focusOverlayKey) },
                   set: { defaults.set($0, forKey: DiagnosticsSettings.focusOverlayKey) })

    bindDevice("device4K", \.support4k)
    bindDevice("deviceHEVC", \.supportHevc)
    bindDevice("deviceHDR", \.supportHdr)
    bindDevice("deviceMixedPlaylist", \.mixedPlaylist)
    bindDeviceChoice("deviceStreamType", \.streamingType)
    bindDeviceChoice("deviceServerLocation", \.serverLocation)

    for (integration, provider) in IntegrationKeyProvider.all {
      store.bindBool("\(integration.id)KeyEnabled",
                     get: { provider.isEnabled },
                     set: { [unowned self] isOn in
                       provider.isEnabled = isOn
                       self.host.reloadPages()
                     })
    }
    store.bindBool("encryptedDNS", get: { EncryptedDNS.isOn() },
                   set: { isOn in Task { await EncryptedDNS.shared.setOn(isOn) } })
    for kind in KeepAfterSignOut.allCases {
      store.bindBool(kind.settingsKey, get: { kind.isOn() }, set: { kind.set($0) })
    }
    for item in Integration.allCases.flatMap({ [$0.dataSwitch].compactMap(\.self) + $0.trackingSwitches }) {
      store.bindBool(item.key,
                     get: { item.isOn },
                     set: { [unowned self] isOn in
                       defaults.set(isOn, forKey: item.key)
                       self.host.reloadPages()
                     })
    }
    store.bindBool("tmdbProxy",
                   get: { !(IntegrationKeyProvider.tmdb.isConnected && IntegrationKeyProvider.tmdb.isEnabled) },
                   set: { [unowned self] isOn in
                     IntegrationKeyProvider.tmdb.isEnabled = !isOn
                     self.host.reloadPages()
                   })
    for flag in FeatureFlag.allCases {
      store.bindBool(Self.flagKey(flag), get: { flag.storedValue }, set: { flag.set($0) })
    }

    // Banner Lab bindings
    store.bind("bannerFocusState",
               get: { [unowned self] in self.bannerFocusState.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let state = BannerLabFocusState(rawValue: raw) else { return }
                 self.bannerFocusState = state
               })
    store.bind("bannerPreset",
               get: { [unowned self] in self.bannerPreset.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let preset = BannerLabPreset(rawValue: raw) else { return }
                 self.applyBannerPreset(preset)
               })
    store.bind("bannerSampleID",
               get: { [unowned self] in NSNumber(value: self.bannerSampleID) },
               set: { [unowned self] value in
                 guard let id = (value as? NSNumber)?.intValue else { return }
                 self.bannerSampleID = id
               })
    store.bind("bannerLogoPlacement",
               get: { [unowned self] in self.bannerLogoPlacement.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let placement = TVPageBannerLogoPlacement(rawValue: raw) else { return }
                 self.bannerLogoPlacement = placement
               })
    store.bind("bannerAlignment",
               get: { [unowned self] in self.bannerAlignment.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let alignment = TVPageBannerContentAlignment(rawValue: raw) else { return }
                 self.bannerAlignment = alignment
               })
    store.bindBool("bannerShowsPoster",
                   get: { [unowned self] in self.bannerShowsPoster },
                   set: { [unowned self] in self.bannerShowsPoster = $0 })
    store.bind("bannerScrim",
               get: { [unowned self] in self.bannerScrimChoice.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let scrim = BannerLabScrim(rawValue: raw) else { return }
                 self.bannerScrimChoice = scrim
               })
    store.bind("bannerBlend",
               get: { [unowned self] in self.bannerBlend.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let blend = TVPageBannerBlend(rawValue: raw) else { return }
                 self.bannerBlend = blend
               })
    store.bindBool("bannerVibranceEnabled",
                   get: { [unowned self] in self.bannerVibranceEnabled },
                   set: { [unowned self] in self.bannerVibranceEnabled = $0 })
    store.bind("bannerVibrance",
               get: { [unowned self] in NSNumber(value: self.bannerVibrance) },
               set: { [unowned self] value in
                 guard let v = (value as? NSNumber)?.doubleValue else { return }
                 self.bannerVibrance = v
               })
    store.bindBool("bannerShowsVotes",
                   get: { [unowned self] in self.bannerShowsVotes },
                   set: { [unowned self] in self.bannerShowsVotes = $0 })
    store.bind("bannerRatingLimit",
               get: { [unowned self] in NSNumber(value: self.bannerRatingLimit) },
               set: { [unowned self] value in
                 guard let limit = (value as? NSNumber)?.intValue else { return }
                 self.bannerRatingLimit = limit
               })
    store.bindBool("bannerFilterNoise",
                   get: { [unowned self] in self.bannerFilterNoise },
                   set: { [unowned self] in self.bannerFilterNoise = $0 })
    store.bindBool("bannerFilterDominant",
                   get: { [unowned self] in self.bannerFilterDominant },
                   set: { [unowned self] in self.bannerFilterDominant = $0 })
    store.bindBool("bannerShowsAggregate",
                   get: { [unowned self] in self.bannerShowsAggregate },
                   set: { [unowned self] in self.bannerShowsAggregate = $0 })
    store.bindBool("bannerAggregateOnly",
                   get: { [unowned self] in self.bannerAggregateOnly },
                   set: { [unowned self] in self.bannerAggregateOnly = $0 })
    store.bindBool("bannerDedupAggregate",
                   get: { [unowned self] in self.bannerDedupAggregate },
                   set: { [unowned self] in self.bannerDedupAggregate = $0 })

    // Rows that depend on another row's value, and the experiments page's pending-quit row.
    store.bind("libraryPlace",
               get: { LibraryPlace.raw as NSString },
               set: { value in
                 let raw = (value as? String) == LibraryPlace.iCloud ? LibraryPlace.iCloud : LibraryPlace.device
                 UserDefaults.standard.set(raw, forKey: LibraryPlace.defaultsKey)
               })

    store.didWrite = { [unowned self] key in
      if ["subtitlesEnglish", "subtitlesDual", "autoPlayNextEpisode", "libraryPlace", "iCloudSync"].contains(key)
          || key.hasPrefix("flag_") {
        self.host.reloadPages()
      } else if key.hasPrefix("banner") {
        self.updateBannerState()
      }
    }
    watchCloudSyncStatus()
    // The row says which server is in use, and comes to it a moment after the switch.
    encryptedDNSObserver = NotificationCenter.default.publisher(for: EncryptedDNS.didChangeNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.host.reloadPages() } }
  }

  /// The iCloud row's description is read when the page is built; a sync that finishes
  /// (or a full store reported) later must rebuild it. So must a sign-in made on another
  /// device (`AccountRelay`) while Accounts is open.
  private func watchCloudSyncStatus() {
    withObservationTracking {
      _ = SettingsCloudSync.shared.statusText
      _ = Soap4meAccount.shared.session
      _ = FilmixAccount.shared.username
      _ = LampacAccount.shared.server
      _ = TVSourceStore.shared.servers
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.host.reloadPages()
        self.watchCloudSyncStatus()
      }
    }
  }

  /// There is no Save button on a remote: a change is sent as it is made.
  private func bindDevice(_ key: String, _ keyPath: WritableKeyPath<DeviceSettings, Bool>) {
    host.store.bindBool(key, get: { [unowned self] in self.device.settings[keyPath: keyPath] },
                        set: { [unowned self] in
                          self.device.settings[keyPath: keyPath] = $0
                          self.saveDevice()
                        })
  }

  private func bindDeviceChoice(_ key: String, _ keyPath: WritableKeyPath<DeviceSettings, Int>) {
    host.store.bind(key, get: { [unowned self] in NSNumber(value: self.device.settings[keyPath: keyPath]) },
                    set: { [unowned self] value in
                      guard let id = (value as? NSNumber)?.intValue else { return }
                      if keyPath == \DeviceSettings.serverLocation { return self.chooseServer(id) }
                      self.device.settings[keyPath: keyPath] = id
                      self.saveDevice()
                    })
  }

  /// A server picked by hand is the viewer's, not `ServerLocationAuto`'s.
  private func chooseServer(_ id: Int) {
    ServerLocationAuto.isOn = false
    device.settings.serverLocation = id
    host.reloadPages()
    saveDevice()
  }

  private func saveDevice() {
    Task {
      await device.save(deviceService: deviceService, errorHandler: errorHandler)
      host.reloadPages()
    }
  }
}

// MARK: - Catalogue

extension TVSettingsCatalog {
  /// The same categories, in the same order, as the Mac's and iPhone's Settings
  /// (`SettingsCategory`), less what tvOS has no use for (downloads, notifications).
  enum Category: String, CaseIterable {
    case account, videoAudio, dataSources, device, appearance, tabs, sync, server, storage, advanced, experiments, developer, about

    /// The first level. Experiments and Developer live inside Advanced, as the system
    /// keeps its own tools a level down (Sasha 2026-12-17); Storage & Data stands alone.
    static let root: [Category] = allCases.filter { $0 != .experiments && $0 != .developer }

    var title: String {
      switch self {
      case .account: "Settings_Accounts".localized
      case .videoAudio: "Playback".localized
      case .dataSources: "Integrations".localized
      case .device: "Devices".localized
      case .appearance: "Appearance".localized
      case .tabs: "Settings_Tabs".localized
      case .sync: "Settings_Sync".localized
      case .server: "Network".localized
      case .storage: "Storage & Data".localized
      case .advanced: "Advanced".localized
      case .experiments: "Feature flags".localized
      case .developer: "For developers".localized
      case .about: "About".localized
      }
    }

    var symbol: String {
      switch self {
      case .account: "person.2.crop.square.stack"
      case .videoAudio: "play.rectangle"
      case .dataSources: "puzzlepiece.extension"
      case .device: "appletv"
      case .appearance: "paintbrush"
      case .tabs: "square.grid.2x2"
      case .sync: "icloud"
      case .server: "network"
      case .storage: "internaldrive"
      case .advanced: "gearshape.2"
      case .experiments: "flask"
      case .developer: "hammer"
      case .about: "info.circle"
      }
    }

    var tip: String {
      switch self {
      case .account: "Settings_Tip_Accounts".localized
      case .videoAudio: "Settings_Tip_VideoAudio".localized
      case .dataSources: "Settings_Tip_Integrations".localized
      case .device: "Settings_Tip_Device".localized
      case .appearance: "Settings_Tip_Appearance".localized
      case .tabs: "Settings_Tip_Tabs".localized
      case .sync: "Settings_Tip_Sync".localized
      case .server: "Settings_Tip_Network".localized
      case .storage: "Settings_Tip_Storage".localized
      case .advanced: "Settings_Tip_Advanced".localized
      case .experiments: "Settings_Tip_Experiments".localized
      case .developer: "Settings_Tip_Developer".localized
      case .about: "Settings_Tip_About".localized
      }
    }

    var usesDeviceSettings: Bool { self == .server || self == .device }
  }

  /// Developer tools — full-screen, so presented over Settings rather than pushed into
  /// its list column. Listed in every build.
  enum Lab: String, CaseIterable {
    case playerCases, tvUIKitGallery, bannerLab
#if DEBUG
    case navFocusLab
#endif
    case libraryLab, typeStyles, streamSurvey

    var title: String {
      switch self {
      case .playerCases: "Player cases"
      case .tvUIKitGallery: "TVUIKit Gallery"
      case .bannerLab: "Home Banner Lab"
#if DEBUG
      case .navFocusLab: "Navigation / Focus Lab"
#endif
      case .libraryLab: "Library Sidebar Lab"
      case .typeStyles: "Type Styles"
      case .streamSurvey: "Stream survey".localized
      }
    }

    var description: String? {
      switch self {
      case .streamSurvey: return "Settings_Tip_Diagnostics".localized
      case .bannerLab: return "Интерактивная настройка баннера главной: логотип, выравнивание, постер, scrim, blend и каталожные ID."
      default: return "Settings_Tip_Developer".localized
      }
    }

    @MainActor @ViewBuilder
    var page: some View {
      switch self {
      case .playerCases: PlayerCasesView()
      case .tvUIKitGallery: TVUIKitComponentGalleryView()
      case .bannerLab: TVPageBannerLabView()
#if DEBUG
      case .navFocusLab: NavigationFocusLabView()
#endif
      case .libraryLab: LibrarySidebarLabView()
      case .typeStyles: SystemTypeStylesCatalogView()
      case .streamSurvey: StreamSurveyView()
      }
    }
  }
}

private extension UIFont {
  func withWeight(_ weight: UIFont.Weight) -> UIFont {
    UIFont.systemFont(ofSize: pointSize, weight: weight)
  }
}

// MARK: - SwiftUI entry

/// tvOS Settings when TVSettingKit is present. `TVProfileSettingsView` is the fallback.
struct TVSettingKitSettingsView: View {
  let model: ProfileModel
  let kinopoiskKeyProvider: IntegrationKeyProvider
  var onLogout: () -> Void
  var onLanguageChange: (String) -> Void

  @Environment(\.appContext) private var appContext
  @Environment(ErrorHandler.self) private var errorHandler
  // Forwarded to presented SwiftUI pages: UIKit-hosted pages do not inherit the environment.
  @Environment(NavigationState.self) private var navigationState
  @EnvironmentObject private var authState: AuthState
  @EnvironmentObject private var networkMonitor: NetworkMonitor

  @State private var catalog: TVSettingsCatalog?
  @State private var depth = 0
#if DEBUG
  @State private var didOpenDebugPage = false
#endif

  var body: some View {
    Group {
      if let catalog {
        TSKSplitView(host: catalog.host, root: catalog.rootPage)
      } else {
        Color.clear
      }
    }
    // The split lays out its own title and columns from the full screen, like the
    // Settings app; it reads UIKit's safe area itself.
    .ignoresSafeArea()
    .toolbar(depth > 0 ? .hidden : .automatic, for: .tabBar)
    // In the sidebar (`TVNavigationStyle.sidebar`) the system's `.sidebarAdaptable` takes
    // Menu before the settings stack pops, so a subpage opened the sidebar instead of
    // going back (simulator, tvOS 26.5 and 27.3, 2026-12-01). Pop it here while deeper
    // than the first level; at the first level `nil` leaves Menu to the sidebar.
    .onExitCommand(perform: depth > 0 && TVNavigationStyle.current == .sidebar
                   ? { catalog?.host.pop() } : nil)
    // Deep in Settings the tab bar is hidden, so leaving is Menu back to the top — unless
    // something else selects another tab. Coming back then reopened the page it was left
    // on with the tab bar already gone (Sasha, 2026-10-25: Experiments, after a Top Shelf
    // title). Leaving resets Settings to its first level, as Menu would have.
    .onChange(of: navigationState.selectedTab) { _, tab in
      if tab != .settings {
        catalog?.host.resetToRoot()
      }
    }
    .onAppear {
      if catalog == nil {
        let catalog = TVSettingsCatalog(
          model: model,
          kinopoiskKeyProvider: kinopoiskKeyProvider,
          deviceService: appContext.deviceService,
          errorHandler: errorHandler,
          onLogout: onLogout,
          onLanguageChange: onLanguageChange,
          isSignedIn: { [authState] in authState.phase == .signedIn },
          hosting: { [appContext, navigationState, errorHandler, authState, networkMonitor] view in
            UIHostingController(rootView: view
              .environment(\.appContext, appContext)
              .environment(navigationState)
              .environment(errorHandler)
              .environmentObject(authState)
              .environmentObject(networkMonitor))
          }
        )
        catalog.host.onDepthChange = { depth = $0 }
        catalog.host.editsFullScreen = { TVNavigationStyle.current == .sidebar }
        self.catalog = catalog
      }
      if let raw = UserDefaults.standard.string(forKey: "PIRATICOpenSettingsCategoryOnce"),
         let category = TVSettingsCatalog.Category(rawValue: raw) {
        UserDefaults.standard.removeObject(forKey: "PIRATICOpenSettingsCategoryOnce")
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(150))
          self.catalog?.open(category)
        }
      }
    }
#if DEBUG
    // `-PIRATICSettingsPage <category>` opens a page and `-PIRATICSettingsLab <lab>` a
    // developer tool directly — the simulator's remote is too unreliable to walk there.
    .task {
      // Once per launch: `.task` runs again each time the tab comes back.
      guard !didOpenDebugPage else { return }
      didOpenDebugPage = true
      let defaults = UserDefaults.standard
      try? await Task.sleep(for: .seconds(1))
      if let raw = defaults.string(forKey: "PIRATICSettingsPage"),
         let category = TVSettingsCatalog.Category(rawValue: raw) {
        catalog?.open(category)
      }
      // `-PIRATICSettingsPopup history|licenses` opens About's popup.
      if let raw = defaults.string(forKey: "PIRATICSettingsPopup"),
         let popup = TVSettingsCatalog.AboutPopup(rawValue: raw) {
        catalog?.open(.about)
        try? await Task.sleep(for: .seconds(1))
        catalog?.presentPopup(popup)
      }
      if let raw = defaults.string(forKey: "PIRATICSettingsSourceForm") {
        catalog?.openSourceFormForDebugging(raw)
      }
      if let raw = defaults.string(forKey: "PIRATICSettingsLanguages") {
        // `-PIRATICSettingsLanguagesSeed en,ru,uk` starts the list from a known state.
        if let seed = defaults.string(forKey: "PIRATICSettingsLanguagesSeed") {
          PlaybackLanguageList.set(raw == "audio" ? .audio : .subtitles,
                                   seed.split(separator: ",").map(String.init))
        }
        try? await Task.sleep(for: .seconds(1))
        catalog?.openLanguageListForDebugging(raw, editing: defaults.bool(forKey: "PIRATICSettingsEditing"))
      }
      if defaults.object(forKey: "PIRATICSettingsOrderedList") != nil {
        try? await Task.sleep(for: .seconds(1))
        catalog?.openOrderedListForDebugging(defaults.integer(forKey: "PIRATICSettingsOrderedList"),
                                             editing: defaults.bool(forKey: "PIRATICSettingsEditing"))
      }
      if let raw = defaults.string(forKey: "PIRATICSettingsLab"),
         let lab = TVSettingsCatalog.Lab(rawValue: raw) {
        try? await Task.sleep(for: .seconds(1))
        catalog?.presentForDebugging(lab)
      }
    }
#endif
  }
}
#endif
