//
//  ExternalVideo.swift
//  KinoPubBackend
//
//  A video that lives somewhere else, played in our own player: a YouTube trailer, teaser
//  or clip about a title, or the film or an episode itself from another source (soap4.me,
//  Filmix, Lampac, the viewer's Plex or Jellyfin server). The player opens a trailer's `trailerURL`, so this is a trailer with
//  the stream resolved for it, and it borrows the title's id so the info panel and window
//  title describe the right film. A trailer reports nothing; the film or an episode itself
//  (`content`) plays like kino.pub's own stream: subtitles, skip times, resume and marks.
//

import CoreModels
import Foundation

public struct ExternalVideo: PlayableItem, Sendable {
  /// What the video is: about the title, or the title itself.
  public enum Content: Hashable, Sendable {
    /// A trailer, a teaser, a clip: nothing to skip, nothing to mark, no subtitles.
    case trailer
    /// The film (`season`/`episode` nil) or one episode of the series, numbered the
    /// official way (TMDB's, which SkipDB, TheIntroDB and soap4.me share), not kino.pub's
    /// season blocks.
    case title(season: Int?, episode: Int?)
  }

  /// The title this video is about.
  public let titleID: Int
  public let titleName: String
  /// The video's own name («Official Trailer»), when it has one.
  public let name: String?
  /// What AVPlayer opens: an HLS master.
  public let streamURL: URL
  /// The same video on its source's other servers, tried in order when `streamURL` does not
  /// start.
  public let alternateURLs: [URL]
  /// Sent with every playlist and segment request — the stream was issued to this client.
  public let userAgent: String?
  /// Where the video comes from, e.g. its YouTube id — what makes two of them the same.
  public let sourceKey: String
  /// False for a progressive file (soap4.me's MP4): the player opens it as is, with no
  /// HLS master to filter.
  public let isHLS: Bool
  /// Where the provider says the viewer stopped, seconds; the stream opens there.
  public let resumeAt: TimeInterval?
  /// Set when the provider keeps the viewer's progress (soap4.me: `soap4me/{sid}/{s}/{e}/{eid}`):
  /// the player reports its position under it every ~30 s, on close and at the end.
  public let progressKey: String?
  /// The video's own page where it lives (its YouTube page, the show on soap4.me): what the
  /// player's Share hands out. Nil shares the title's page instead.
  public let pageURL: URL?

  /// Resolve a different source only if the player cannot start this one.
  public final class Fallback: Hashable, Sendable {
    public typealias Progress = @MainActor @Sendable (String) -> Void
    public let resolve: @MainActor @Sendable (@escaping Progress) async -> ExternalVideo?
    public init(_ resolve: @escaping @MainActor @Sendable (@escaping Progress) async -> ExternalVideo?) {
      self.resolve = resolve
    }
    public static func == (lhs: Fallback, rhs: Fallback) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  }
  public let fallback: Fallback?

  /// What the player lists itself for a Plex or Jellyfin server's stream; a pick opens the
  /// video again and it goes on from where it stood.
  public final class Choice: Hashable, Sendable {
    public struct Option: Hashable, Sendable, Identifiable {
      public let id: String
      public let title: String

      public init(id: String, title: String) {
        self.id = id
        self.title = title
      }
    }

    public let all: [Option]
    public let current: String?
    /// The same video with another option; nil when the source did not open it.
    public let open: @MainActor @Sendable (String) async -> ExternalVideo?

    public init(all: [Option], current: String?, open: @escaping @MainActor @Sendable (String) async -> ExternalVideo?) {
      self.all = all
      self.current = current
      self.open = open
    }

    public static func == (lhs: Choice, rhs: Choice) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  }
  /// The voices, when the stream carries only one at a time (the server repacks the file).
  public let voices: Choice?
  /// The server's files of the film or episode, when it has several.
  public let fileChoice: Choice?
  /// The original and the smaller pictures the server can make of it.
  public let qualities: Choice?

  /// A stream its server keeps open for us and wants to hear about: every ~10 s where the
  /// viewer is, and once that they left.
  public final class Session: Hashable, Sendable {
    public typealias State = PlaybackState
    /// `position` is nil when no picture was ever shown: the session is closed, the place
    /// the server keeps stays as it was.
    public typealias Report = @Sendable (_ state: State, _ position: TimeInterval?, _ duration: TimeInterval?) async -> Void

    public let report: Report
    public init(_ report: @escaping Report) { self.report = report }

    public static func == (lhs: Session, rhs: Session) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  }
  public let session: Session?

  /// The file as it lies on the viewer's server: what another player is offered when ours
  /// can't play it. The address holds the key to the server.
  public struct OriginalFile: Hashable, Sendable {
    public let url: URL
    /// «MKV, HEVC».
    public let format: String

    public init(url: URL, format: String) {
      self.url = url
      self.format = format
    }
  }
  public let originalFile: OriginalFile?

  /// The openings and credits the source itself found in this very file (a Plex or Jellyfin
  /// server), asked once it plays.
  public final class SkipMarks: Hashable, Sendable {
    public typealias Mark = SkipMark

    public let load: @Sendable () async -> [Mark]
    public init(_ load: @escaping @Sendable () async -> [Mark]) { self.load = load }

    public static func == (lhs: SkipMarks, rhs: SkipMarks) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  }
  public let skipMarks: SkipMarks?
  /// «1 сезон, 1 серия: Name» of an episode, as its card on the title page says it; `name`
  /// then only says whose file it is.
  public let episodeLine: String?
  public let content: Content
  /// kino.pub's own place for the same film or episode, when kino.pub carries it: the
  /// player keeps the resume point, Continue Watching and the watched mark there, as it
  /// does for kino.pub's stream, so the next visit and the episode card agree whatever
  /// source played it.
  public let kinoPubMark: WatchingMetadata?
  /// The title as the page had it (ids, seasons): what skip times, subtitles and the info
  /// panel are asked about, also for a title kino.pub doesn't carry.
  public let title: MediaItem?
  /// Subtitle files the source keeps apart from the stream (soap4.me's SRTs): the player
  /// decides them as it decides kino.pub's and shows them as the stream's own tracks.
  public let subtitleFiles: [Subtitle]
  /// The source's speech-recognised files: shown only where nobody has a person's.
  public let automaticSubtitles: [Subtitle]
  /// Headers every request of the stream needs (VK Видео's files answer 400 without its
  /// Referer).
  public let httpHeaders: [String: String]

  public init(titleID: Int, titleName: String, name: String?, streamURL: URL,
              userAgent: String?, sourceKey: String, isHLS: Bool = true,
              resumeAt: TimeInterval? = nil, progressKey: String? = nil, pageURL: URL? = nil,
              fallback: Fallback? = nil, content: Content = .trailer, kinoPubMark: WatchingMetadata? = nil,
              title: MediaItem? = nil, subtitleFiles: [Subtitle] = [], httpHeaders: [String: String] = [:],
              voices: Choice? = nil, files: Choice? = nil, qualities: Choice? = nil, session: Session? = nil,
              originalFile: OriginalFile? = nil, skipMarks: SkipMarks? = nil, episodeLine: String? = nil,
              alternateURLs: [URL] = [], automaticSubtitles: [Subtitle] = []) {
    self.titleID = titleID
    self.titleName = titleName
    self.name = name
    self.streamURL = streamURL
    self.alternateURLs = alternateURLs
    self.userAgent = userAgent
    self.sourceKey = sourceKey
    self.isHLS = isHLS
    self.resumeAt = resumeAt
    self.progressKey = progressKey
    self.pageURL = pageURL
    self.fallback = fallback
    self.content = content
    self.kinoPubMark = kinoPubMark.flatMap { $0.isResolved ? $0 : nil }
    self.title = title
    self.subtitleFiles = subtitleFiles
    self.automaticSubtitles = automaticSubtitles
    self.httpHeaders = httpHeaders
    self.voices = voices
    self.fileChoice = files
    self.qualities = qualities
    self.session = session
    self.originalFile = originalFile
    self.skipMarks = skipMarks
    self.episodeLine = episodeLine
  }

  /// The film or an episode itself, not a video about it.
  public var isTitle: Bool {
    if case .title = content { return true }
    return false
  }

  /// The episode in the official numbering; nil for a film or a trailer.
  public var officialEpisode: (season: Int, episode: Int)? {
    guard case let .title(season?, episode?) = content else { return nil }
    return (season, episode)
  }

  /// The same video with the stream another source resolved (`Fallback`), keeping what
  /// it is.
  public func with(content: Content, kinoPubMark: WatchingMetadata?, title: MediaItem?,
                   episodeLine: String?) -> ExternalVideo {
    ExternalVideo(titleID: titleID, titleName: titleName, name: name, streamURL: streamURL,
                  userAgent: userAgent, sourceKey: sourceKey, isHLS: isHLS, resumeAt: resumeAt,
                  progressKey: progressKey, pageURL: pageURL, fallback: fallback,
                  content: content, kinoPubMark: kinoPubMark, title: title, subtitleFiles: subtitleFiles,
                  httpHeaders: httpHeaders, voices: voices, files: fileChoice, qualities: qualities,
                  session: session, originalFile: originalFile, skipMarks: skipMarks, episodeLine: episodeLine,
                  alternateURLs: alternateURLs, automaticSubtitles: automaticSubtitles)
  }

  public var id: Int { titleID }
  public var files: [FileInfo] { [] }
  public var trailer: Trailer? { Trailer(id: 0, file: "", url: streamURL.absoluteString) }
  /// kino.pub's place for it when there is one (`kinoPubMark`), the title alone otherwise.
  public var metadata: WatchingMetadata { kinoPubMark ?? WatchingMetadata(id: titleID) }
  public var subtitles: [Subtitle] { subtitleFiles }

  /// «Film — Official Trailer», «Series — 1 сезон, 1 серия: Name · Source», or the title alone.
  public var displayTitle: String {
    let film = titleName.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = [episodeLine, self.name]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: " · ")
    guard !name.isEmpty else { return film }
    return film.isEmpty ? name : "\(film) — \(name)"
  }
}
