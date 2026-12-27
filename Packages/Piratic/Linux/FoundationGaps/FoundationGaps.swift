// What Apple's Foundation has and the Linux one lacks or keeps in another module. Imported
// into every file of the logic modules by `Package.swift`.
@_exported import FoundationNetworking
@_exported import FoundationXML
import Compression
import Foundation

public extension URL {
  static var applicationSupportDirectory: URL { folder(.applicationSupportDirectory) }
  static var cachesDirectory: URL { folder(.cachesDirectory) }

  private static func folder(_ directory: FileManager.SearchPathDirectory) -> URL {
    FileManager.default.urls(for: directory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
  }
}

public extension Bundle {
  /// This bundle's strings in one language. A String Catalog that Xcode has not compiled has no
  /// `<language>.lproj` to open, so one is made in the temporary folder, holding the catalog.
  func strings(in language: String) -> Bundle? {
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "\(ProcessInfo.processInfo.processIdentifier)-\(bundleURL.lastPathComponent)/\(language).lproj")
    let copy = folder.appending(path: "Localizable.xcstrings")
    if !FileManager.default.fileExists(atPath: copy.path) {
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try? Data(contentsOf: bundleURL.appending(path: "Localizable.xcstrings")).write(to: copy, options: .atomic)
    }
    return Bundle(path: folder.path)
  }
}

/// Text from a String Catalog. Xcode compiles the catalog; here it is read as it is, in the
/// language of the `<language>.lproj` it lies in, else in English.
public extension String {
  struct LocalizationValue: ExpressibleByStringInterpolation {
    let key: String
    let arguments: [String]

    public init(stringLiteral value: String) { (key, arguments) = (value, []) }
    public init(stringInterpolation: StringInterpolation) {
      (key, arguments) = (stringInterpolation.key, stringInterpolation.arguments)
    }

    public struct StringInterpolation: StringInterpolationProtocol {
      var key = ""
      var arguments: [String] = []
      public init(literalCapacity: Int, interpolationCount: Int) {}
      public mutating func appendLiteral(_ literal: String) { key += literal }
      public mutating func appendInterpolation(_ value: String) {
        key += "%@"
        arguments.append(value)
      }
    }
  }

  init(localized value: LocalizationValue, bundle: Bundle? = nil) {
    var text = StringCatalog.text(value.key, bundle: bundle ?? .main)
    for argument in value.arguments {
      guard let place = text.range(of: "%@") else { break }
      text.replaceSubrange(place, with: argument)
    }
    self = text
  }
}

private struct StringCatalog: Decodable {
  struct Entry: Decodable { let localizations: [String: Localization]? }
  struct Localization: Decodable { let stringUnit: Unit? }
  struct Unit: Decodable { let value: String }
  let strings: [String: Entry]

  static func text(_ key: String, bundle: Bundle) -> String {
    let file = bundle.bundleURL.appending(path: "Localizable.xcstrings")
    guard let data = try? Data(contentsOf: file),
          let catalog = try? JSONDecoder().decode(StringCatalog.self, from: data) else { return key }
    let language = bundle.bundleURL.pathExtension == "lproj"
      ? bundle.bundleURL.deletingPathExtension().lastPathComponent : "en"
    return catalog.strings[key]?.localizations?[language]?.stringUnit?.value ?? key
  }
}

/// Only the way it is used: `1:02:03`, `2:05`.
public final class DateComponentsFormatter {
  public enum UnitsStyle { case positional }
  public var unitsStyle = UnitsStyle.positional
  public init() {}
  public func string(from interval: TimeInterval) -> String? {
    let total = Int(interval)
    let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
    let tail = String(format: "%02d", seconds)
    if hours > 0 { return "\(hours):" + String(format: "%02d", minutes) + ":" + tail }
    return minutes > 0 ? "\(minutes):" + tail : "\(seconds)"
  }
}

public extension URLSession {
  /// The body's bytes as they come. Here the body is read whole first: only
  /// tests run on this, and none of them asks a real server.
  struct AsyncBytes: Sendable {
    public struct Task: Sendable { public func cancel() {} }
    public let task = Task()
  }

  func bytes(for request: URLRequest) async throws -> (AsyncBytes, URLResponse) {
    (AsyncBytes(), try await data(for: request).1)
  }
}

public enum FilterOperation { case decompress }
public enum FilterAlgorithm { case zlib }

/// Compression's stream filter, only as it is used: raw deflate, inflated piece by piece.
public final class OutputFilter {
  public struct Failure: Error {}
  private let state: UnsafeMutableRawPointer
  private let output: (Data?) throws -> Void

  public init(_ operation: FilterOperation, using algorithm: FilterAlgorithm,
              writingTo output: @escaping (Data?) throws -> Void) throws {
    guard let state = piratic_inflate_start() else { throw Failure() }
    self.state = state
    self.output = output
  }

  deinit { piratic_inflate_end(state) }

  public func write(_ data: Data) throws {
    var rest = [UInt8](data)
    var room = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      var left = rest.count
      let written = piratic_inflate(state, rest, &left, &room, room.count)
      guard written >= 0 else { throw Failure() }
      if written > 0 { try output(Data(room[..<written])) }
      rest = Array(rest.suffix(left))
      if rest.isEmpty, written < room.count { return }
    }
  }

  public func finalize() throws { try output(nil) }
}
