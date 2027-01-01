import Synchronization
import XCTest
@testable import PiraticLogging

final class EncryptedDNSTests: XCTestCase {

  /// What the outside answers, and what was done to it.
  private actor World {
    var system: Set<String> = []
    var answers: [String: Set<String>] = [:]
    /// Addresses that show the host's certificate.
    var genuine: Set<String> = ["5.5.5.5"]
    /// Runs while a server's own addresses are looked up, before the move.
    var whileFinding: (@Sendable () async -> Void)?
    private(set) var asked = 0
    func set(system: Set<String>? = nil, answers: [String: Set<String>]? = nil, genuine: Set<String>? = nil) {
      if let genuine { self.genuine = genuine }
      if let system { self.system = system }
      if let answers { self.answers = answers }
    }
    /// Runs once, while the next question is out.
    var whileAsking: (@Sendable () async -> Void)?
    func setWhileAsking(_ work: @escaping @Sendable () async -> Void) { whileAsking = work }
    func ask(_ id: String) async -> Set<String>? {
      asked += 1
      let answer = answers[id]
      let work = whileAsking
      whileAsking = nil
      await work?()
      return answer
    }
    func setWhileFinding(_ work: @escaping @Sendable () async -> Void) { whileFinding = work }
    func addresses() async -> Set<String> { await whileFinding?(); return ["9.9.9.9"] }
  }

  private final class Applied: Sendable {
    private let ids = Mutex<[String]>([])
    var all: [String] { ids.withLock { $0 } }
    func withLock(_ change: (inout [String]) -> Void) { ids.withLock { change(&$0) } }
  }

  private let suite = "EncryptedDNSTests"
  private let world = World()
  private let applied = Applied()
  private let gone = URLError(.cannotFindHost)
  private let host = "api.service-kp.com"

  override func setUp() {
    super.setUp()
    UserDefaults().removePersistentDomain(forName: suite)
  }

  private func make() -> EncryptedDNS {
    let (world, applied) = (world, applied)
    return EncryptedDNS(
      outside: .init(system: { _ in await world.system }, ask: { resolver, _ in await world.ask(resolver.id) },
                     reaches: { _, address in await world.genuine.contains(address) },
                     addresses: { _ in await world.addresses() },
                     apply: { resolver, _ in applied.withLock { $0.append(resolver?.id ?? "system") } }),
      defaults: UserDefaults(suiteName: suite)!,
      resolvers: EncryptedDNS.Resolver.all.map { .init(id: $0.id, url: $0.url) })
  }

  func testAHiddenNameMovesTheAppToTheServerThatAnswers() async {
    await world.set(system: [], answers: ["Quad9": ["5.5.5.5"]])
    let dns = make()
    let helped = await dns.helps(host: host, error: gone, since: Date())
    XCTAssertTrue(helped)
    XCTAssertEqual(dns.active?.id, "Quad9")
  }

  func testAForeignAddressCountsAsHidden() async {
    await world.set(system: ["10.10.34.34"], answers: ["Google": ["5.5.5.5"]])
    let helped = await make().helps(host: host, error: URLError(.serverCertificateUntrusted), since: Date())
    XCTAssertTrue(helped)
  }

  func testACDNsOtherAddressIsNotALie() async {
    await world.set(system: ["7.7.7.7"], answers: ["Google": ["5.5.5.5"]], genuine: ["5.5.5.5", "7.7.7.7"])
    let helped = await make().helps(host: "image.tmdb.org", error: URLError(.timedOut), since: Date())
    XCTAssertFalse(helped)
    // Neither answers: the server is down or its address blocked, and a name changes nothing.
    await world.set(genuine: [])
    let down = await make().helps(host: "image.tmdb.org", error: URLError(.timedOut), since: Date())
    XCTAssertFalse(down)
  }

  func testOneDeadAddressOfSeveralIsNotALie() async {
    await world.set(system: ["1.1.1.2", "7.7.7.7"], answers: ["Google": ["5.5.5.5"]], genuine: ["5.5.5.5", "7.7.7.7"])
    let helped = await make().helps(host: host, error: URLError(.timedOut), since: Date())
    XCTAssertFalse(helped)
    // Nor does one of ours spoil the rest.
    await world.set(system: ["1.1.1.2"], answers: ["Google": ["2.2.2.3", "5.5.5.5"]])
    let found = await make().helps(host: host, error: URLError(.timedOut), since: Date())
    XCTAssertTrue(found)
  }

  /// A server's silence, learnt after another check has left it, is not held against the new one.
  func testALateAnswerDoesNotUndoAnothersMove() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    _ = await dns.helps(host: host, error: gone, since: Date())
    let (world, gone) = (world, gone)
    await world.set(answers: [:])
    await world.setWhileAsking {
      await world.set(answers: ["Piratic": ["5.5.5.5"]])
      _ = await dns.helps(host: "m.pushbr.com", error: gone, since: Date())
    }
    let helped = await dns.helps(host: "image.tmdb.org", error: gone, since: Date())
    XCTAssertTrue(helped)
    XCTAssertEqual(dns.active?.id, "Piratic")
    XCTAssertEqual(applied.all, ["Google", "system", "Piratic"])
  }

  /// The last server waits for the others, and no longer than it has to.
  func testTheLastServerIsAskedAtOnceWhenTheOthersAreThrough() async {
    let world = world
    func make(_ delay: Duration) -> EncryptedDNS {
      EncryptedDNS(
        outside: .init(system: { _ in [] }, ask: { resolver, _ in
          if resolver.id == "Google" { try? await Task.sleep(for: .milliseconds(100)) }
          return await world.ask(resolver.id)
        }, reaches: { _, _ in true }, addresses: { _ in ["9.9.9.9"] }, apply: { _, _ in }),
        defaults: UserDefaults(suiteName: suite)!,
        resolvers: EncryptedDNS.Resolver.all.map { .init(id: $0.id, url: $0.url, delay: $0.id == "Piratic" ? delay : .zero) })
    }
    await world.set(answers: ["Piratic": ["5.5.5.5"]])
    let blocked = make(.seconds(60))
    let start = Date()
    _ = await blocked.helps(host: host, error: gone, since: Date())
    XCTAssertEqual(blocked.active?.id, "Piratic")
    XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    await world.set(answers: ["Google": ["5.5.5.5"], "Piratic": ["5.5.5.5"]])
    let slow = make(.seconds(60))
    _ = await slow.helps(host: host, error: gone, since: Date())
    XCTAssertEqual(slow.active?.id, "Google")
  }

  /// TMDB's own DNS, asked from Russia: the servers that repeat it are passed over.
  func testThisDeviceIsNoAnswerFromAnyone() async {
    await world.set(system: ["127.0.0.1"], answers: ["Google": ["127.0.0.1"], "Piratic": ["5.5.5.5"]], genuine: [])
    let dns = make()
    let helped = await dns.helps(host: "api.themoviedb.org", error: URLError(.cannotConnectToHost), since: Date())
    XCTAssertTrue(helped)
    XCTAssertEqual(dns.active?.id, "Piratic")
  }

  func testAServerThatRepeatsThisDeviceGivesWayToABetterOne() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    _ = await dns.helps(host: host, error: gone, since: Date())
    await world.set(answers: ["Google": ["127.0.0.1"]])
    let alone = await dns.helps(host: "www.themoviedb.org", error: gone, since: Date())
    XCTAssertFalse(alone)
    XCTAssertEqual(dns.active?.id, "Google", "it still works for the rest")
    await world.set(answers: ["Google": ["127.0.0.1"], "Piratic": ["5.5.5.5"]])
    let helped = await dns.helps(host: "api.themoviedb.org", error: gone, since: Date())
    XCTAssertTrue(helped)
    XCTAssertEqual(dns.active?.id, "Piratic")
  }

  func testAHomeServersNameIsNotAskedOutside() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    for host in ["192.168.1.5", "fe80::1", "nas", "plex.local", "nas.lan"] {
      let helped = await make().helps(host: host, error: gone, since: Date())
      XCTAssertFalse(helped, host)
    }
    let asked = await world.asked
    XCTAssertEqual(asked, 0)
  }

  func testOnlyAReadIsSentTwiceAfterATimeout() {
    var request = URLRequest(url: URL(string: "https://a.bc")!)
    XCTAssertTrue(EncryptedDNS.canRepeat(request, after: URLError(.timedOut)))
    request.httpMethod = "POST"
    XCTAssertFalse(EncryptedDNS.canRepeat(request, after: URLError(.timedOut)))
    XCTAssertTrue(EncryptedDNS.canRepeat(request, after: gone))
  }

  func testTheSameAddressLeavesTheSystemAlone() async {
    await world.set(system: ["5.5.5.5", "6.6.6.6"], answers: ["Google": ["6.6.6.6"]])
    let dns = make()
    let first = await dns.helps(host: host, error: URLError(.timedOut), since: Date())
    let asked = await world.asked
    let second = await dns.helps(host: host, error: URLError(.timedOut), since: Date())
    XCTAssertFalse(first || second)
    let askedAgain = await world.asked
    XCTAssertEqual(applied.all, [])
    XCTAssertEqual(asked, askedAgain, "not asked again within a minute")
  }

  func testNothingMovesWhenEveryEncryptedServerIsBlockedOrKnowsNoBetter() async {
    for answers in [[:], ["Google": []]] as [[String: Set<String>]] {
      await world.set(system: [], answers: answers)
      let dns = make()
      let helped = await dns.helps(host: host, error: gone, since: Date())
      XCTAssertFalse(helped)
      XCTAssertNil(dns.active)
    }
  }

  func testAProxyAppsStandInAddressIsNotALie() async {
    await world.set(system: ["198.18.0.7"], answers: ["Google": ["5.5.5.5"]])
    let helped = await make().helps(host: host, error: URLError(.timedOut), since: Date())
    XCTAssertFalse(helped)
  }

  func testAServerBlockedLaterIsLeft() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    _ = await dns.helps(host: host, error: gone, since: Date())
    await world.set(answers: [:])
    let helped = await dns.helps(host: "m.pushbr.com", error: gone, since: Date())
    XCTAssertTrue(helped)
    XCTAssertNil(dns.active)
    XCTAssertEqual(applied.all, ["Google", "system"])
  }

  func testARequestSentBeforeTheMoveIsSentAgain() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    let before = Date()
    _ = await dns.helps(host: host, error: gone, since: before)
    let late = await dns.helps(host: "api.srvkp.com", error: URLError(.timedOut), since: before)
    XCTAssertTrue(late)
  }

  func testAnotherNetworkGivesTheSystemBackAndTheSameOneReturnsAtOnce() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    await dns.networkChanged(to: "en0 192.168.1.1")
    _ = await dns.helps(host: host, error: gone, since: Date())
    await dns.networkChanged(to: "en0 10.0.0.1")
    XCTAssertNil(dns.active)

    let relaunched = make()
    await relaunched.networkChanged(to: "en0 192.168.1.1")
    XCTAssertEqual(relaunched.active?.id, "Google")
    // Blocked since: a name must still resolve, so the system keeps the app.
    await world.set(answers: [:])
    let blocked = make()
    await blocked.networkChanged(to: "en0 192.168.1.1")
    XCTAssertNil(blocked.active)
  }

  func testAMoveBeforeTheNetworkIsKnownIsKeptForIt() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    _ = await dns.helps(host: host, error: gone, since: Date())
    await dns.networkChanged(to: "en0 192.168.1.1")
    XCTAssertEqual(dns.active?.id, "Google")
    let relaunched = make()
    await relaunched.networkChanged(to: "en0 192.168.1.1")
    XCTAssertEqual(relaunched.active?.id, "Google")
  }

  func testSwitchedOffItNeitherChecksNorStays() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    _ = await dns.helps(host: host, error: gone, since: Date())
    await dns.setOn(false)
    XCTAssertNil(dns.active)
    let helped = await dns.helps(host: host, error: gone, since: Date())
    XCTAssertFalse(helped)
  }

  /// The switch wins over a move that is still looking for its server.
  func testSwitchedOffDuringTheMoveItStaysOff() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    await world.setWhileFinding { await dns.setOn(false) }
    let helped = await dns.helps(host: host, error: gone, since: Date())
    XCTAssertFalse(helped)
    XCTAssertNil(dns.active)
    XCTAssertEqual(applied.all, [])
  }

  func testANetworkThatOnlyLooksTheSameIsCheckedAnew() async {
    await world.set(system: [], answers: ["Google": ["5.5.5.5"]])
    let dns = make()
    await dns.networkChanged(to: "en0 192.168.1.1")
    _ = await dns.helps(host: host, error: gone, since: Date())
    await dns.networkLost()
    await dns.networkChanged(to: "en0 192.168.1.1")
    XCTAssertEqual(dns.active?.id, "Google", "still lies")
    // Another café, same router address, an honest DNS.
    await world.set(system: ["5.5.5.5"])
    await dns.networkLost()
    await dns.networkChanged(to: "en0 192.168.1.1")
    XCTAssertNil(dns.active)
  }

  func testOtherFailuresAreNotAboutNames() {
    XCTAssertFalse(EncryptedDNS.mayBeDNS(URLError(.notConnectedToInternet)))
    XCTAssertFalse(EncryptedDNS.mayBeDNS(URLError(.cancelled)))
  }

  // MARK: - The message

  func testQuestionAndAnswer() {
    let question = DNSMessage.question(for: "a.bc")!
    XCTAssertEqual([UInt8](question), [0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 97, 2, 98, 99, 0, 0, 1, 0, 1])
    XCTAssertNil(DNSMessage.question(for: "localhost"))

    var answer = [UInt8](question)
    answer[2] = 0x81
    answer[3] = 0x80
    answer[7] = 2
    // A CNAME to skip, then an address; both names are pointers.
    answer += [0xC0, 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 2, 0xC0, 14]
    answer += [0xC0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 91, 2, 3, 4]
    XCTAssertEqual(DNSMessage.addresses(in: Data(answer)), ["91.2.3.4"])
    XCTAssertNil(DNSMessage.addresses(in: Data(answer.dropLast(2))))
    XCTAssertNil(DNSMessage.addresses(in: Data("<html>blocked</html>".utf8)))
    answer[3] = 0x83
    answer[7] = 0
    XCTAssertEqual(DNSMessage.addresses(in: Data(answer)), [])
  }
}
