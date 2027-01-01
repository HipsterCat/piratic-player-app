import PiraticLogging
import XCTest
@testable import KinoPubBackend

final class PersonalMirrorTests: XCTestCase {

  private final class Session: URLSessionProtocol, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    /// Base address → the URL that answered and its body.
    let replies: [String: (status: Int, body: String, from: String?)]
    init(_ replies: [String: (status: Int, body: String, from: String?)]) { self.replies = replies }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
      lock.withLock { requests.append(request) }
      let url = request.url!
      let base = url.absoluteString.replacingOccurrences(of: "/v1/types", with: "")
      guard let reply = replies[base] else { throw APIClientError.networkError(URLError(.cannotFindHost)) }
      let response = HTTPURLResponse(url: reply.from.flatMap(URL.init(string:)) ?? url, statusCode: reply.status,
                                     httpVersion: nil, headerFields: nil)!
      return (Data(reply.body.utf8), response)
    }
  }

  private let refusal = #"{"status":401,"error":"unauthorized"}"#

  func testWhatIsTypedBecomesHTTPSAddresses() {
    let expected = ["https://me.example.org/api", "https://me.example.org", "https://api.me.example.org"]
    for text in ["me.example.org", " https://ME.example.org/ ", "http://me.example.org/user/login?x=1", "me.example.org/api"] {
      XCTAssertEqual(PersonalMirror.candidates(for: text).map(\.absoluteString), expected, text)
    }
    for text in ["", "mirror", "ftp://me.example.org", "user:pass@me.example.org", "me.example.org:8080", "10.0.0.1"] {
      XCTAssertEqual(PersonalMirror.candidates(for: text), [], text)
    }
  }

  func testTheAPIIsFoundWithoutAToken() async {
    let session = Session(["https://me.example.org": (200, "<html></html>", nil),
                           "https://me.example.org/api": (401, refusal, nil)])
    let found = await PersonalMirror.find("me.example.org", session: session)
    XCTAssertEqual(found?.absoluteString, "https://me.example.org/api")
    XCTAssertEqual(session.requests.count, 3)
    for request in session.requests {
      XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
      XCTAssertNil(request.url?.query)
    }
  }

  func testAPageAnotherAPIOrARedirectIsNotTheMirror() async {
    for reply in [(200, "<html></html>", nil), (401, #"{"message":"no"}"#, nil), (200, refusal, nil),
                  (401, refusal, "https://elsewhere.example.com/v1/types")] as [(Int, String, String?)] {
      let found = await PersonalMirror.find("me.example.org", session: Session(["https://me.example.org": reply]))
      XCTAssertNil(found, "\(reply)")
    }
  }

  func testTheAddressIsHiddenFromTheLogBeforeTheFirstRequest() async {
    final class Watching: URLSessionProtocol, @unchecked Sendable {
      let lock = NSLock()
      var logged: [String] = []
      func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { logged.append(LogRedaction.redacted(request.url)) }
        throw APIClientError.networkError(URLError(.cannotFindHost))
      }
    }
    let session = Watching()
    _ = await PersonalMirror.find("typed-mirror.example.org", session: session)
    XCTAssertEqual(session.logged.count, 3)
    XCTAssertFalse(session.logged.contains { $0.contains("typed-mirror") }, "\(session.logged)")

    let shared = Watching()
    _ = await PersonalMirror.find("api.srvkp.com", session: shared)
    XCTAssertTrue(shared.logged.allSatisfy { $0.contains("api.srvkp.com") }, "\(shared.logged)")
  }

  func testOnlyTheServicesOwnDomainsAreKnown() {
    XCTAssertTrue(PersonalMirror.isKnown(URL(string: "https://me.kino.watch/api")!))
    XCTAssertTrue(PersonalMirror.isKnown(URL(string: "https://api.teleos.club")!))
    XCTAssertTrue(PersonalMirror.isKnown(URL(string: "https://api.soi.lat")!))
    XCTAssertFalse(PersonalMirror.isKnown(URL(string: "https://kino.watch.example.org")!))
    XCTAssertFalse(PersonalMirror.isKnown(URL(string: "https://notkino.watch")!))
  }
}
