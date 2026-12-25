//
//  PersonInitials.swift
//  PiraticUI
//

import Foundation

/// A person's initials for the disc that stands in for a missing photo: the first letters of
/// the first and the last name.
///
/// Not `PersonNameComponentsFormatter`: parsing a name makes it load a language library, on
/// the main thread, while a cell of the cast row is being prepared. On an Apple TV run from
/// Xcode the app stood still there until the system killed it (2026-12-25).
enum PersonInitials {
  private static let suffixes: Set<String> = ["jr", "sr", "ii", "iii", "iv", "мл", "ст"]

  static func of(_ name: String) -> String {
    let words = name.split(whereSeparator: \.isWhitespace)
      .filter { $0.contains(where: \.isLetter) }
    // «Robert Downey Jr.» is RD. A name of nothing but such words keeps them.
    let names = words.filter { !suffixes.contains($0.filter(\.isLetter).lowercased()) }
    let used = names.isEmpty ? words : names
    guard let first = used.first else { return "" }
    let ends = used.count > 1 ? [first, used[used.count - 1]] : [first]
    return ends.compactMap { $0.first(where: \.isLetter) }.map(String.init).joined().uppercased()
  }
}
