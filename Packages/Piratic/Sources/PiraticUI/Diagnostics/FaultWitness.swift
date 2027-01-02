//
//  FaultWitness.swift
//  PiraticUI
//
//  Debug only: names the place of SwiftUI's nameless faults.
//
//  «glassEffect() tried to update multiple times per frame» and its kin say neither the view
//  nor the page, and their stacks hold only system frames. This reads the app's own log a few
//  seconds after each change of page, and for each burst writes one fault of its own — a fault, so that it stays in
//  sight when the console is filtered to faults: how many lines, which page was on screen, how
//  long after which step, and what our observers said in that moment.
//

import SwiftUI
#if DEBUG
import OSLog
#if canImport(UIKit)
import UIKit
#endif

/// What the app did and when. Written from views and models on any thread.
public enum AppTrail {
  struct Step: Equatable, Sendable {
    let date: Date
    let text: String
  }

  private struct Steps: Sendable {
    /// A page came or went, another tab.
    var places: [Step] = []
    /// What an observer saw: `onScrollVisibility`.
    var readings: [Step] = []
    var onPlace: (@Sendable () -> Void)?
  }

  private static let steps = OSAllocatedUnfairLock(initialState: Steps())

  static var places: [Step] { steps.withLock { $0.places } }
  static var readings: [Step] { steps.withLock { $0.readings } }

  static var onPlace: (@Sendable () -> Void)? {
    get { steps.withLock { $0.onPlace } }
    set { steps.withLock { $0.onPlace = newValue } }
  }

  public static func place(_ text: String) {
    steps.withLock { add(text, to: &$0.places, keeping: 40) }
    onPlace?()
  }

  static func reading(_ text: String) {
    steps.withLock { add(text, to: &$0.readings, keeping: 400) }
  }

  /// A route's or a place's case alone, without the title in it.
  public static func name(of value: some Any) -> String {
    "\(type(of: value)).\(Mirror(reflecting: value).children.first?.label ?? "\(value)")"
  }

  private static func add(_ text: String, to steps: inout [Step], keeping limit: Int) {
    steps.append(Step(date: .now, text: text))
    if steps.count > limit * 2 { steps.removeFirst(steps.count - limit) }
  }
}

@MainActor
public enum FaultWitness {
  struct Fault: Equatable, Sendable {
    let date: Date
    let text: String
  }

  private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "Witness")
  /// After a step: the burst it caused is in the log by then.
  private static let delay: Duration = .seconds(3)
  /// No more often than this: one look costs the system's log service about a second of CPU
  /// (measured 2027-01-02), though the app itself only waits for it.
  private static let pause: TimeInterval = 30
  private static var isOn = false
  private static var look: Task<Void, Never>?
  private static var since = Date.now

  public static func start() {
    guard !isOn, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
    isOn = true
    since = .now
    AppTrail.onPlace = { Task { @MainActor in lookSoon() } }
  }

  /// Only after a page or a tab changed, never at rest. A burst without a step (a scroll, a
  /// popup) is told at the next one, with its own time.
  private static func lookSoon() {
    guard look == nil else { return }
    look = Task(priority: .utility) {
      defer { look = nil }
      try? await Task.sleep(for: max(delay, .seconds(pause - Date.now.timeIntervalSince(since))))
      // The newest moment is left for the next look, so a burst is not cut in two.
      let until = Date.now.addingTimeInterval(-0.5)
      let found = await faults(from: since, to: until)
      since = until
      for burst in bursts(found) {
        let text = report(burst, places: AppTrail.places, readings: AppTrail.readings) + presentedNow
        logger.fault("\(text, privacy: .public)")
      }
    }
  }

  /// SwiftUI's own. Not UIKit's: the keyboard alone writes dozens as it opens.
  @concurrent
  private nonisolated static func faults(from start: Date, to end: Date) async -> [Fault] {
    guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
    let predicate = NSPredicate(format: "subsystem == %@", "com.apple.SwiftUI")
    guard let entries = try? store.getEntries(at: store.position(date: start), matching: predicate) else { return [] }
    return entries.compactMap { entry in
      guard let entry = entry as? OSLogEntryLog, entry.date >= start, entry.date < end,
            entry.level == .fault || entry.level == .error else { return nil }
      return Fault(date: entry.date, text: entry.composedMessage)
    }
  }

  /// The same words within half a second of one another are one burst. Numbers and addresses in
  /// them do not count.
  nonisolated static func bursts(_ faults: [Fault]) -> [[Fault]] {
    var bursts: [[Fault]] = []
    for fault in faults.sorted(by: { $0.date < $1.date }) {
      if let index = bursts.lastIndex(where: {
        kind($0[0].text) == kind(fault.text) && fault.date.timeIntervalSince($0[$0.count - 1].date) < 0.5
      }) {
        bursts[index].append(fault)
      } else {
        bursts.append([fault])
      }
    }
    return bursts
  }

  private nonisolated static func kind(_ text: String) -> String {
    String(text.prefix(60).filter { !$0.isNumber })
  }

  nonisolated static func report(_ burst: [Fault], places: [AppTrail.Step], readings: [AppTrail.Step]) -> String {
    guard let first = burst.first, let last = burst.last else { return "" }
    var lines = ["\(burst.count) × \(first.text.prefix(120)) at \(clock(first.date))"]
    let steps = places.filter { $0.date <= last.date }.suffix(4).reversed()
    lines += steps.map { "\(ago($0.date, before: first.date)) \($0.text)" }
    if steps.isEmpty { lines.append("no page noted before it") }
    lines += readings
      .filter { $0.date > first.date.addingTimeInterval(-0.05) && $0.date < last.date.addingTimeInterval(0.05) }
      .suffix(30)
      .map { "same moment: \($0.text)" }
    return lines.joined(separator: "\n  ")
  }

  /// The viewer's own clock, as the console beside it shows.
  nonisolated static func clock(_ date: Date) -> String {
    date.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
                             timeZone: .current, calendar: Calendar(identifier: .gregorian)))
  }

  private nonisolated static func ago(_ date: Date, before fault: Date) -> String {
    String(format: "%.2f s before:", fault.timeIntervalSince(date))
  }

  /// A sheet, a player, the share sheet: a few seconds late, so «now».
  private static var presentedNow: String {
#if canImport(UIKit)
    var names: [String] = []
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      var controller = scene.keyWindow?.rootViewController?.presentedViewController
      while let shown = controller {
        names.append(String(describing: type(of: shown)))
        controller = shown.presentedViewController
      }
    }
    return names.isEmpty ? "" : "\n  presented now: \(names.joined(separator: " › "))"
#else
    return ""
#endif
  }
}
#endif

public extension View {
  /// `onScrollVisibilityChange` that tells `FaultWitness` in Debug which one it was: SwiftUI's
  /// «onScrollVisibility action tried to update multiple times per frame» names no view.
  /// Release builds get the system's modifier and nothing else.
  func onScrollVisibility(
    threshold: Double,
    file: StaticString = #fileID,
    line: UInt = #line,
    action: @escaping (Bool) -> Void
  ) -> some View {
#if DEBUG
    onScrollVisibilityChange(threshold: threshold) { visible in
      AppTrail.reading("\(file):\(line) \(visible ? "came into view" : "left the view")")
      action(visible)
    }
#else
    onScrollVisibilityChange(threshold: threshold, action)
#endif
  }
}
