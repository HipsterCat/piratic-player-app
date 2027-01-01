//
//  EncryptedDNS.swift
//  PiraticLogging
//
//  A network's DNS may not answer, or answer for a server with an address of its own; TMDB's
//  own DNS answers Russia with 127.0.0.1. This asks the same over an encrypted channel, and
//  when the network's answer turns out to be wrong, moves the whole app to the encrypted one
//  until the network changes. Any request may bring it here (`URLSession.resolvedData`).
//
//  Never on without that proof. `requireEncryptedNameResolution` has no way back of its
//  own: with its server blocked no name resolves at all, and since August 2026 Russian
//  providers block Cloudflare's and Google's (https://www.comss.ru/page.php?id=21721). It is
//  also process-wide, so names only the home router knows (`nas.lan`) stop resolving while it
//  is on. Addresses, `.local` and plex.direct keep working.
//
//  It does nothing against a block by address or by the name inside TLS.
//

import Foundation
import OSLog
import Synchronization
#if canImport(Network)
import Network
#endif

public actor EncryptedDNS {

  /// A DNS-over-HTTPS server.
  public struct Resolver: Sendable, Equatable, Identifiable {
    public let id: String
    /// By address, not name: asking needs no DNS and shows no name to block.
    let url: URL
    /// Head start the others get, unless they are through sooner.
    var delay: Duration = .zero

    static let all = [
      Resolver(id: "Cloudflare", url: URL(string: "https://1.1.1.1/dns-query")!),
      Resolver(id: "Google", url: URL(string: "https://8.8.8.8/dns-query")!),
      Resolver(id: "Quad9", url: URL(string: "https://9.9.9.9/dns-query")!),
      Resolver(id: "AdGuard", url: URL(string: "https://94.140.14.14/dns-query")!),
      // Our worker passes the question on (`dns.js`), for networks that block the four above.
      // A hop more for every name, so on a merely slow network it must not win by chance.
      Resolver(id: "Piratic", url: URL(string: "https://api.piratic.app/dns-query")!, delay: .seconds(3)),
    ]
  }

  /// What the actor does to the outside, replaced in tests.
  struct Outside: Sendable {
    /// The network's own DNS. Empty: no such name.
    var system: @Sendable (String) async -> Set<String>
    /// One encrypted question. Nil: the server did not answer.
    var ask: @Sendable (Resolver, String) async -> Set<String>?
    /// Whether `host` shows its own certificate at this address.
    var reaches: @Sendable (_ host: String, _ address: String) async -> Bool
    /// Where the server itself is, found while the system still resolves names.
    var addresses: @Sendable (Resolver) async -> Set<String>
    /// Moves the app's name resolution; nil gives it back to the system.
    var apply: @Sendable (Resolver?, _ addresses: Set<String>) -> Void
  }

  public static let shared = EncryptedDNS(outside: .live, defaults: .standard, isStarted: false)

  /// Posted on the main queue when the app moves to an encrypted DNS or back.
  public static let didChangeNotification = Notification.Name("PiraticEncryptedDNSDidChange")

  public static let storageKey = "network.encryptedDNS"
  private static let keptKey = "network.encryptedDNS.kept"

  /// The switch in Settings › Network. On unless switched off.
  public static func isOn(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: storageKey) as? Bool ?? true
  }

  /// The server in use now, nil while the network's own DNS is.
  public nonisolated var active: Resolver? { current.withLock { $0 } }

  private nonisolated let current = Mutex<Resolver?>(nil)
  private let outside: Outside
  private nonisolated(unsafe) let defaults: UserDefaults
  private let resolvers: [Resolver]
  /// `shared` does nothing until `start()`: package tests run requests that fail on purpose.
  private nonisolated let isStarted: Mutex<Bool>

  /// When name resolution last moved: a request begun before that failed under the other DNS.
  private var changed: Date?
  private var checks: [String: Task<Bool, Never>] = [:]
  private var checked: [String: Date] = [:]
  private var network: String?
  private var hasLeft = false
  /// The host whose name proved the network wrong.
  private var caughtOn: String?
  /// Grows with every network and with the switch: a check begun before that says nothing.
  private var era = 0
  /// Grows with every move: an answer about the DNS in use before it says nothing of this one.
  private var moves = 0

  /// How long the outcome of a check holds for a host that is still failing.
  static let checkInterval: TimeInterval = 60

  init(outside: Outside, defaults: UserDefaults, resolvers: [Resolver] = Resolver.all,
       isStarted: Bool = true) {
    self.isStarted = Mutex(isStarted)
    self.outside = outside
    self.defaults = defaults
    self.resolvers = resolvers
  }

  // MARK: - A request failed

  /// Whether a failure can come from a wrong address: none, one nobody answers at, or
  /// somebody else's certificate.
  public static func mayBeDNS(_ error: Error) -> Bool {
    guard let code = (error as? URLError)?.code else { return false }
    return [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .timedOut, .networkConnectionLost,
            .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot].contains(code)
  }

  /// A request to `host`, sent at `start`, failed. True: names resolve differently since
  /// then, so the same request is worth sending again.
  public func helps(host: String?, error: Error, since start: Date) async -> Bool {
    guard isStarted.withLock({ $0 }), let host = host?.lowercased(), Self.mayBeDNS(error), Self.isPublicName(host),
          Self.isOn(in: defaults) else { return false }
    if let changed, changed > start { return true }
    if checks[host] == nil, let last = checked[host],
       Date().timeIntervalSince(last) < Self.checkInterval { return false }
    return await look(into: host)
  }

  private func look(into host: String) async -> Bool {
    if let check = checks[host] { return await check.value }
    let era = era
    let check = Task { await self.check(host) }
    checks[host] = check
    let helped = await check.value
    if era == self.era {
      checks[host] = nil
      checked[host] = Date()
    }
    return helped
  }

  private func check(_ host: String) async -> Bool {
    let era = era
    var moved = false
    if let active {
      let moves = moves
      let answer = await outside.ask(active, host)
      guard moves == self.moves else { return true }
      if let answer {
        if answer.contains(where: { !Self.isNowhere($0) }) { return false }
        // It works, but for this host it repeats «nowhere»: another one may know better.
        guard let (resolver, _) = await firstAnswer(for: host), era == self.era else { return false }
        guard moves == self.moves else { return true }
        return await move(to: resolver, for: host, why: "\(active.id) has no address for \(host)")
      }
      guard era == self.era else { return false }
      // Blocked since. Back to the system first: our own server is found by name.
      await move(to: nil, why: "\(active.id) stopped answering")
      moved = true
    }
    guard let (resolver, truth) = await firstAnswer(for: host) else { return moved }
    let system = await outside.system(host)
    guard era == self.era, system.isDisjoint(with: truth), !system.contains(where: Self.isStandIn) else { return moved }
    // Another host's check may have moved us meanwhile; then `system` was not the system's.
    if active != nil { return true }
    let named = system.filter { !Self.isNowhere($0) }
    if !named.isEmpty {
      // A CDN gives every resolver other addresses, so a difference proves nothing. An
      // answer with an address that shows the host's certificate is right, and if both have
      // one the name was fine.
      async let isOurs = reachesAny(of: truth, for: host)
      async let isTheirs = reachesAny(of: named, for: host)
      guard await isOurs, await !isTheirs, era == self.era else { return moved }
      if active != nil { return true }
    }
    let why = named.isEmpty ? (system.isEmpty ? "no address" : "\(system.sorted()[0])") : "another's address"
    return await move(to: resolver, for: host, why: "\(why) for \(host)") || moved
  }

  /// One dead address among several is no lie.
  private func reachesAny(of addresses: Set<String>, for host: String) async -> Bool {
    let reaches = outside.reaches
    return await withTaskGroup(of: Bool.self) { group in
      for address in addresses.sorted().prefix(4) { group.addTask { await reaches(host, address) } }
      for await isReached in group where isReached { return true }
      return false
    }
  }

  /// A name the public DNS knows: a home server's own is nobody's business outside.
  static func isPublicName(_ host: String) -> Bool {
    guard let last = host.split(separator: ".").last, host.contains("."), !host.contains(":"),
          last.contains(where: \.isLetter) else { return false }
    return !["local", "lan", "home", "internal", "localdomain", "arpa"].contains(String(last))
  }

  /// «This device» or «nowhere»: never where a server on the internet is. Blocking lists
  /// answer so, and TMDB's own DNS does to Russian addresses (checked 2027-01-01).
  static func isNowhere(_ address: String) -> Bool {
    address.hasPrefix("127.") || address.hasPrefix("0.")
  }

  /// 198.18.0.0/15: a proxy app (Clash, sing-box) gives names addresses of its own and picks
  /// the route by them. A true address would go past the proxy.
  static func isStandIn(_ address: String) -> Bool {
    address.hasPrefix("198.18.") || address.hasPrefix("198.19.")
  }

  /// The first server to name a real address. All are asked at once: a blocked one is silent
  /// for as long as it is let, and one that passes the viewer's country on repeats «nowhere».
  /// One with a `delay` is asked once the others are through without an address, or after it.
  private func firstAnswer(for host: String) async -> (Resolver, Set<String>)? {
    let ask = outside.ask
    let first = resolvers.filter { $0.delay == .zero }
    let later = resolvers.filter { $0.delay > .zero }
    return await withTaskGroup(of: (Resolver, Set<String>)?.self) { group in
      let question = { @Sendable (resolver: Resolver) async -> (Resolver, Set<String>)? in
        guard !Task.isCancelled, let answer = await ask(resolver, host) else { return nil }
        return (resolver, answer.filter { !Self.isNowhere($0) })
      }
      let (isOver, over) = AsyncStream.makeStream(of: Void.self)
      for resolver in first { group.addTask { await question(resolver) } }
      for resolver in later {
        group.addTask {
          await withTaskGroup(of: Void.self) { wait in
            wait.addTask { try? await Task.sleep(for: resolver.delay) }
            wait.addTask { for await _ in isOver {} }
            await wait.next()
            wait.cancelAll()
          }
          return await question(resolver)
        }
      }
      defer { group.cancelAll() }
      var left = first.count
      if left == 0 { over.finish() }
      while let answer = await group.next() {
        if let answer, !answer.1.isEmpty { return answer }
        left -= 1
        if left == 0 { over.finish() }
      }
      return nil
    }
  }

  // MARK: - The network, the switch

  /// The device is on another network (`NetworkWatch` tells them apart), whose DNS may be fine.
  /// Back on the one that lied, e.g. after a relaunch, the name it lied about is looked into
  /// at once: two networks may look alike, and this one may have been mended.
  func networkChanged(to signature: String) async {
    guard signature != network || hasLeft else { return }
    let isFirst = network == nil
    network = signature
    hasLeft = false
    if isFirst {
      // A request of the launch may have failed, and been looked into, before this was known.
      if active != nil { return keep() }
    } else {
      forgetChecks()
      if active != nil { await move(to: nil, why: "another network") }
    }
    guard Self.isOn(in: defaults), signature == network,
          let kept = defaults.dictionary(forKey: Self.keptKey) as? [String: String],
          kept["network"] == signature, let host = kept["host"] else { return }
    _ = await look(into: host)
  }

  /// No network: the next may be another one that looks the same (en0, 192.168.1.1).
  func networkLost() { hasLeft = true }

  public func setOn(_ isOn: Bool) async {
    defaults.set(isOn, forKey: Self.storageKey)
    forgetChecks()
    guard !isOn else { return }
    defaults.removeObject(forKey: Self.keptKey)
    if active != nil { await move(to: nil, why: "switched off") }
  }

  private func forgetChecks() {
    era += 1
    checks = [:]
    checked = [:]
  }

  private func keep() {
    guard let network, let caughtOn else { return }
    defaults.set(["network": network, "host": caughtOn], forKey: Self.keptKey)
  }

  /// False when the switch or the network changed while the server's addresses were looked
  /// up; true with nothing done when another check moved the app meanwhile. Nothing waits
  /// between these questions and the move.
  @discardableResult
  private func move(to resolver: Resolver?, for host: String? = nil, why: String) async -> Bool {
    var addresses: Set<String> = []
    if let resolver {
      let (era, moves) = (era, moves)
      addresses = await outside.addresses(resolver)
      guard era == self.era, !addresses.isEmpty else { return false }
      guard moves == self.moves else { return true }
    }
    current.withLock { $0 = resolver }
    outside.apply(resolver, addresses)
    if resolver != nil {
      caughtOn = host
      keep()
    }
    changed = Date()
    moves += 1
    Logger.metadata.notice("DNS: \(resolver?.id ?? "system", privacy: .public), \(why, privacy: .public)")
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
    return true
  }
}

// MARK: - The system's side

extension EncryptedDNS.Outside {

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    // As long as `reachesLive` waits: on a slow network, where a request took 2 to 7 s
    // (2027-01-01), a shorter limit takes every server for a blocked one.
    configuration.timeoutIntervalForRequest = 6
    configuration.timeoutIntervalForResource = 6
    return URLSession(configuration: configuration)
  }()

  @Sendable
  static func askLive(_ resolver: EncryptedDNS.Resolver, _ host: String) async -> Set<String>? {
    guard let question = DNSMessage.question(for: host) else { return nil }
    var request = URLRequest(url: resolver.url)
    request.httpMethod = "POST"
    request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
    request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
    request.httpBody = question
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return DNSMessage.addresses(in: data)
  }

#if canImport(Network)
  static let live = Self(system: { host in
#if DEBUG
    if EncryptedDNS.hidesForDebugging { return [] }
#endif
    return await systemAddresses(host)
  }, ask: askLive, reaches: reachesLive, addresses: { resolver in
    guard let host = resolver.url.host else { return [] }
    return IPv4Address(host) == nil ? await systemAddresses(host) : [host]
  }, apply: { resolver, addresses in
    let context = NWParameters.PrivacyContext.default
    guard let resolver else {
      context.requireEncryptedNameResolution(false, fallbackResolver: nil)
      return
    }
    context.requireEncryptedNameResolution(true, fallbackResolver: .https(
      resolver.url, serverAddresses: addresses.map { .hostPort(host: .init($0), port: 443) }))
  })

  /// A TLS handshake with the name at the address, and nothing sent after it.
  @Sendable
  private static func reachesLive(_ host: String, _ address: String) async -> Bool {
    guard let address = IPv4Address(address) else { return false }
    let options = NWProtocolTLS.Options()
    sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, host)
    let connection = NWConnection(host: .ipv4(address), port: 443, using: NWParameters(tls: options))
    defer { connection.cancel() }
    return await withCheckedContinuation { continuation in
      let answer = Answer(continuation)
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready: answer.give(true)
        case .failed, .waiting, .cancelled: answer.give(false)
        default: break
        }
      }
      let queue = DispatchQueue(label: "com.piratic.encrypteddns.reach")
      connection.start(queue: queue)
      // Handshakes of over 3.5 s were seen on a working network (2027-01-01).
      queue.asyncAfter(deadline: .now() + 6) { answer.give(false) }
    }
  }

  /// `getaddrinfo` blocks for as long as the resolver is silent, so it gets a thread of its
  /// own and six seconds, as long as every other question here. Silence past that, when an
  /// encrypted server did answer, is a DNS that does not work.
  @Sendable
  private static func systemAddresses(_ host: String) async -> Set<String> {
    await withCheckedContinuation { continuation in
      let answer = Answer(continuation)
      DispatchQueue.global(qos: .userInitiated).async { answer.give(lookUp(host)) }
      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 6) { answer.give([]) }
    }
  }

  private static func lookUp(_ host: String) -> Set<String> {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_STREAM
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
    defer { freeaddrinfo(list) }
    var found: Set<String> = []
    var next = list
    while let info = next?.pointee {
      var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
        found.insert(String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
      }
      next = info.ai_next
    }
    return found
  }

  /// One answer, the first given.
  private final class Answer<Value: Sendable>: Sendable {
    private let waiting: Mutex<CheckedContinuation<Value, Never>?>
    init(_ continuation: CheckedContinuation<Value, Never>) { waiting = Mutex(continuation) }
    func give(_ found: Value) {
      waiting.withLock { waiting in
        let first = waiting
        waiting = nil
        return first
      }?.resume(returning: found)
    }
  }
#else
  static let live = Self(system: { _ in [] }, ask: askLive, reaches: { _, _ in false }, addresses: { _ in [] },
                         apply: { _, _ in })
#endif
}

#if canImport(Network)
extension EncryptedDNS {
#if DEBUG
  static let hidesForDebugging = UserDefaults.standard.bool(forKey: "PIRATICHidingDNS")
#endif

  /// Once, at launch.
  public nonisolated func start() {
    isStarted.withLock { $0 = true }
    NetworkWatch.shared.onChange { network in
      Task {
        if let network { await self.networkChanged(to: network) } else { await self.networkLost() }
      }
    }
#if DEBUG
    // `-PIRATICHidingDNS YES`: as if this network's DNS knew no names; the move itself is real.
    if Self.hidesForDebugging {
      Task { _ = await self.helps(host: "api.service-kp.com", error: URLError(.cannotFindHost), since: Date()) }
    }
#endif
  }
}
#endif

// MARK: - Any request

extension EncryptedDNS {
  /// Whether sending it twice does no harm: a read, or a failure from before it was sent.
  static func canRepeat(_ request: URLRequest, after error: Error) -> Bool {
    guard request.httpBodyStream == nil else { return false }
    if ["GET", "HEAD"].contains(request.httpMethod ?? "GET") { return true }
    return ![.timedOut, .networkConnectionLost].contains((error as? URLError)?.code)
  }
}

public extension URLSession {
  /// `data(for:)`, sent once more when the failure was the network's DNS. For servers on the
  /// internet; one at the viewer's home is found by the home's DNS alone.
  func resolvedData(for request: URLRequest,
                    delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, URLResponse) {
    let start = Date()
    do {
      return try await data(for: request, delegate: delegate)
    } catch {
      let helped = await EncryptedDNS.shared.helps(host: request.url?.host, error: error, since: start)
      // Cancelled during the check: not a network error to show, e.g. over a newer sign-in.
      try Task.checkCancellation()
      guard helped, EncryptedDNS.canRepeat(request, after: error) else { throw error }
      return try await data(for: request, delegate: delegate)
    }
  }
}
