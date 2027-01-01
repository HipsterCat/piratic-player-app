import Foundation

/// Language stamped on a worker image after redirect or on the durable URL:
/// `…/by/kinopub/{id}/{tag}/{kind}.ext`: **`ru`**, **`en`**, **`und`**, or another language's
/// own code (`zh`, `ko`: a title with no Russian or English logo gets its original one),
/// kept here as ``other``. Not BCP-47 (`en-US` is normalized to `en`). The same tag is returned in
/// **`Content-Language`** when the worker serves bytes from `/img/…/ru/logo.png` etc.
///
/// - **`und`**: no language on the picture (textless backdrops, language-neutral logos).
public enum WorkerArtworkLanguageTag: String, Sendable, Equatable, Hashable {
  case ru
  case en
  case und
  /// Lettered in a language that is neither Russian nor English.
  case other

  /// Whether the asset is textless / language-neutral (`und`).
  public var isTextless: Bool { self == .und }

  /// Strips a BCP-47 suffix (`en-US` → `en`); any other two- or three-letter code is
  /// ``other``, TMDB's «no language» codes are ``und``, anything else is no tag.
  public static func normalize(_ raw: String) -> WorkerArtworkLanguageTag? {
    let token = raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true)
      .first
      .map(String.init) ?? ""
    switch token {
    case "ru": return .ru
    case "en": return .en
    case "und", "xx", "zxx": return .und
    default:
      return (2...3).contains(token.count) && token.allSatisfy { ("a"..."z").contains($0) } ? .other : nil
    }
  }

  /// Reads the `{lang}` segment from a stamped worker URL
  /// (`/img/logo/by/kinopub/100564/ru/logo.png`).
  public static func parseStampedURL(_ url: URL) -> WorkerArtworkLanguageTag? {
    let parts = url.path.split(separator: "/").map(String.init)
    // img / {kind} / by / kinopub / {id} / {lang} / {file}
    guard parts.count == 7,
          parts[0] == "img",
          parts[2] == "by",
          parts[3] == "kinopub" else { return nil }
    return normalize(parts[5])
  }

  /// The bytes' own `Content-Language` first, then the stamped path on the final URL.
  ///
  /// The path names the language *asked* for; the header names what was served. They
  /// differ on a wide card's lower rungs: `/img/cover/…/ru/cover.jpg` that fell back to
  /// kino.pub's own wide file answers `Content-Language: und` (worker `proxyTitleArtwork`).
  /// Logos stamp both the same.
  public static func resolved(answeredURL: URL?, contentLanguageHeader: String?) -> WorkerArtworkLanguageTag? {
    if let header = contentLanguageHeader, let fromHeader = normalize(header) { return fromHeader }
    if let url = answeredURL, let fromPath = parseStampedURL(url) { return fromPath }
    return nil
  }
}
