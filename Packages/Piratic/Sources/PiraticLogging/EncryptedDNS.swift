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
//  also process-wide, so names only the home router knows would stop resolving.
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
    /// Head start the others get.
    var delay: Duration = .zero

    static let all = [
      Resolver(id: "Cloudflare", url: URL(string: "https://1.1.1.1/dns-query")!),
      Resolver(id: "Google", url: URL(string: "https://8.8.8.8/dns-query")!),
      Resolver(id: "Quad9", url: URL(string: "https://9.9.9.9/dns-query")!),
      Resolver(id: "AdGuard", url: URL(string: "https://94.140.14.14/dns-query")!),
      // Our worker passes the question on (`dns.js`), for networks that block the four above.
      Resolver(id: "Piratic", url: URL(string: "https://api.piratic.app/dns-query")!, delay: .milliseconds(800)),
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
    /// Moves the app's name resolution; nil gives it back to the system.
    var apply: @Sendable (Resolver?) async -> Void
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
  /// Grows with every network and with the switch: a check begun before that says nothing.
  private var era = 0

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
    if let check = checks[host] { return await check.value }
    if let last = checked[host], Date().timeIntervalSince(last) < Self.checkInterval { return false }
    let era = era
    let check = Task { await self.check(host) }
    checks[host] = check
    let helped = await check.value
    checks[host] = nil
    if era == self.era { checked[host] = Date() }
    return helped
  }

  private func check(_ host: String) async -> Bool {
    let era = era
    var moved = false
    if let active {
      if let answer = await outside.ask(active, host) {
        if answer.contains(where: { !Self.isNowhere($0) }) { return false }
        // It works, but for this host it repeats «nowhere»: another one may know better.
        guard let (resolver, _) = await firstAnswer(for: host), era == self.era else { return false }
        await move(to: resolver, why: "\(active.id) has no address for \(host)")
        return true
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
    if let theirs = named.sorted().first, let ours = truth.sorted().first {
      // A CDN gives every resolver other addresses, so a difference proves nothing. The one
      // that shows the host's certificate is right, and if both do the name was fine.
      async let isOurs = outside.reaches(host, ours)
      async let isTheirs = outside.reaches(host, theirs)
      guard await isOurs, await !isTheirs, era == self.era else { return moved }
      if active != nil { return true }
    }
    let why = named.isEmpty ? (system.isEmpty ? "no address" : "\(system.sorted()[0])") : "another's address"
    await move(to: resolver, why: "\(why) for \(host)")
    return true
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
  private func firstAnswer(for host: String) async -> (Resolver, Set<String>)? {
    let ask = outside.ask
    return await withTaskGroup(of: (Resolver, Set<String>)?.self) { group in
      for resolver in resolvers {
        group.addTask {
          if resolver.delay > .zero { try? await Task.sleep(for: resolver.delay) }
          guard !Task.isCancelled, let answer = await ask(resolver, host) else { return nil }
          return (resolver, answer.filter { !Self.isNowhere($0) })
        }
      }
      defer { group.cancelAll() }
      for await case let answer? in group where !answer.1.isEmpty { return answer }
      return nil
    }
  }

  // MARK: - The network, the switch

  /// The device is on another network (`signature` tells them apart), whose DNS may be fine.
  /// Back on the one that lied, e.g. after a relaunch, the encrypted DNS is on at once.
  func networkChanged(to signature: String) async {
    guard signature != network else { return }
    let isFirst = network == nil
    network = signature
    if isFirst {
      // A request of the launch may have failed, and been looked into, before this was known.
      if let active { return keep(active) }
    } else {
      era += 1
      checked = [:]
    }
    let kept = defaults.dictionary(forKey: Self.keptKey) as? [String: String]
    guard Self.isOn(in: defaults), kept?["network"] == signature,
          let resolver = resolvers.first(where: { $0.id == kept?["resolver"] }) else {
      if active != nil { await move(to: nil, why: "another network") }
      return
    }
    let era = era
    // Asked before, not after: a server blocked since would leave the app with no names.
    guard await outside.ask(resolver, "www.apple.com") != nil, era == self.era, active != resolver else { return }
    await move(to: resolver, why: "as before on this network")
  }

  public func setOn(_ isOn: Bool) async {
    defaults.set(isOn, forKey: Self.storageKey)
    era += 1
    checked = [:]
    guard !isOn else { return }
    defaults.removeObject(forKey: Self.keptKey)
    if active != nil { await move(to: nil, why: "switched off") }
  }

  private func keep(_ resolver: Resolver) {
    guard let network else { return }
    defaults.set(["network": network, "resolver": resolver.id], forKey: Self.keptKey)
  }

  private func move(to resolver: Resolver?, why: String) async {
    current.withLock { $0 = resolver }
    if let resolver { keep(resolver) }
    await outside.apply(resolver)
    changed = Date()
    Logger.metadata.notice("DNS: \(resolver?.id ?? "system", privacy: .public), \(why, privacy: .public)")
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
  }
}

// MARK: - The system's side

extension EncryptedDNS.Outside {

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 3
    configuration.timeoutIntervalForResource = 3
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
  }, ask: askLive, reaches: reachesLive, apply: { resolver in
    let context = NWParameters.PrivacyContext.default
    guard let resolver, let host = resolver.url.host else {
      context.requireEncryptedNameResolution(false, fallbackResolver: nil)
      return
    }
    // The server's own addresses, found while the system still resolves names.
    let addresses = IPv4Address(host) == nil ? await systemAddresses(host) : [host]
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
  /// own and three seconds.
  @Sendable
  private static func systemAddresses(_ host: String) async -> Set<String> {
    await withCheckedContinuation { continuation in
      let answer = Answer(continuation)
      DispatchQueue.global(qos: .userInitiated).async { answer.give(lookUp(host)) }
      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3) { answer.give([]) }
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
  static let live = Self(system: { _ in [] }, ask: askLive, reaches: { _, _ in false }, apply: { _ in })
#endif
}

#if canImport(Network)
extension EncryptedDNS {
  private static let monitor = NWPathMonitor()
#if DEBUG
  static let hidesForDebugging = UserDefaults.standard.bool(forKey: "PIRATICHidingDNS")
#endif

  /// Once, at launch.
  public nonisolated func start() {
    isStarted.withLock { $0 = true }
    Self.monitor.pathUpdateHandler = { path in
      guard path.status == .satisfied else { return }
      // The name of a Wi-Fi network needs a permission; its router and interface do not.
      let signature = (path.availableInterfaces.prefix(1).map(\.name) + path.gateways.map { "\($0)" }.sorted())
        .joined(separator: " ")
      Task { await self.networkChanged(to: signature) }
    }
    Self.monitor.start(queue: DispatchQueue(label: "com.piratic.encrypteddns"))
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
      guard await EncryptedDNS.shared.helps(host: request.url?.host, error: error, since: start),
            EncryptedDNS.canRepeat(request, after: error), !Task.isCancelled else { throw error }
      return try await data(for: request, delegate: delegate)
    }
  }
}
