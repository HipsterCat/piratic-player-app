//
//  LogExport.swift
//  PiraticUI
//
//  «Поделиться журналом» (Sasha, 2026-12-14: «мб логи есть в приложении, которыми я могу
//  поделиться, чтобы ты такие моменты лучше понимал не с моих слов?»). One plain-text file
//  anyone can read in a chat — which build this is, what the app said about itself this
//  launch, and every request of the last hours with its status and time — plus the full
//  Pulse store beside it for headers and bodies.
//
//  **No secrets.** The network store redacts credentials at capture (`NetworkDiagnostics`
//  sensitive headers, query items and JSON fields), the text file prints no header at all,
//  and every URL goes through `LogRedaction` once more. Works the same in Release.
//

import CoreData
import Foundation
import OSLog
import PiraticLogging
import Pulse

public enum LogExport {

  /// What the text file opens with: the build, the system, the device.
  public struct Header: Sendable {
    public var appName: String
    public var version: String
    public var build: String
    public var builtAt: Date?
    public var system: String

    public init(appName: String, version: String, build: String, builtAt: Date?, system: String) {
      self.appName = appName
      self.version = version
      self.build = build
      self.builtAt = builtAt
      self.system = system
    }
  }

  /// When this binary was built: the executable's own modification date, which the
  /// install keeps. The marketing version stays 1.0.1 for every build, so this is what
  /// tells one build from another.
  public static var builtAt: Date? {
    guard let url = Bundle.main.executableURL,
          let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
    return attributes[.modificationDate] as? Date
  }

  /// The text log and the Pulse store, in a fresh temporary folder, for a share sheet.
  /// `hours`: how far back the request list goes (the store keeps more).
  /// Off the main actor: reading and packing the network log froze the iPad for 0.7 s.
  @concurrent
  public static func makeFiles(header: Header, hours: Double = 6) async throws -> [URL] {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "piratic-log-\(Int(Date().timeIntervalSince1970))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let stamp = fileStamp.string(from: Date())

    let since = Date().addingTimeInterval(-hours * 3600)
    let subsystem = Bundle.main.bundleIdentifier ?? ""
    let messages = appMessages(subsystem: subsystem, since: since)
    let requests = await networkLines(since: since)

    var text = headerText(header)
    text += "\n== Сообщения приложения (этот запуск) ==\n"
    text += messages.isEmpty ? "(нет)\n" : messages.joined(separator: "\n") + "\n"
    text += "\n== Запросы за \(Int(hours)) ч ==\n"
    text += requests.isEmpty ? "(нет)\n" : requests.joined(separator: "\n") + "\n"

    let textURL = folder.appending(path: "piratic-log-\(stamp).txt")
    try Data(text.utf8).write(to: textURL)

    var files = [textURL]
    let pulseURL = folder.appending(path: "piratic-network-\(stamp).pulse")
    if (try? await PulseArchive.write(NetworkDiagnostics.store, to: pulseURL)) != nil {
      files.append(pulseURL)
    }
    return files
  }

  // MARK: - Pieces

  private static let fileStamp: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter
  }()

  /// Local time with milliseconds and the device's offset: comparable with server logs.
  private static let lineStamp: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS ZZZZZ"
    return formatter
  }()

  private static func timestamp(_ date: Date) -> String {
    lineStamp.string(from: date)
  }

  private static func headerText(_ header: Header) -> String {
    let lines = [
      "\(header.appName) \(header.version) (\(header.build))",
      "Собрано: \(header.builtAt.map(timestamp) ?? "?")",
      "Система: \(header.system)",
      "Часовой пояс: \(TimeZone.current.identifier)",
      "Журнал снят: \(timestamp(Date()))",
    ]
    return lines.joined(separator: "\n") + "\n"
  }

  /// The app's own os_log lines of this launch (the system keeps no older ones for a
  /// third-party reader), oldest first.
  private static func appMessages(subsystem: String, since: Date) -> [String] {
    guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
    let position = store.position(date: since)
    let predicate = NSPredicate(format: "subsystem == %@", subsystem)
    guard let entries = try? store.getEntries(at: position, matching: predicate) else { return [] }
    var lines: [String] = []
    for case let entry as OSLogEntryLog in entries {
      let level: String
      switch entry.level {
      case .error: level = "ERROR"
      case .fault: level = "FAULT"
      case .notice: level = "note"
      case .info: level = "info"
      case .debug: level = "debug"
      default: level = "-"
      }
      lines.append("\(timestamp(entry.date)) [\(entry.category)] \(level) \(entry.composedMessage)")
    }
    // A long session can say a lot; the newest lines are the ones asked about.
    return Array(lines.suffix(4000))
  }

  /// One line per request: time, duration, status (or error), method, URL, size. Failed
  /// answers carry the start of their body, where the server says why.
  private static func networkLines(since: Date) async -> [String] {
    let store = NetworkDiagnostics.store
    let context = store.newBackgroundContext()
    return await context.perform {
      let predicate = NSPredicate(format: "createdAt >= %@", since as NSDate)
      guard let tasks = try? store.tasks(predicate: predicate, context: context) else { return [] }
      return tasks.map(line(for:))
    }
  }

  private static func line(for task: NetworkTaskEntity) -> String {
    let status: String
    if task.errorCode != 0 {
      status = "ERR \(task.errorDomain ?? "") \(task.errorCode)"
    } else if task.statusCode > 0 {
      status = "\(task.statusCode)"
    } else {
      status = "…"
    }
    let milliseconds = Int((task.duration * 1000).rounded())
    let url = LogRedaction.redacted(task.url.flatMap(URL.init(string:)))
    var line = "\(timestamp(task.createdAt)) \(milliseconds) ms \(status) \(task.httpMethod ?? "GET") \(url) \(task.responseBodySize) B"
    if task.isFromCache { line += " (cache)" }
    if task.errorCode != 0 || task.statusCode >= 400 {
      if let error = task.errorDebugDescription, !error.isEmpty {
        line += "\n    \(error.prefix(300).replacingOccurrences(of: "\n", with: " "))"
      }
      if let data = task.responseBody?.data, let body = String(data: data.prefix(400), encoding: .utf8) {
        line += "\n    \(body.replacingOccurrences(of: "\n", with: " "))"
      }
    }
    return line
  }
}
