# Piratic

The ultimate media player for **Apple TV, iPhone, iPad, Mac and Apple Vision Pro**. Piratic brings
every video source into one library: Kinopub, soap4.me, Filmix, Lampac and live TV. Pick a film or
a series once, and Piratic shows where it can be watched, plays it in the system player and
remembers where you stopped, whichever source the episode came from.

Piratic aims for Apple-level **performance and feel**: a real multiplatform Apple app with a high
bar for focus, materials and system controls. Stock Apple TV, TV and Music patterns, native focus
lockups, the system player, Liquid Glass and scroll-edge chrome where they belong. Smooth scrolling
and fast page opens come first on every device. Not a website port: no site chrome, no hand-rolled
transport bars, no fake focus.

<!-- screenshots: Mac Home, Mac title page, iPad, iPhone, Apple TV, Vision Pro -->

## Features

- **One library, many sources.** Kinopub, soap4.me, Filmix and Lampac (Rezka, Kodik, Collaps)
  connect in Settings like accounts. «Смотреть» offers every version that is available, with
  audio tracks, subtitles, skip intro and resume working the same way for each.
- **Works without an account.** Home, films, series, search and title pages come from Piratic's
  own catalogue (TMDB, IMDb, Kinopoisk and more), so the app is useful before any source is
  connected.
- **Title pages with everything in one place.** Trailers in the banner and hero, logos and covers
  in your language, seasons and episodes with air dates, cast and crew, collections, similar
  titles, and «Где смотреть» across Russian and global streaming services.
- **Ratings and reviews.** IMDb, Kinopoisk, Rotten Tomatoes, Metacritic, Trakt, MyShows,
  Shikimori, MyAnimeList, Simkl, KION and others, split into critics and viewers, with user
  reviews from several sites.
- **Continue Watching, bookmarks and history** shared across your devices, new-episode
  notifications, and Top Shelf on Apple TV.
- **Downloads** on iPhone, iPad and Mac for watching offline.
- **Live TV** with channel guides.
- **Change Images.** Pick a different poster, cover or logo for any title from TMDB, fanart.tv,
  TVDB, Kinopoisk and other sources.

## Platforms

| Platform | Minimum |
| --- | --- |
| tvOS | 26.5 |
| iOS / iPadOS | 26.5 |
| macOS | 26.5 |
| visionOS | 26.4 |

One multiplatform target. Each platform keeps its own conventions: focus and shelves on Apple TV,
tab bar on iPhone, sidebar on iPad and Mac, menus, toolbars and keyboard shortcuts on Mac.

## Building

Requires Xcode 26.6 or later.

```
git clone https://github.com/HipsterCat/piratic-player-app.git
cd piratic-player-app
open Piratic.xcodeproj
```

Choose the `Piratic` scheme and an Apple TV, iPhone, iPad, Mac or Apple Vision Pro destination.

## Stack

- **UI:** SwiftUI on every platform, UIKit where SwiftUI falls short (player, shelves, the Apple TV
  focus engine), TVUIKit for native Apple TV lockups, AppKit for Mac windows, menus and toolbars.
- **Playback:** AVKit and AVFoundation (system player, Picture in Picture, HLS with injected
  subtitles and chapters).
- **System:** Swift Charts, TipKit, App Intents and Siri, Core Spotlight, Top Shelf (TVServices),
  user notifications with a content extension, SwiftData, Observation, Swift Concurrency.

Local packages: `PiraticUI`, `PiraticKit`, `PiraticMedia`, `PiraticMetadata`, `PiraticLogging`
and `KinoPubBackend`. Third-party: [Nuke](https://github.com/kean/Nuke),
[Pulse](https://github.com/kean/Pulse), [LazyPager](https://github.com/gh123man/SwiftUI-LazyPager),
[KeychainAccess](https://github.com/kishikawakatsumi/KeychainAccess) and
[Reachability](https://github.com/ashleymills/Reachability.swift).

## Feedback

- [Report a bug](https://github.com/HipsterCat/piratic-player-app/issues/new?template=bug_report.md)
- [Suggest a feature](https://github.com/HipsterCat/piratic-player-app/issues/new?template=feature_request.md)

Contributors and coding agents: start with [AGENTS.md](AGENTS.md).

## Credits

Started as a fork of [leoru/kinopub-apple-client](https://github.com/leoru/kinopub-apple-client)
by Kirill Kunst and contributors.

Piratic does not host any video. It plays streams from services you connect with your own
accounts.
