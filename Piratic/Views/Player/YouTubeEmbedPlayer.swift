//
//  YouTubeEmbedPlayer.swift
//  Piratic
//
//  A YouTube video played without leaving the app where our own player has no stream for
//  it: YouTube's embedded player (IFrame Player API) in a `WKWebView`, on iPhone, iPad and
//  the Mac (Sasha, 2026-12-30: «как работают телеграм превью ютуб роликов? можем так же»).
//  Apple TV has no WebKit and keeps opening the YouTube app.
//
//  YouTube's rules for an embedded player (Required Minimum Functionality, read 2026-12-30):
//  nothing is drawn over the player and its controls stay YouTube's own, so there is no
//  chrome of ours here; the app names itself in the `Referer` (`https://<bundle id>`), which
//  the page's base address gives; playback starts only on a visible player.
//  docs/engineering/youtube-playback.md.
//

#if !os(tvOS)
import Foundation
import OSLog
import PiraticLogging
import PiraticMetadata
import WebKit
#if canImport(UIKit)
import AVFoundation
import UIKit
#else
import AppKit
#endif

enum YouTubeEmbedPlayer {
  /// A YouTube video our player could not open (no stream resolved, or the in-app player is
  /// off): the embedded player, or YouTube itself for a video its uploader keeps there.
  /// `muted` is for checks on a machine someone is working at.
  @MainActor static func open(_ video: TrailerRef, titleName: String, muted: Bool = false) {
    Task { @MainActor in
      guard var page = YouTubeEmbedPage(video: video), await playsEmbedded(video.key) else {
        return leave(for: video)
      }
      // `-PIRATICMuted YES`: every player of a test copy is silent (`PlayerManager`).
      page.muted = muted || UserDefaults.standard.bool(forKey: "PIRATICMuted")
      present(page, title: video.name ?? titleName, video: video)
    }
  }

  /// YouTube itself: its app where the system hands the link to it, the browser otherwise.
  @MainActor static func leave(for video: TrailerRef) {
    guard let url = video.webURL else { return }
#if canImport(UIKit)
    UIApplication.shared.open(url)
#else
    NSWorkspace.shared.open(url)
#endif
  }

  /// What the worker already said about the video; a video it has no word on is tried, and
  /// the player's own error sends it to YouTube.
  private static func playsEmbedded(_ key: String) async -> Bool {
    guard case .video(let facts)? = await YouTubeVideoFactsStore.shared.known(key) else { return true }
    return facts.playsEmbedded
  }

#if canImport(UIKit)
  @MainActor private static func present(_ page: YouTubeEmbedPage, title: String, video: TrailerRef) {
    guard let top = UIApplication.shared.topPresentedController else { return leave(for: video) }
    let player = YouTubeEmbedViewController(page: page, video: video)
    player.title = title
    let navigation = UINavigationController(rootViewController: player)
    navigation.overrideUserInterfaceStyle = .dark
    if top.traitCollection.horizontalSizeClass == .regular {
      navigation.modalPresentationStyle = .formSheet
      navigation.preferredContentSize = YouTubeEmbedPage.sheetSize
    } else {
      navigation.modalPresentationStyle = .fullScreen
    }
    top.present(navigation, animated: true)
  }
#else
  /// One window: a second video takes it over.
  @MainActor private static var window: YouTubeEmbedWindowController?

  @MainActor private static func present(_ page: YouTubeEmbedPage, title: String, video: TrailerRef) {
    window?.close()
    let controller = YouTubeEmbedWindowController(page: page, title: title, video: video)
    controller.onClose = { [weak controller] in
      if window === controller { window = nil }
    }
    window = controller
    controller.showWindow(nil)
  }
#endif
}

/// The page the web view loads: YouTube's player filling it, and what it reports back.
struct YouTubeEmbedPage {
  /// What the player says to the app.
  enum Event: Equatable {
    case ready
    case ended
    /// The player cannot show the video (the IFrame API's `onError` code), or YouTube's
    /// script did not load at all (nil).
    case failed(code: Int?)

    init?(message: Any) {
      guard let body = message as? [String: Any], let name = body["event"] as? String else { return nil }
      switch name {
      case "ready": self = .ready
      case "ended": self = .ended
      case "error": self = .failed(code: body["code"] as? Int)
      case "unreachable": self = .failed(code: nil)
      default: return nil
      }
    }
  }

  static let handlerName = "player"
  static let sheetSize = CGSize(width: 960, height: 540)

  let videoID: String
  let origin: URL
  let language: String
  /// Silent from the first frame: the player starts only once it has been muted.
  var muted = false

  init?(video: TrailerRef, bundleID: String? = Bundle.main.bundleIdentifier,
        language: String = Locale.current.language.languageCode?.identifier ?? "en") {
    self.init(videoID: video.isYouTube ? video.key : "", bundleID: bundleID, language: language)
  }

  /// Nil for anything that is not a plain YouTube id: the id goes into the page as text.
  init?(videoID: String, bundleID: String?, language: String) {
    guard videoID.range(of: "^[A-Za-z0-9_-]{6,20}$", options: .regularExpression) != nil,
          let bundleID, let origin = URL(string: "https://\(bundleID.lowercased())") else { return nil }
    self.videoID = videoID
    self.origin = origin
    self.language = language.range(of: "^[A-Za-z-]{2,10}$", options: .regularExpression) != nil ? language : "en"
  }

  /// The IFrame Player API's own page shape (developers.google.com/youtube/iframe_api_reference).
  var html: String {
    """
    <!DOCTYPE html>
    <html>
    <head>
    <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
    <meta name="referrer" content="strict-origin-when-cross-origin">
    <style>
    html, body { margin: 0; height: 100%; background: #000; overflow: hidden; }
    #player { position: absolute; top: 0; left: 0; width: 100%; height: 100%; border: 0; }
    </style>
    </head>
    <body>
    <div id="player"></div>
    <script>
    function tell(message) { window.webkit.messageHandlers.\(Self.handlerName).postMessage(message); }
    function onYouTubeIframeAPIReady() {
      new YT.Player('player', {
        width: '100%', height: '100%', videoId: '\(videoID)',
        playerVars: { playsinline: 1, autoplay: \(muted ? 0 : 1), mute: \(muted ? 1 : 0), rel: 0, origin: '\(origin.absoluteString)', hl: '\(language)' },
        events: {
          onReady: function (event) { tell({ event: 'ready' }); \(muted ? "event.target.mute(); " : "")event.target.playVideo(); },
          onError: function (event) { tell({ event: 'error', code: event.data }); },
          onStateChange: function (event) { if (event.data === 0) tell({ event: 'ended' }); }
        }
      });
    }
    </script>
    <script src="https://www.youtube.com/iframe_api" onerror="tell({ event: 'unreachable' })"></script>
    </body>
    </html>
    """
  }

  /// A web view set up for the player: plays in place and at once, full screen by the
  /// player's own button.
  @MainActor func makeWebView(handler: WKScriptMessageHandler & WKNavigationDelegate & WKUIDelegate) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.mediaTypesRequiringUserActionForPlayback = []
    configuration.preferences.isElementFullscreenEnabled = true
#if canImport(UIKit)
    configuration.allowsInlineMediaPlayback = true
    configuration.allowsPictureInPictureMediaPlayback = true
#endif
    configuration.allowsAirPlayForMediaPlayback = true
    configuration.userContentController.add(WeakScriptHandler(handler), name: Self.handlerName)
    let webView = WKWebView(frame: CGRect(origin: .zero, size: Self.sheetSize), configuration: configuration)
    webView.navigationDelegate = handler
    webView.uiDelegate = handler
    webView.underPageBackgroundColor = .black
#if canImport(UIKit)
    webView.isOpaque = false
    webView.backgroundColor = .black
    webView.scrollView.backgroundColor = .black
    webView.scrollView.isScrollEnabled = false
    webView.scrollView.contentInsetAdjustmentBehavior = .never
#endif
    webView.loadHTMLString(html, baseURL: origin)
    return webView
  }

  /// A link pressed inside the player (YouTube's logo, the video's name) opens outside;
  /// only our own page and the frames inside it load here.
  @MainActor func stays(_ action: WKNavigationAction) -> Bool {
    // No frame: a new window. A frame inside the page is the player's own business.
    guard let frame = action.targetFrame else { return false }
    guard frame.isMainFrame else { return true }
    return action.request.url?.host == origin.host || action.request.url?.scheme == "about"
  }

  @MainActor static func stop(_ webView: WKWebView) {
    webView.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.loadHTMLString("", baseURL: nil)
  }
}

/// `WKUserContentController` keeps its handler alive; the handler owns the web view.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(_ target: WKScriptMessageHandler) { self.target = target }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    target?.userContentController(controller, didReceive: message)
  }
}

#if canImport(UIKit)
/// The player on iPhone and iPad: the web view under a navigation bar with Close and
/// «Открыть в YouTube», nothing over the player itself.
final class YouTubeEmbedViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
  private let page: YouTubeEmbedPage
  private let video: TrailerRef
  private var webView: WKWebView?
  /// Turns while YouTube's player comes up, which takes long on a slow line to YouTube;
  /// gone with the player's `onReady`, so nothing of ours stands over the player.
  private let spinner = UIActivityIndicatorView(style: .large)

  init(page: YouTubeEmbedPage, video: TrailerRef) {
    self.page = page
    self.video = video
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.finish()
    })
    let leave = UIBarButtonItem(image: UIImage(systemName: "arrow.up.forward"), primaryAction: UIAction { [weak self] _ in
      self?.leaveForYouTube()
    })
    leave.accessibilityLabel = String(localized: "Open in YouTube")
    navigationItem.rightBarButtonItem = leave

    // The web process plays through the app's session: without `.playback` the Ring/Silent
    // switch mutes the trailer (`PlaybackAudioSession`).
    PlaybackAudioSession.activate()
    let webView = page.makeWebView(handler: self)
    webView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(webView)
    // The player is the video's own shape, as large as the page lets it be: over the whole
    // of a tall page YouTube spread its controls from top to bottom around a small picture.
    let safe = view.safeAreaLayoutGuide
    let fillWidth = webView.widthAnchor.constraint(equalTo: safe.widthAnchor)
    let fillHeight = webView.heightAnchor.constraint(equalTo: safe.heightAnchor)
    fillWidth.priority = .defaultHigh
    fillHeight.priority = .defaultHigh
    NSLayoutConstraint.activate([
      webView.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      webView.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
      webView.widthAnchor.constraint(equalTo: webView.heightAnchor, multiplier: 16.0 / 9.0),
      webView.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor),
      webView.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor),
      fillWidth, fillHeight
    ])
    self.webView = webView

    spinner.color = .white
    spinner.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: safe.centerYAnchor)
    ])
    spinner.startAnimating()
  }

  /// Stops the player for good, once: a page left running kept reporting after the app had
  /// gone to YouTube.
  private func stop() {
    guard let webView else { return }
    self.webView = nil
    YouTubeEmbedPage.stop(webView)
    PlaybackAudioSession.deactivate()
  }

  private func finish(then: (() -> Void)? = nil) {
    stop()
    dismiss(animated: true, completion: then)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // Not while the player's own full screen covers us.
    guard isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
    stop()
  }

  private func leaveForYouTube() {
    let video = video
    finish { YouTubeEmbedPlayer.leave(for: video) }
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    switch YouTubeEmbedPage.Event(message: message.body) {
    case .failed(let code)?:
      Logger.app.notice("YouTube embed: \(self.video.key, privacy: .public) failed, code \(code ?? -1); opening YouTube")
      leaveForYouTube()
    case .ended?:
      finish()
    case .ready?:
      spinner.stopAnimating()
      spinner.removeFromSuperview()
    case nil:
      break
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    if page.stays(action) { return .allow }
    if action.navigationType == .linkActivated, let url = action.request.url { await UIApplication.shared.open(url) }
    return .cancel
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url { UIApplication.shared.open(url) }
    return nil
  }
}
#else
/// The player on the Mac: a window of its own, 16:9, holding nothing but the web view.
final class YouTubeEmbedWindowController: NSWindowController, NSWindowDelegate, WKScriptMessageHandler,
                                          WKNavigationDelegate, WKUIDelegate {
  private let page: YouTubeEmbedPage
  private let video: TrailerRef
  private var webView: WKWebView?
  /// Turns until the player's `onReady`; see the iPhone's.
  private let spinner = NSProgressIndicator()
  var onClose: (() -> Void)?

  init(page: YouTubeEmbedPage, title: String, video: TrailerRef) {
    self.page = page
    self.video = video
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: YouTubeEmbedPage.sheetSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: true)
    window.title = title
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = .black
    window.contentAspectRatio = YouTubeEmbedPage.sheetSize
    window.contentMinSize = CGSize(width: 480, height: 270)
    window.center()
    super.init(window: window)
    window.delegate = self
    let webView = page.makeWebView(handler: self)
    webView.autoresizingMask = [.width, .height]
    window.contentView = webView
    self.webView = webView

    spinner.style = .spinning
    spinner.controlSize = .regular
    spinner.appearance = NSAppearance(named: .darkAqua)
    spinner.translatesAutoresizingMaskIntoConstraints = false
    webView.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: webView.centerYAnchor)
    ])
    spinner.startAnimation(nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func windowWillClose(_ notification: Notification) {
    if let webView { YouTubeEmbedPage.stop(webView) }
    webView = nil
    onClose?()
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    switch YouTubeEmbedPage.Event(message: message.body) {
    case .failed(let code)?:
      Logger.app.notice("YouTube embed: \(self.video.key, privacy: .public) failed, code \(code ?? -1); opening YouTube")
      let video = video
      close()
      YouTubeEmbedPlayer.leave(for: video)
    case .ended?:
      close()
    case .ready?:
      spinner.stopAnimation(nil)
      spinner.removeFromSuperview()
    case nil:
      break
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    if page.stays(action) { return .allow }
    if action.navigationType == .linkActivated, let url = action.request.url { NSWorkspace.shared.open(url) }
    return .cancel
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = action.request.url { NSWorkspace.shared.open(url) }
    return nil
  }
}
#endif
#endif
