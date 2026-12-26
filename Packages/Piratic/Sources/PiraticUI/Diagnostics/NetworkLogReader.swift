//
//  NetworkLogReader.swift
//  PiraticUI
//
//  The network log as plain values, for the reader Settings draws on the Mac: `PulseUI`
//  has no console there, and the Pulse app puts a subscription window over the file
//  (Sasha, 2026-12-27: read it in Piratic). Everything is read on a background context;
//  credentials were redacted at capture and URLs go through `LogRedaction` once more.
//

import Combine
import CoreData
import Foundation
import PiraticLogging
import Pulse

/// One line of the list.
public struct NetworkLogEntry: Identifiable, Hashable, Sendable {
  public enum Outcome: Hashable, Sendable {
    case pending
    case status(Int)
    case cancelled
    /// No answer from the server: the error's code.
    case failed(Int)
  }

  public var id: UUID
  public var date: Date
  public var method: String
  public var url: String
  public var host: String
  public var path: String
  public var outcome: Outcome
  public var duration: TimeInterval
  public var responseBytes: Int64

  public var isFailure: Bool {
    switch outcome {
    case .status(let code): code >= 400
    case .failed: true
    case .pending, .cancelled: false
    }
  }
}

/// One request in full.
public struct NetworkLogDetail: Sendable {
  public struct Header: Identifiable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var id: String { name }
  }

  public struct Phase: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case dns, connection, tls, waiting, download }
    public var kind: Kind
    public var duration: TimeInterval
    public var id: Kind { kind }
  }

  public struct Body: Sendable {
    /// JSON indented, other text as it came; nil when the bytes are not text.
    public var text: String?
    public var bytes: Int
  }

  public var entry: NetworkLogEntry
  public var errorText: String?
  public var isFromCache: Bool
  public var networkProtocol: String?
  public var remoteAddress: String?
  public var phases: [Phase]
  public var requestHeaders: [Header]
  public var responseHeaders: [Header]
  public var requestBody: Body?
  public var responseBody: Body?

  /// The request as a Terminal command. Redacted values stay redacted.
  public var curl: String {
    var parts = ["curl -X \(entry.method) \(Self.quoted(entry.url))"]
    parts += requestHeaders.map { "-H \(Self.quoted("\($0.name): \($0.value)"))" }
    if let text = requestBody?.text { parts.append("--data-raw \(Self.quoted(text))") }
    return parts.joined(separator: " \\\n  ")
  }

  private static func quoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

public struct NetworkLogReader: Sendable {
  private let store: LoggerStore

  public init() {
    self.init(store: NetworkDiagnostics.store)
  }

  init(store: LoggerStore) {
    self.store = store
  }

  /// Fires after the log wrote something down.
  public var changes: AnyPublisher<Void, Never> {
    NotificationCenter.default
      .publisher(for: .NSManagedObjectContextDidSave, object: store.backgroundContext)
      .map { _ in }
      .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
      .eraseToAnyPublisher()
  }

  /// The newest requests first. `search` looks in the address.
  public func entries(search: String, failuresOnly: Bool, limit: Int) async -> [NetworkLogEntry] {
    var conditions: [NSPredicate] = []
    let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if !search.isEmpty {
      conditions.append(NSPredicate(format: "url CONTAINS[cd] %@", search))
    }
    if failuresOnly {
      // A request the app itself called off is not a failure.
      conditions.append(NSPredicate(format: "statusCode >= 400 OR (errorCode != 0 AND errorCode != %d)",
                                    NSURLErrorCancelled))
    }
    let request = NSFetchRequest<NetworkTaskEntity>(entityName: "NetworkTaskEntity")
    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: conditions)
    request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
    request.fetchLimit = limit
    let context = store.newBackgroundContext()
    return await context.perform {
      ((try? context.fetch(request)) ?? []).map(Self.entry)
    }
  }

  /// nil when the log has dropped it since.
  public func detail(_ id: UUID) async -> NetworkLogDetail? {
    let request = NSFetchRequest<NetworkTaskEntity>(entityName: "NetworkTaskEntity")
    request.predicate = NSPredicate(format: "taskId == %@", id as NSUUID)
    request.fetchLimit = 1
    let context = store.newBackgroundContext()
    return await context.perform {
      guard let task = try? context.fetch(request).first else { return nil }
      return Self.detail(task)
    }
  }

  // MARK: - From Pulse's records

  private static func entry(_ task: NetworkTaskEntity) -> NetworkLogEntry {
    let url = LogRedaction.redacted(task.url.flatMap(URL.init(string:)))
    let components = URLComponents(string: url)
    let outcome: NetworkLogEntry.Outcome
    if task.errorCode == NSURLErrorCancelled {
      outcome = .cancelled
    } else if task.statusCode > 0 {
      outcome = .status(Int(task.statusCode))
    } else if task.errorCode != 0 {
      outcome = .failed(Int(task.errorCode))
    } else {
      outcome = .pending
    }
    var path = components?.path ?? url
    if let query = components?.query { path += "?" + query }
    return NetworkLogEntry(id: task.taskId, date: task.createdAt, method: task.httpMethod ?? "GET",
                           url: url, host: components?.host ?? "", path: path.isEmpty ? "/" : path,
                           outcome: outcome, duration: task.duration, responseBytes: task.responseBodySize)
  }

  private static func detail(_ task: NetworkTaskEntity) -> NetworkLogDetail {
    // The last one carried the answer; the ones before it are redirects.
    let transaction = task.orderedTransactions.last
    let request = task.currentRequest ?? task.originalRequest
    return NetworkLogDetail(
      entry: entry(task),
      errorText: task.errorDebugDescription.flatMap { $0.isEmpty ? nil : $0 },
      isFromCache: task.isFromCache,
      networkProtocol: transaction?.networkProtocol,
      remoteAddress: transaction?.remoteAddress,
      phases: transaction.map { phases($0.timing) } ?? [],
      requestHeaders: headers(request?.headers),
      responseHeaders: headers(task.response?.headers),
      requestBody: body(task.requestBody?.data),
      responseBody: body(task.responseBody?.data))
  }

  private static func headers(_ values: [String: String]?) -> [NetworkLogDetail.Header] {
    (values ?? [:]).map { .init(name: $0.key, value: $0.value) }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  private static func phases(_ timing: NetworkLogger.TransactionTimingInfo) -> [NetworkLogDetail.Phase] {
    func phase(_ kind: NetworkLogDetail.Phase.Kind, _ start: Date?, _ end: Date?) -> NetworkLogDetail.Phase? {
      guard let start, let end, end >= start else { return nil }
      return .init(kind: kind, duration: end.timeIntervalSince(start))
    }
    return [
      phase(.dns, timing.domainLookupStartDate, timing.domainLookupEndDate),
      // The handshake is inside the connection's dates; it has a line of its own.
      phase(.connection, timing.connectStartDate, timing.secureConnectionStartDate ?? timing.connectEndDate),
      phase(.tls, timing.secureConnectionStartDate, timing.secureConnectionEndDate),
      phase(.waiting, timing.requestStartDate, timing.responseStartDate),
      phase(.download, timing.responseStartDate, timing.responseEndDate),
    ].compactMap { $0 }
  }

  static func body(_ data: Data?) -> NetworkLogDetail.Body? {
    guard let data, !data.isEmpty else { return nil }
    if let object = try? JSONSerialization.jsonObject(with: data),
       let pretty = try? JSONSerialization.data(withJSONObject: object,
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
      return .init(text: String(decoding: pretty, as: UTF8.self), bytes: data.count)
    }
    return .init(text: String(data: data, encoding: .utf8), bytes: data.count)
  }
}
