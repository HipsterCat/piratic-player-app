//
//  APIHostPool.swift
//  KinoPubBackend
//
//  kino.pub answers the same API on several hosts. One of them returning 502 for minutes
//  (seen 2026-11-22: `GET /v1/user` 502 from api.service-kp.com, while other methods
//  still answered) must not leave the app without a backend when another host is fine.
//
//  The order and the "move on, remember the host that worked" rule follow kinopub-tizen
//  (MIT), js/api.js L9-L50 at d39a0b6:
//  https://github.com/k4be1/kinopub-tizen/blob/d39a0b625771ba52b2592867077b8e19ac8b61c7/js/api.js#L9-L50
//  It walks `HOSTS` on a transport error and stores `hostIdx`. Two differences here:
//  - a gateway answer (502/503/504) also moves on: that is the host's front saying it
//    cannot reach its own backend, which a mirror may well reach. Only for requests that
//    are safe to send twice (`Endpoint.isRepeatable`): a write that got a 5xx may already
//    have been applied, and several kino.pub writes are toggles (some even on GET).
//  - a timeout or a dropped connection moves on only for those requests, for the same
//    reason.
//

import Foundation
import PiraticLogging
import Synchronization

/// The kino.pub API hosts, in the order they are tried, and the one in use now.
///
/// Sticky: the host that last answered stays first for every later request and across
/// launches, until it fails or the main one answers again (`primaryToCheck`). Thread safe;
/// one per app.
public final class APIHostPool: Sendable {

  /// One host. `url` carries the prefix the paths go under (`kino.watch/api`).
  public struct Host: Hashable, Sendable, Identifiable {
    public let url: URL
    public var id: String { url.absoluteString }
    /// `api.service-kp.com`, `kino.watch/api` — for diagnostics.
    public var label: String {
      let host = url.host ?? url.absoluteString
      let path = url.path
      return path.isEmpty || path == "/" ? host : host + path
    }
    fileprivate var isReadOnly: Bool { APIHostPool.readOnlyMirrorURLs.contains(url) }
    public init(_ url: URL) { self.url = url }
  }

  /// What happened on a host most recently, for Settings › Diagnostics.
  public struct Outcome: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
      case answered(status: Int)
      case failed(reason: String)
    }
    public let kind: Kind
    public let date: Date
  }

  /// Everything Diagnostics shows, read at once.
  public struct Snapshot: Sendable, Equatable {
    public let hosts: [Host]
    /// The viewer's own mirror, when one is set; it is in `hosts` too, first.
    public let personal: Host?
    public let currentIndex: Int
    public let outcomes: [String: Outcome]
    /// The last time the pool moved to another host, and why.
    public let lastSwitch: (date: Date, from: String, to: String, reason: String)?

    public static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
      lhs.hosts == rhs.hosts && lhs.personal == rhs.personal && lhs.currentIndex == rhs.currentIndex && lhs.outcomes == rhs.outcomes
        && lhs.lastSwitch?.date == rhs.lastSwitch?.date
    }
  }

  /// kino.pub's own API host first (it is the one `BaseURL` names and the one sign-in has
  /// always used), then the two mirrors kinopub-tizen falls back to. `api.srvkp.com` is
  /// also the host the PWA branch (`/api2/v1.1`, `ItemCollectionsRequest`) lives on;
  /// `kino.watch/api` is the website's own path to the API. Of the read-only
  /// mirrors the first two were verified with authenticated v1 reads; `api.teleos.club`
  /// resolves to the same three addresses as `api.service-kp.com` (2027-01-01).
  public static let defaultHostURLs: [URL] = [
    URL(string: "https://api.service-kp.com")!,
    URL(string: "https://api.srvkp.com")!,
    URL(string: "https://kino.watch/api")!
  ] + readOnlyMirrorURLs

  private static let readOnlyMirrorURLs: [URL] = [
    URL(string: "https://api.boramoraboom.ru")!,
    URL(string: "https://api.alador.space")!,
    URL(string: "https://api.teleos.club")!
  ]

  /// Posted on the main queue whenever the current host or an outcome changes.
  public static let didChangeNotification = Notification.Name("KinoPubAPIHostPoolDidChange")

  public var hosts: [Host] { state.withLock { $0.hosts } }

  /// The mirror Кинопаб gave this viewer (`PersonalMirror` checks it before it gets here).
  public var personal: Host? { state.withLock { $0.personal } }

  private let suite: DefaultsSuite
  private let storageKey: String

  private struct State {
    var hosts: [Host]
    var personal: Host?
    var index: Int
    /// Requests that wait for an answer, whichever host they are at.
    var waiting = 0
    /// Since when kino.pub has been asked with no answer from any host.
    var silentSince: Date?
    var failedInSilence = false
    var hasAnswered = false
    var outcomes: [String: Outcome] = [:]
    var lastSwitch: (date: Date, from: String, to: String, reason: String)?
    var primaryCheckedAt: Date?
  }

  private let state: Mutex<State>

  /// - Parameters:
  ///   - primary: the configured `BaseURL`. Put first when it is not in `urls` already.
  ///   - urls: the hosts, in order.
  public init(primary: URL? = nil,
              urls: [URL] = APIHostPool.defaultHostURLs,
              defaults suite: DefaultsSuite = .standard,
              storageKey: String = "KinoPubAPIHost") {
    var ordered = urls.map(Self.normalized)
    if let primary {
      let primary = Self.normalized(primary)
      ordered.removeAll { $0 == primary }
      ordered.insert(primary, at: 0)
    }
    self.suite = suite
    let defaults = suite.defaults
    self.storageKey = storageKey
    // Stored by URL, not index: a reordered list must not land on a different host.
    let stored = defaults.string(forKey: storageKey)
    var hosts = ordered.map(Host.init)
    var personal: Host?
    if let own = defaults.string(forKey: storageKey + ".personal").flatMap(URL.init(string:)).map(Host.init),
       !hosts.contains(own) {
      personal = own
      hosts.insert(own, at: 0)
      LogRedaction.hide(host: own.url.host)
    }
    var state = State(hosts: hosts, personal: personal, index: hosts.firstIndex { $0.id == stored } ?? 0)
    if let saved = defaults.dictionary(forKey: storageKey + ".lastSwitch"),
       let date = saved["date"] as? Date, let from = saved["from"] as? String,
       let to = saved["to"] as? String, let reason = saved["reason"] as? String {
      state.lastSwitch = (date, from, to, reason)
    }
    self.state = Mutex(state)
  }

  /// The host requests go to now.
  public var current: Host {
    state.withLock { $0.hosts[$0.index] }
  }

  /// The hosts in the order one request tries them: the current one, then the rest in
  /// list order.
  public var attemptOrder: [Host] {
    let (hosts, index, outcomes) = state.withLock { ($0.hosts, $0.index, $0.outcomes) }
    let order = Array(hosts[index...]) + Array(hosts[..<index])
    // A host that just failed goes to the back for a while: every request used to wait
    // out the same dead mirror before reaching one that answers (Sasha, 2026-11-30).
    let now = Date()
    func recentlyFailed(_ host: Host) -> Bool {
      guard let outcome = outcomes[host.id], case .failed = outcome.kind else { return false }
      return now.timeIntervalSince(outcome.date) < Self.failureCooldown
    }
    return order.filter { !recentlyFailed($0) } + order.filter(recentlyFailed)
  }

  /// How long a failed host waits behind the others.
  static let failureCooldown: TimeInterval = 5 * 60

  /// A try that has another host behind it gives up sooner than URLSession's 60 s.
  static let fallbackAttemptTimeout: TimeInterval = 10

  /// A token request cannot be sent twice, so it waits on one host alone. On a dead one it
  /// held the session for URLSession's 60 s (a tester's Apple TV, 2026-12-26).
  static let tokenTimeout: TimeInterval = 20

  static func timeout(for endpoint: Endpoint, isLast: Bool) -> TimeInterval? {
    if endpoint.path.hasSuffix("/oauth2/token") { return tokenTimeout }
    return !isLast && endpoint.isRepeatable ? fallbackAttemptTimeout : nil
  }

  func attemptOrder(for endpoint: Endpoint) -> [Host] {
    let order = attemptOrder
    return Self.permitsReadOnlyMirrors(endpoint) ? order : order.filter { !$0.isReadOnly }
  }

  private static func permitsReadOnlyMirrors(_ endpoint: Endpoint) -> Bool {
    endpoint.isReadOnly && endpoint.path.hasPrefix("/v1/")
  }

  public func snapshot() -> Snapshot {
    state.withLock {
      Snapshot(hosts: $0.hosts, personal: $0.personal, currentIndex: $0.index, outcomes: $0.outcomes, lastSwitch: $0.lastSwitch)
    }
  }

  // MARK: - Silence

  /// Posted on the main queue when kino.pub is asked with no answer yet (`silentSince` set)
  /// and when any host answers it (`silentSince` nil again).
  public static let silenceDidChangeNotification = Notification.Name("KinoPubAPIHostPoolSilenceDidChange")

  /// Since when kino.pub has been asked and no host has answered; nil while it answers or
  /// nothing is asked. A refusal (401) is an answer, a gateway's 502 is not.
  public var silentSince: Date? { state.withLock { $0.silentSince } }

  /// Whether any host has answered since launch.
  public var hasAnswered: Bool { state.withLock { $0.hasAnswered } }

  func requestStarted(now: Date = Date()) {
    changeSilence { state in
      state.waiting += 1
      if state.silentSince == nil { state.silentSince = now }
    }
  }

  /// How long a silence has to last to count, whether or not its requests were let finish.
  public static let silenceThatCounts: TimeInterval = 6

  /// The request is over, answered or not. One dropped by the app says nothing of kino.pub:
  /// with no other out and none failed, there is no silence to speak of. Unless it had
  /// waited long already: a page that gives up on kino.pub drops its requests, and that
  /// must not read as kino.pub being back.
  func requestEnded(cancelled: Bool, now: Date = Date()) {
    changeSilence { state in
      state.waiting = max(0, state.waiting - 1)
      if cancelled, state.waiting == 0, !state.failedInSilence, let since = state.silentSince,
         now.timeIntervalSince(since) < Self.silenceThatCounts {
        state.silentSince = nil
      }
    }
  }

  private func changeSilence(_ change: (inout State) -> Void) {
    let changed = state.withLock { state in
      let was = state.silentSince
      change(&state)
      return (was == nil) != (state.silentSince == nil)
    }
    if changed { postSilenceChange() }
  }

  private func postSilenceChange() {
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.silenceDidChangeNotification, object: self)
    }
  }

  /// Record the answer and keep the preferred read mirror across account writes.
  public func recordAnswer(from host: Host, status: Int, for endpoint: Endpoint? = nil) {
    let preservesReadMirror = endpoint.map { !Self.permitsReadOnlyMirrors($0) } ?? false
    update(host: host, outcome: .answered(status: status), makeCurrent: true, reason: nil,
           preservesReadMirror: preservesReadMirror)
    changeSilence { state in
      state.silentSince = nil
      state.failedInSilence = false
      state.hasAnswered = true
    }
  }

  /// A host failed in a way that moved the request on.
  public func recordFailure(of host: Host, reason: String) {
    update(host: host, outcome: .failed(reason: reason), makeCurrent: false, reason: reason)
    state.withLock { $0.failedInSilence = true }
  }

  /// Settings: start from this host from now on.
  public func select(_ host: Host) {
    update(host: host, outcome: nil, makeCurrent: true, reason: Self.chosenByHand)
  }

  private static let chosenByHand = "chosen by hand"

  // MARK: - Back to the main host

  /// A mirror is a stand-in, not a new home: links are asked at the current host, and the
  /// stream's master playlist comes from that same host. One bad minute of the main one
  /// left Sasha's Mac on a mirror for good, and every video waited for it (2027-01-01).
  static let primaryCheckInterval: TimeInterval = 10 * 60
  /// It has to answer quickly to be worth going back to.
  static let primaryCheckTimeout: TimeInterval = 4

  /// The main host when it is time to see whether it answers again; taking it counts as the
  /// check, so only one runs. Nil on the main host, or on one the viewer chose.
  func primaryToCheck(now: Date = Date()) -> Host? {
    state.withLock { state in
      guard state.index != 0, let lastSwitch = state.lastSwitch, lastSwitch.reason != Self.chosenByHand else { return nil }
      let since = max(lastSwitch.date, state.primaryCheckedAt ?? .distantPast)
      guard now.timeIntervalSince(since) >= Self.primaryCheckInterval else { return nil }
      state.primaryCheckedAt = now
      return hosts[0]
    }
  }

  /// The main host answered the check.
  func returnToPrimary() {
    update(host: hosts[0], outcome: .answered(status: 401), makeCurrent: true, reason: "answers again")
  }

  /// Sets the viewer's own mirror, first in the list and in use from now on, or removes it
  /// (nil). One already in the list is only selected: it is no secret and needs no row.
  public func setPersonal(_ url: URL?) {
    let new = url.map { Host(Self.normalized($0)) }
    let defaults = suite.defaults
    let inUse: Host = state.withLock { state in
      let current = state.hosts[state.index]
      if let old = state.personal, old != new {
        state.hosts.removeAll { $0 == old }
        state.outcomes[old.id] = nil
        // The line about the last switch would go on naming the mirror that was removed.
        if let last = state.lastSwitch, last.from == old.label || last.to == old.label { state.lastSwitch = nil }
        state.personal = nil
      }
      if let new, !state.hosts.contains(new) {
        state.hosts.insert(new, at: 0)
        state.personal = new
      }
      state.index = state.hosts.firstIndex(of: new ?? current) ?? 0
      defaults.set(state.personal?.id, forKey: storageKey + ".personal")
      defaults.set(state.hosts[state.index].id, forKey: storageKey)
      if state.lastSwitch == nil { defaults.removeObject(forKey: storageKey + ".lastSwitch") }
      return state.hosts[state.index]
    }
    if personal == inUse { LogRedaction.hide(host: inUse.url.host) }
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
  }

  private func update(host: Host, outcome: Outcome.Kind?, makeCurrent: Bool, reason: String?,
                      preservesReadMirror: Bool = false) {
    let changed: Bool = state.withLock { state in
      guard let hostIndex = state.hosts.firstIndex(of: host) else { return false }
      var changed = false
      if let outcome {
        state.outcomes[host.id] = Outcome(kind: outcome, date: Date())
        changed = true
      }
      if makeCurrent, hostIndex != state.index,
         !(preservesReadMirror && state.hosts[state.index].isReadOnly) {
        state.lastSwitch = (Date(), state.hosts[state.index].label, host.label, reason ?? lastFailureReason(in: state, excluding: host) ?? "answered")
        state.index = hostIndex
        let defaults = suite.defaults
        defaults.set(host.id, forKey: storageKey)
        // Kept across launches with the host itself: "why am I on a mirror?" is asked
        // after the relaunch, not before.
        if let lastSwitch = state.lastSwitch {
          defaults.set(["date": lastSwitch.date, "from": lastSwitch.from,
                        "to": lastSwitch.to, "reason": lastSwitch.reason],
                       forKey: storageKey + ".lastSwitch")
        }
        changed = true
      }
      return changed
    }
    if changed {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
      }
    }
  }

  /// Why the host before this one was left.
  private func lastFailureReason(in state: State, excluding host: Host) -> String? {
    let current = state.hosts[state.index]
    guard current != host, case .failed(let reason)? = state.outcomes[current.id]?.kind else { return nil }
    return reason
  }

  private static func normalized(_ url: URL) -> URL {
    var string = url.absoluteString
    while string.hasSuffix("/") { string.removeLast() }
    return URL(string: string) ?? url
  }
}

// MARK: - When to move on

extension APIHostPool {

  /// Whether a transport error should move the request to the next host.
  ///
  /// Failures before the request left (no DNS, no connection, TLS refused) are safe for
  /// any request. A timeout or a dropped connection may have reached the server, so only
  /// requests that are safe to send twice (`Endpoint.isRepeatable`) move on. Offline and cancelled never do: no other host will do better.
  static func shouldMoveOn(after error: Error, repeatable: Bool) -> Bool {
    guard let urlError = error as? URLError else { return false }
    switch urlError.code {
    case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
         .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
         .appTransportSecurityRequiresSecureConnection:
      return true
    case .timedOut, .networkConnectionLost, .badServerResponse, .cannotParseResponse,
         .zeroByteResource:
      return repeatable
    default:
      return false
    }
  }

  /// A gateway status (502/503/504): the host's front could not reach its own backend,
  /// which another host may well reach. Moves a repeatable request on.
  static func isGatewayFailure(_ status: Int) -> Bool {
    [502, 503, 504].contains(status)
  }

  /// The host answered with a web page, not the API: nginx's or Cloudflare's own HTML (a
  /// 404 or even a 200 «site unavailable»), or any other body that is not JSON. kino.pub's
  /// API only ever speaks JSON, so this is the host's front talking, like a 502 —
  /// another mirror may well answer (kino-pub-modern 9a950d4, after 2026-12-06).
  /// An empty body is not counted: it carries no page and some calls answer with nothing.
  static func isHostPage(_ response: URLResponse, data: Data) -> Bool {
    // 401 keeps its own path: token recovery, whatever the body looks like. The body,
    // not Content-Type, decides: a JSON answer mislabelled text/html is still an answer.
    guard (response as? HTTPURLResponse)?.statusCode != 401 else { return false }
    return isHostPageBody(data)
  }

  /// A non-empty body whose first non-blank byte cannot start any JSON value. Bare JSON
  /// scalars stay answers: clear-history acknowledges with a literal `null`.
  static func isHostPageBody(_ data: Data?) -> Bool {
    guard let first = data?.first(where: { ![0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF].contains($0) }) else {
      return false
    }
    return !jsonStartBytes.contains(first)
  }

  private static let jsonStartBytes = Set("{[\"-0123456789tfn".utf8)

  /// A short, unlocalized reason for Diagnostics.
  static func reason(for error: Error) -> String {
    guard let urlError = error as? URLError else { return String(describing: type(of: error)) }
    switch urlError.code {
    case .cannotFindHost, .dnsLookupFailed: return "host not found"
    case .cannotConnectToHost: return "cannot connect"
    case .timedOut: return "timed out"
    case .networkConnectionLost: return "connection lost"
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
      return "TLS failed"
    case .badServerResponse, .cannotParseResponse, .zeroByteResource: return "bad response"
    default: return "URLError \(urlError.code.rawValue)"
    }
  }
}
