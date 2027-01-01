import CoreModels
import Foundation
import OSLog
import PiraticLogging

/// The viewer's access to a service at this moment, asked of the account before each call.
public enum TrackerAccess: Sendable, Equatable {
  case token(String)
  /// Signed in, but the token's renewal did not get through: later.
  case renewing
  case signedOut
}

/// The network and the account a tracker is given: tests hand it stand-ins.
public struct TrackerConnection: Sendable {
  public var access: @Sendable () async -> TrackerAccess
  public var send: @Sendable (URLRequest) async throws -> (Data, Int)

  public init(access: @escaping @Sendable () async -> TrackerAccess,
              send: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = Self.network) {
    self.access = access
    self.send = send
  }

  public static let network: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
    let (data, response) = try await URLSession.shared.resolvedData(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  /// 2xx done; 409 (Trakt: already scrobbled) done; 401/403 and other 4xx dropped; else retried.
  public static func outcome(status: Int?) -> TrackerOutcome {
    guard let status else { return .retry }
    switch status {
    case 200..<300, 409: return .done
    case 429: return .retry
    case 400..<500: return .drop
    default: return .retry
    }
  }

  /// A call where only the status matters, with the viewer's token.
  func post(_ url: URL, body: [String: Any], label: String,
            headers: (String) -> [String: String]) async -> TrackerOutcome {
    switch await access() {
    case .signedOut: return .drop
    case .renewing: return .retry
    case .token(let token):
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      headers(token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
      request.httpBody = try? JSONSerialization.data(withJSONObject: body)
      let status = try? await send(request).1
      let result = Self.outcome(status: status)
      if result != .done { Logger.app.error("\(label, privacy: .public): HTTP \(status ?? -1)") }
      return result
    }
  }
}

/// The app's version, as the services ask for it.
enum AppVersion {
  static var current: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
  }
}
