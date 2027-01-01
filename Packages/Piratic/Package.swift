// swift-tools-version: 6.2

import PackageDescription

/// The whole app below its target, one package with a target per module (as Plozz does).
/// Layers, lowest first — a target depends only on layers below it, never on a neighbour
/// in the Provider or Feature layers; `tools/arch-guard.py` checks it in CI:
///
///   Core       PiraticLogging, PiraticKit, PiraticMedia (provider-neutral model),
///              CoreModels (offers, provider and tracker protocols), CoreMediaServers
///   Catalog    PiraticMetadata (TMDB, the worker, scores)
///   Provider   KinoPubBackend (one playback source among many), ProviderJellyfin, ProviderPlex,
///              ProviderSoap4me, ProviderFilmix, ProviderLampac, ProviderOnlineVideo,
///              ProviderAddon, Trackers, Integrations (the services of Settings, a file each)
///   Service    Service…
///   CoreUI     CoreUI, UI… (shared components: buttons, photo viewer…; Core only below)
///   Feature    Feature…Core (logic, no UI), then Feature… (its views)
///   UI         PiraticUI (design system; today also feature views)
///   Cards      KinoPubCards (one source's payload as the UI's cards)
///   AppShell   AppShell
///
/// Each module keeps its old name: moving the six packages here changed no import.
/// The plan: https://claude.ai/artifact/7zcBWu8xCE65WwgGmXg48S
let package = Package(
  name: "Piratic",
  defaultLocalization: "en",
  platforms: [.macOS(.v26), .iOS(.v26), .tvOS("26.5"), .visionOS(.v26)],
  products: [
    .library(name: "PiraticLogging", targets: ["PiraticLogging"]),
    .library(name: "PiraticKit", targets: ["PiraticKit"]),
    .library(name: "PiraticMedia", targets: ["PiraticMedia"]),
    .library(name: "CoreModels", targets: ["CoreModels"]),
    .library(name: "CoreMediaServers", targets: ["CoreMediaServers"]),
    .library(name: "ProviderJellyfin", targets: ["ProviderJellyfin"]),
    .library(name: "ProviderPlex", targets: ["ProviderPlex"]),
    .library(name: "ProviderAddon", targets: ["ProviderAddon"]),
    .library(name: "ProviderSoap4me", targets: ["ProviderSoap4me"]),
    .library(name: "ProviderFilmix", targets: ["ProviderFilmix"]),
    .library(name: "ProviderLampac", targets: ["ProviderLampac"]),
    .library(name: "ProviderOnlineVideo", targets: ["ProviderOnlineVideo"]),
    .library(name: "PiraticMetadata", targets: ["PiraticMetadata"]),
    .library(name: "KinoPubBackend", targets: ["KinoPubBackend"]),
    .library(name: "FeatureLiveTVCore", targets: ["FeatureLiveTVCore"]),
    .library(name: "Trackers", targets: ["Trackers"]),
    .library(name: "Integrations", targets: ["Integrations"]),
    .library(name: "PiraticUI", targets: ["PiraticUI"]),
    .library(name: "KinoPubCards", targets: ["KinoPubCards"])
  ],
  dependencies: [
    // Artwork pipeline. Everything Nuke-shaped stays behind `Artwork` /
    // `CachedRemoteImage` / `TVUIKitRemoteImage` — no call site imports it.
    .package(url: "https://github.com/kean/Nuke.git", from: "13.2.0"),
    // Network log with bodies and history. Everything Pulse-shaped stays behind
    // `NetworkDiagnostics` / `NetworkConsoleView`.
    .package(url: "https://github.com/kean/Pulse.git", from: "5.2.3"),
    // The image gallery's pager on iPhone and iPad (`ImageGallery`): paging and zooming
    // `UIScrollView`s behind a SwiftUI view. iOS only; nothing else imports it.
    .package(url: "https://github.com/gh123man/SwiftUI-LazyPager.git", from: "1.2.1")
  ],
  targets: [
    // MARK: Core

    .target(name: "PiraticLogging"),
    .testTarget(name: "PiraticLoggingTests", dependencies: ["PiraticLogging"]),

    .target(name: "PiraticKit", dependencies: ["PiraticLogging"]),
    .testTarget(name: "PiraticKitTests", dependencies: ["PiraticKit"]),

    /// **Our model of a thing to watch** — provider-neutral. Nothing here knows kino.pub,
    /// TMDB or Kinopoisk exist: each source maps its own payload into `MediaFragment`s in
    /// its own module, and every surface reads the merged result. See `docs/media-model.md`.
    .target(name: "PiraticMedia", resources: [.process("Resources")]),
    .testTarget(name: "PiraticMediaTests", dependencies: ["PiraticMedia"]),

    /// **The product's contracts**: offers («where and how to watch»), playback providers
    /// and trackers as protocols, one ranking of offers. Features ask these; each source
    /// (`Provider…`) and tracker (`Tracker…`) conforms in its own target.
    .target(name: "CoreModels", dependencies: ["PiraticMedia"]),
    .testTarget(name: "CoreModelsTests", dependencies: ["CoreModels", "PiraticMedia"]),

    /// **A viewer's own server** (Plex, Jellyfin, Emby) in one shape: what it answers, how
    /// its file and voice are chosen, and `MediaServerPlugin`, which each kind conforms to in
    /// its own `Provider…` target.
    .target(name: "CoreMediaServers", dependencies: ["CoreModels"]),
    .testTarget(name: "CoreMediaServersTests", dependencies: ["CoreMediaServers"]),

    // MARK: Catalog

    .target(name: "PiraticMetadata", dependencies: ["PiraticLogging", "PiraticMedia"]),
    .testTarget(
      name: "PiraticMetadataTests",
      dependencies: ["PiraticMetadata", "PiraticMedia"],
      resources: [.copy("Fixtures")]),

    // MARK: Providers

    .target(
      name: "KinoPubBackend",
      dependencies: ["CoreMediaServers", "CoreModels", "PiraticLogging", "PiraticMedia"],
      resources: [.process("Resources")]),
    .testTarget(
      name: "KinoPubBackendTests",
      dependencies: ["CoreModels", "KinoPubBackend", "PiraticLogging", "PiraticMedia"],
      resources: [.copy("Fixtures")]),

    .target(name: "ProviderJellyfin", dependencies: ["CoreMediaServers", "CoreModels", "PiraticMedia"]),
    .testTarget(name: "ProviderJellyfinTests", dependencies: ["CoreMediaServers", "CoreModels", "ProviderJellyfin"]),

    .target(name: "ProviderSoap4me", dependencies: ["CoreModels", "PiraticLogging", "PiraticMedia", "PiraticMetadata"]),
    .testTarget(name: "ProviderSoap4meTests", dependencies: ["CoreModels", "PiraticMedia", "PiraticMetadata", "ProviderSoap4me"]),

    .target(name: "ProviderFilmix", dependencies: ["CoreModels", "PiraticLogging", "PiraticMedia"]),
    .testTarget(name: "ProviderFilmixTests", dependencies: ["CoreModels", "PiraticMedia", "ProviderFilmix"]),

    .target(name: "ProviderLampac", dependencies: ["CoreModels", "PiraticLogging", "PiraticMedia"]),
    .testTarget(name: "ProviderLampacTests", dependencies: ["CoreModels", "PiraticMedia", "ProviderLampac"]),

    /// VK Видео and Rutube.
    .target(name: "ProviderOnlineVideo", dependencies: ["CoreModels", "PiraticLogging", "PiraticMedia"]),
    .testTarget(name: "ProviderOnlineVideoTests", dependencies: ["CoreModels", "ProviderOnlineVideo"]),

    .target(name: "ProviderPlex", dependencies: ["CoreMediaServers", "CoreModels", "PiraticMedia"]),
    .testTarget(name: "ProviderPlexTests", dependencies: ["CoreMediaServers", "ProviderPlex"]),

    /// **A plugin added by its link**: a server that answers by the Stremio add-on protocol,
    /// a source of playback and a tracker as its manifest says. Nothing in the app uses it yet.
    .target(name: "ProviderAddon", dependencies: ["CoreMediaServers", "CoreModels", "PiraticMedia"]),
    .testTarget(name: "ProviderAddonTests", dependencies: ["CoreModels", "PiraticMedia", "ProviderAddon"]),

    /// **The trackers**: Trakt, WeTrakr, Simkl, MyShows, Shikimori, AniList, a file each.
    /// The app hands them the account and keeps the queue.
    .target(name: "Trackers", dependencies: ["CoreModels", "PiraticLogging", "PiraticMetadata"]),
    .testTarget(name: "TrackersTests", dependencies: ["CoreModels", "PiraticMetadata", "Trackers"]),

    /// **The services of Settings › Integrations**, each describing itself in a file of its own:
    /// name, icon, what it brings, how it is connected and switched. Data only; the app draws it.
    .target(name: "Integrations", dependencies: ["PiraticMetadata"]),
    .testTarget(name: "IntegrationsTests", dependencies: ["Integrations", "PiraticMetadata"]),

    // MARK: Features

    /// **Live TV without its views**: the channel list and its order, the guide (the worker's,
    /// a playlist's XMLTV), the viewer's own sources (M3U, Plex, Jellyfin, Emby) and their tuners,
    /// the broadcasts Home shows.
    .target(
      name: "FeatureLiveTVCore",
      dependencies: ["KinoPubBackend", "PiraticLogging", "ProviderJellyfin", "ProviderPlex"]),
    .testTarget(name: "FeatureLiveTVCoreTests", dependencies: ["FeatureLiveTVCore", "KinoPubBackend", "ProviderJellyfin", "ProviderPlex"]),

    // MARK: UI

    .target(
      name: "PiraticUI",
      dependencies: [
        "PiraticLogging",
        "PiraticKit",
        "PiraticMedia",
        "PiraticMetadata",
        .product(name: "Nuke", package: "Nuke"),
        // `TVPosterView` display path (`loadImage(into:)`). Imported only from
        // `TVUIKitRemoteImage` — no call site takes NukeExtensions.
        .product(name: "NukeExtensions", package: "Nuke"),
        .product(name: "Pulse", package: "Pulse"),
        // PulseUI does not compile for visionOS (Pulse 5.2.3 calls `glassEffect`, which
        // visionOS does not have); the Mac-style export placeholder stands in there.
        .product(name: "PulseUI", package: "Pulse", condition: .when(platforms: [.iOS, .macOS, .tvOS])),
        .product(name: "PulseProxy", package: "Pulse"),
        .product(name: "LazyPager", package: "SwiftUI-LazyPager", condition: .when(platforms: [.iOS]))
      ],
      // Declared explicitly: relying on SwiftPM to infer the asset catalogue meant
      // `Bundle.module` was not generated on every toolchain, and every
      // `Image(..., bundle: .module)` failed to compile.
      resources: [.process("Media.xcassets")]),
    .testTarget(
      name: "PiraticUITests",
      dependencies: ["PiraticUI", "PiraticLogging", "PiraticMedia", "PiraticMetadata",
                     .product(name: "Pulse", package: "Pulse")]),

    // MARK: Sources drawn as cards

    /// kino.pub's titles, episodes and versions as `PiraticUI`'s cards. The components know
    /// no source; each source's payload is turned into their values in a target like this.
    .target(name: "KinoPubCards", dependencies: ["KinoPubBackend", "PiraticMedia", "PiraticUI"]),
    .testTarget(name: "KinoPubCardsTests",
                dependencies: ["KinoPubBackend", "KinoPubCards", "PiraticMedia", "PiraticUI"])
  ],
  // Tools 6.2 is required for `.v26` platforms. Language mode 6: shared mutable
  // state is an actor, the main actor, or a `Mutex` — not a global `var`.
  swiftLanguageModes: [.v6]
)

#if os(Linux)
// **The logic modules on Linux** (`tools/linux-tests.sh`): the same targets and tests, minus
// those that need Apple's frameworks, so they are checked without a Mac or a simulator. A new
// module without UI joins by itself. `Linux/` holds stand-ins for the few Apple modules
// these import.
let needsApple = ["PiraticUI", "PiraticKit", "KinoPubCards"]
let stubs = ["FoundationGaps", "OSLog", "Combine", "CryptoKit", "Compression"]
package.products = []
package.dependencies = [.package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")]
package.targets.removeAll { target in needsApple.contains { target.name == $0 || target.name == $0 + "Tests" } }
for target in package.targets {
  if target.type == .regular { target.dependencies += stubs.map { .init(stringLiteral: $0) } }
  // `URLSession` lives in a module of its own there; `FoundationGaps` brings it to every file.
  target.swiftSettings = [.unsafeFlags(["-Xfrontend", "-import-module", "-Xfrontend", "FoundationGaps"])]
}
package.targets += stubs.map { stub in
  .target(name: stub,
          dependencies: stub == "CryptoKit" ? [.product(name: "Crypto", package: "swift-crypto")]
            : stub == "FoundationGaps" ? ["Compression"] : [],
          path: "Linux/\(stub)",
          linkerSettings: stub == "Compression" ? [.linkedLibrary("z")] : [])
}
#endif
