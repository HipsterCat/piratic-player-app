import Foundation

public final class APIClient: Sendable {
  private let session: URLSessionProtocol
  private let requestBuilder: RequestBuilder
  private let baseUrl: URL
  private let plugins: [APIClientPlugin]
  private let cache: ResponseCaching?
  /// kino.pub's API hosts. Nil: every request goes to `baseUrl`, as before.
  public let hosts: APIHostPool?
  /// Told of a host that could not be reached and since when it was asked. True: its name
  /// resolves differently now, so the same host is asked once more (`EncryptedDNS`).
  public typealias NameRecovery = @Sendable (_ host: String?, _ error: Error, _ start: Date) async -> Bool
  private let nameRecovery: NameRecovery?

  public init(baseUrl: String,
              plugins: [APIClientPlugin] = [],
              session: URLSessionProtocol = URLSessionImpl(session: .shared),
              cache: ResponseCaching? = nil,
              hosts: APIHostPool? = nil,
              nameRecovery: NameRecovery? = nil) {
    self.baseUrl = URL(string: baseUrl)!
    self.plugins = plugins
    self.session = session
    self.cache = cache
    self.hosts = hosts
    self.nameRecovery = nameRecovery
    self.requestBuilder = RequestBuilder(baseURL: self.baseUrl)
  }

  /// Canonical URL before host failover and authentication. Only header-free reads
  /// are eligible for sharing by callers that also isolate client and account.
  public func readURL(for endpoint: Endpoint) -> URL? {
    guard endpoint.method == "GET", endpoint.isReadOnly, endpoint.headers == nil else { return nil }
    return requestBuilder.build(with: endpoint)?.url
  }

  /// - Parameter forceRefresh: when true, skips any cached value and always hits the network
  ///   (the fresh result still updates the cache).
  public func performRequest<T: Decodable>(with requestData: Endpoint,
                                           decodingType: T.Type,
                                           forceRefresh: Bool = false) async throws -> T {
    let cacheable = requestData as? CacheableRequest
    let policy = cacheable?.cachePolicy ?? .noCache
    if !forceRefresh, let cacheable, policy.ttl != nil,
       let cachedData = cache?.data(for: cacheable.cacheKey),
       let cached = try? JSONDecoder().decode(T.self, from: cachedData) {
      return cached
    }

    let (data, response) = try await execute(requestData, allowUnauthorizedRetry: true)

    // A web page instead of the API's JSON, even under 200: the host's front, not an
    // answer. Surfaced as a gateway failure (`isGatewayFailure`), so the page retries
    // softly and says Кинопаб isn't answering instead of «Decoding issue».
    if let http = response as? HTTPURLResponse, APIHostPool.isHostPage(response, data: data) {
      throw APIClientError.httpStatus(http.statusCode, data: data)
    }

    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      // Keep structured kino.pub / OAuth envelopes as BackendError so auth
      // call sites (invalid_grant → logout) keep working.
      if let backendError = try? JSONDecoder().decode(BackendError.self, from: data) {
        throw APIClientError.networkError(backendError)
      }
      throw APIClientError.httpStatus(http.statusCode, data: data)
    }

    let result = try decode(T.self, from: data, throwDecodingErrorImmediately: false)
    if let cacheable, let ttl = policy.ttl {
      cache?.store(data, for: cacheable.cacheKey, ttl: ttl, persist: policy.persistsToDisk)
    }
    return result
  }

  /// Drops all cached responses. Not used on logout — we only cache immutable
  /// genres/countries lists that are shared across accounts.
  public func clearCache() {
    cache?.clear()
  }

  /// Runs one HTTP round-trip. On a content 401, awaits token recovery once and
  /// retries with a freshly prepared Authorization header — callers never see the
  /// first 401 when refresh succeeds.
  private func execute(_ requestData: Endpoint,
                       allowUnauthorizedRetry: Bool) async throws -> (Data, URLResponse) {
    let (data, response) = try await send(requestData)

    if allowUnauthorizedRetry,
       let http = response as? HTTPURLResponse,
       http.statusCode == 401,
       Self.isContentPath(http.url?.path) {
      let recovered = await UnauthorizedRequestRecovery.shared.recover()
      if recovered {
        return try await execute(requestData, allowUnauthorizedRetry: false)
      }
    }

    return (data, response)
  }

  /// One round-trip, walking the API hosts: the current one first, the next on a
  /// failure `APIHostPool` says another host may not have (no DNS, no connection, a
  /// gateway 502/503/504 or an HTML page in place of JSON on a repeatable request). Which host comes first is
  /// `APIHostPool`'s to change. Endpoints with their own base URL, and clients without a pool, send
  /// once.
  private func send(_ requestData: Endpoint) async throws -> (Data, URLResponse) {
    guard let hosts, requestData.baseURLOverride == nil else {
      return try await sendAlone(requestData)
    }
    hosts.requestStarted()
    var isCancelled = false
    defer { hosts.requestEnded(cancelled: isCancelled) }
    let order = hosts.attemptOrder(for: requestData)
    var unreached: [APIHostPool.Host] = []
    if let network = hosts.networkToSettle() {
      Task.detached(priority: .utility) { [self] in await hosts.arrived(at: network, check: checkHost) }
    }
    var attempt = 0
    var wasRecovered = false
    while attempt < order.count {
      let host = order[attempt]
      let isLast = attempt == order.count - 1
      let start = Date()
      do {
        let (data, response) = try await sendOnce(
          requestData, host: host.url,
          timeout: APIHostPool.timeout(for: requestData, isLast: isLast)
        )
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let hostPage = APIHostPool.isHostPage(response, data: data)
        if APIHostPool.isGatewayFailure(status) || hostPage {
          // Not "answered": a host whose front cannot reach its backend never becomes
          // the sticky one, even when every host says so. An HTML page in place of JSON
          // (nginx 404/200, Cloudflare) is that same front talking.
          hosts.recordFailure(of: host, reason: hostPage ? "HTML page, HTTP \(status)" : "HTTP \(status)")
          if !isLast, requestData.isRepeatable {
            attempt += 1
            continue
          }
          // Every host's front says the backend is gone: ask Кинопаб's status page
          // (through our worker, at most once a minute) so the error can say why.
          Task.detached(priority: .utility) { await KinopubStatusMonitor.shared.refresh() }
          return (data, response)
        }
        hosts.recordAnswer(from: host, status: status, unreached: unreached)
        if hosts.isOutOfReach {
          Task.detached(priority: .utility) { [self] in await hosts.choose(check: checkHost) }
        }
        return (data, response)
      } catch {
        let underlying = Self.transportError(error)
        if Task.isCancelled || (underlying as? URLError)?.code == .cancelled {
          isCancelled = true
          throw error
        }
        let canRepeat = APIHostPool.shouldMoveOn(after: underlying, repeatable: requestData.isRepeatable)
        // The network's DNS first: a wrong address is no miss of the host, and no reason to
        // change it.
        if !wasRecovered, let nameRecovery {
          let isRecovered = await nameRecovery(host.url.host, underlying, start)
          if Task.isCancelled {
            isCancelled = true
            throw CancellationError()
          }
          if isRecovered, canRepeat {
            wasRecovered = true
            continue
          }
        }
        if underlying is URLError {
          hosts.recordFailure(of: host, reason: APIHostPool.reason(for: underlying))
          unreached.append(host)
        }
        guard !isLast, canRepeat else { throw error }
        attempt += 1
      }
    }
    // Unreachable: the last host either returns or throws.
    throw APIClientError.urlError
  }

  /// To its one host, and there again when the failure was the network's DNS.
  private func sendAlone(_ requestData: Endpoint) async throws -> (Data, URLResponse) {
    let start = Date()
    do {
      return try await sendOnce(requestData, host: nil)
    } catch {
      let underlying = Self.transportError(error)
      guard !Task.isCancelled, let nameRecovery,
            let host = (requestData.baseURLOverride ?? baseUrl).host else { throw error }
      let isRecovered = await nameRecovery(host, underlying, start)
      try Task.checkCancellation()
      guard isRecovered, APIHostPool.shouldMoveOn(after: underlying, repeatable: requestData.isRepeatable) else { throw error }
      return try await sendOnce(requestData, host: nil)
    }
  }

  /// One light request without the token; the API answers it with its own JSON 401.
  /// Again when the network's DNS hid it: a host is chosen among those with a right address.
  private func checkHost(_ host: APIHostPool.Host) async -> TimeInterval? {
    var request = URLRequest(url: host.url.appendingPathComponent("v1/types"))
    request.timeoutInterval = APIHostPool.checkTimeout
    var started = Date()
    var answer: (Data, URLResponse)?
    do {
      answer = try await session.data(for: request)
    } catch {
      guard await nameRecovery?(host.url.host, Self.transportError(error), started) == true else { return nil }
      started = Date()
      answer = try? await session.data(for: request)
    }
    guard let (data, response) = answer,
          (response as? HTTPURLResponse)?.statusCode == 401,
          !data.isEmpty, !APIHostPool.isHostPageBody(data) else { return nil }
    return Date().timeIntervalSince(started)
  }

  private func sendOnce(_ requestData: Endpoint, host: URL?,
                        timeout: TimeInterval? = nil) async throws -> (Data, URLResponse) {
    guard var request = requestBuilder.build(with: requestData, host: host) else {
      throw APIClientError.invalidUrlParams
    }
    if let timeout { request.timeoutInterval = min(request.timeoutInterval, timeout) }

    let preparedRequest = plugins.reduce(request) { $1.prepare($0) }
    plugins.forEach { $0.willSend(preparedRequest) }

    let (data, response) = try await session.data(for: preparedRequest)
    plugins.forEach { $0.didReceive(response, data: data) }
    return (data, response)
  }

  /// `URLSessionImpl` wraps transport errors in `APIClientError.networkError`.
  private static func transportError(_ error: Error) -> Error {
    if case APIClientError.networkError(let underlying) = error { return underlying }
    return error
  }

  /// OAuth endpoints handle their own failures; retrying `/oauth2/token` on 401 would loop.
  private static func isContentPath(_ path: String?) -> Bool {
    guard let path else { return true }
    return !path.contains("oauth2")
  }

  private func decode<T: Decodable>(_ type: T.Type,
                                    from data: Data,
                                    throwDecodingErrorImmediately: Bool) throws -> T where T: Decodable {
    do {
      let result = try JSONDecoder().decode(T.self, from: data)
      return result
    } catch {
      if throwDecodingErrorImmediately {
        throw APIClientError.decodingError(error)
      }

      if let backendError = try? JSONDecoder().decode(BackendError.self, from: data) {
        throw APIClientError.networkError(backendError)
      }

      throw APIClientError.decodingError(error)
    }
  }
}
