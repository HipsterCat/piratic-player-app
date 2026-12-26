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

  /// The newest requests first. `search` looks in the address. `upTo` leaves out what came
  /// after that moment, so a list scrolled away from its top keeps its rows in place.
  public func entries(search: String, failuresOnly: Bool, limit: Int, upTo: Date? = nil) async -> [NetworkLogEntry] {
    let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let context = store.newBackgroundContext()
    return await context.perform {
      var conditions: [NSPredicate] = []
      if !search.isEmpty {
        conditions.append(NSPredicate(format: "url CONTAINS[cd] %@", search))
      }
      if failuresOnly {
        // A request the app itself called off is not a failure.
        conditions.append(NSPredicate(format: "statusCode >= 400 OR (errorCode != 0 AND errorCode != %d)",
                                      NSURLErrorCancelled))
      }
      if let upTo {
        conditions.append(NSPredicate(format: "createdAt <= %@", upTo as NSDate))
      }
      let request = NSFetchRequest<NetworkTaskEntity>(entityName: "NetworkTaskEntity")
      request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: conditions)
      request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
      request.fetchLimit = limit
      return ((try? context.fetch(request)) ?? []).map(Self.entry)
    }
  }

  /// nil when the log has dropped it since.
  public func detail(_ id: UUID) async -> NetworkLogDetail? {
    let context = store.newBackgroundContext()
    return await context.perform {
      let request = NSFetchRequest<NetworkTaskEntity>(entityName: "NetworkTaskEntity")
      request.predicate = NSPredicate(format: "taskId == %@", id as NSUUID)
      request.fetchLimit = 1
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
    guard let text = String(data: data, encoding: .utf8) else { return .init(text: nil, bytes: data.count) }
    let isJSON = (try? JSONSerialization.jsonObject(with: data)) != nil
    return .init(text: isJSON ? indented(text) : text, bytes: data.count)
  }

  /// Valid JSON with line breaks and indents, not parsed and written again: that turns 7.3
  /// into 7.2999999999999998. Pulse does it at capture, to redact tokens, so such tails are
  /// put right here (`number`). Escapes that hide readable text (`\/`, `\u0441`) are opened up.
  private static func indented(_ json: String) -> String {
    let input = Array(json.utf8)
    var output: [UInt8] = []
    output.reserveCapacity(input.count * 2)
    var depth = 0
    var inString = false
    var index = 0

    func newLine() {
      output.append(UInt8(ascii: "\n"))
      output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: depth * 2))
    }
    /// The code unit of `\uXXXX` at `position`.
    func escapedUnit(at position: Int) -> UInt32? {
      guard position + 6 <= input.count, input[position] == UInt8(ascii: "\\"),
            input[position + 1] == UInt8(ascii: "u") else { return nil }
      return UInt32(String(decoding: input[(position + 2)..<(position + 6)], as: UTF8.self), radix: 16)
    }

    while index < input.count {
      let byte = input[index]
      if inString {
        if byte == UInt8(ascii: "\\"), index + 1 < input.count {
          if input[index + 1] == UInt8(ascii: "/") {
            output.append(UInt8(ascii: "/"))
            index += 2
            continue
          }
          if let unit = escapedUnit(at: index) {
            var scalar = Unicode.Scalar(unit)
            var length = 6
            if (0xD800..<0xDC00).contains(unit), let low = escapedUnit(at: index + 6),
               (0xDC00..<0xE000).contains(low) {
              scalar = Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))
              length = 12
            }
            // Quotes and control characters stay escaped.
            if let scalar, scalar.value >= 0xA0 {
              output.append(contentsOf: Array(String(Character(scalar)).utf8))
              index += length
              continue
            }
          }
          output.append(byte)
          output.append(input[index + 1])
          index += 2
          continue
        }
        if byte == UInt8(ascii: "\"") { inString = false }
        output.append(byte)
        index += 1
        continue
      }
      switch byte {
      case UInt8(ascii: "\""):
        inString = true
        output.append(byte)
      case UInt8(ascii: "{"), UInt8(ascii: "["):
        output.append(byte)
        var next = index + 1
        while next < input.count, isSpace(input[next]) { next += 1 }
        if next < input.count, input[next] == UInt8(ascii: "}") || input[next] == UInt8(ascii: "]") {
          output.append(input[next])
          index = next
        } else {
          depth += 1
          newLine()
        }
      case UInt8(ascii: "}"), UInt8(ascii: "]"):
        depth = max(0, depth - 1)
        newLine()
        output.append(byte)
      case UInt8(ascii: ","):
        output.append(byte)
        newLine()
      case UInt8(ascii: ":"):
        output.append(contentsOf: [byte, UInt8(ascii: " ")])
      case _ where isSpace(byte):
        break
      default:
        // A number, `true`, `false` or `null`: up to the next separator.
        var end = index + 1
        while end < input.count, !isSpace(input[end]), !",]}".utf8.contains(input[end]) { end += 1 }
        output.append(contentsOf: Array(number(String(decoding: input[index..<end], as: UTF8.self)).utf8))
        index = end
        continue
      }
      index += 1
    }
    return String(decoding: output, as: UTF8.self)
  }

  /// «7.2999999999999998» is the double 7.3 written with 17 digits; the shortest text for
  /// the same double is what the server sent. Anything shorter stays as it is.
  private static func number(_ token: String) -> String {
    guard token.contains("."), !token.contains("e"), !token.contains("E"),
          token.filter(\.isNumber).count >= 16, let value = Double(token) else { return token }
    let shortest = "\(value)"
    return shortest.contains("e") ? token : shortest
  }

  private static func isSpace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
  }
}
