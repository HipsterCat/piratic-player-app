import Foundation

// Stands in for Apple's `OSLog` when the logic modules are built on Linux
// (`tools/linux-tests.sh`): only what they call. Nothing is written or measured.

public struct Logger: Sendable {
  public init() {}
  public init(subsystem: String, category: String) {}

  public func debug(_ message: OSLogMessage) {}
  public func info(_ message: OSLogMessage) {}
  public func notice(_ message: OSLogMessage) {}
  public func warning(_ message: OSLogMessage) {}
  public func error(_ message: OSLogMessage) {}
  public func fault(_ message: OSLogMessage) {}
}

public struct OSLogMessage: ExpressibleByStringInterpolation, Sendable {
  public init(stringLiteral value: String) {}
  public init(stringInterpolation: StringInterpolation) {}

  public struct Privacy: Sendable {
    public static let `public` = Privacy()
    public static let `private` = Privacy()
    public static let auto = Privacy()
  }

  public struct StringInterpolation: StringInterpolationProtocol {
    public init(literalCapacity: Int, interpolationCount: Int) {}
    public mutating func appendLiteral(_ literal: String) {}
    public mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, privacy: Privacy = .auto) {}
  }
}

public struct OSSignpostID: Sendable {}

public struct OSSignpostIntervalState: Sendable {}

public struct OSSignposter: Sendable {
  public init(subsystem: String, category: String) {}
  public var isEnabled: Bool { false }
  public func makeSignpostID() -> OSSignpostID { OSSignpostID() }
  public func beginInterval(_ name: StaticString, id: OSSignpostID) -> OSSignpostIntervalState { .init() }
  public func beginInterval(_ name: StaticString, id: OSSignpostID,
                            _ message: OSLogMessage) -> OSSignpostIntervalState { .init() }
  public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState) {}
  public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState, _ message: OSLogMessage) {}
  public func emitEvent(_ name: StaticString, id: OSSignpostID) {}
  public func emitEvent(_ name: StaticString, id: OSSignpostID, _ message: OSLogMessage) {}
}
