//
//  KinoPubBilingualTitle.swift
//  KinoPubBackend
//
//  kino.pub lists titles as `Localized / Original`. Only that spaced slash
//  separates languages — bare `/` appears inside names (`9/11`, dates, …).
//

import Foundation

enum KinoPubBilingualTitle {
  static let catalogSeparator = " / "

  static func parts(from fullTitle: String) -> (localized: String, original: String) {
    guard let range = fullTitle.range(of: catalogSeparator) else {
      let trimmed = fullTitle.trimmingCharacters(in: .whitespacesAndNewlines)
      return (trimmed, trimmed)
    }
    let localized = String(fullTitle[..<range.lowerBound])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let original = String(fullTitle[range.upperBound...])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (localized, original)
  }

  /// The card's name with our server's Russian one in it: one title has one name on every
  /// screen, whoever plays it. The original name stays the card's own. The whole name stays
  /// when the server's is not Russian and the card's is, and when the card says which copy it
  /// is («Аватар 3D», «Бегущий по лезвию (режиссёрская версия)»), which a title's name does not.
  static func named(_ own: String, russian: String?) -> String {
    let name = (russian ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let (localized, original) = parts(from: own)
    guard !name.isEmpty, name != localized, !name.contains(catalogSeparator) else { return own }
    if isCyrillic(localized), !isCyrillic(name) { return own }
    for mark in ["3D", "(", "["] where localized.contains(mark) && !name.contains(mark) { return own }
    if hasSeparateOriginal(own) || !isCyrillic(localized), !original.isEmpty, original != name {
      return name + catalogSeparator + original
    }
    return name
  }

  private static func isCyrillic(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
  }

  static func hasSeparateOriginal(_ fullTitle: String) -> Bool {
    fullTitle.contains(catalogSeparator)
  }
}
