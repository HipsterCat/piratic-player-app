//
//  KinoPubPlot.swift
//  KinoPubBackend
//
//  Кинопаб's descriptions are typed by hand: editors' notes in `<code>`, HTML entities, a few
//  `<b>` and `[b]`, links to other titles as bare addresses. Read once, where a title is
//  decoded (`MediaItem.init(from:)`), so no screen ever sees the markup. Counts and example ids:
//  piratic-watch `docs/player-app/providers/kinopub/descriptions.md`.
//

import Foundation
import PiraticMedia

/// What a description said besides the description itself.
public struct PlotExtras: Codable, Hashable, Sendable {
  /// An address in the text, with the words that stood beside it.
  public struct Link: Codable, Hashable, Sendable {
    public var title: String
    /// Another title on Кинопаб: its page in the app.
    public var itemID: Int?
    /// Any other site.
    public var url: URL?

    public init(title: String, itemID: Int? = nil, url: URL? = nil) {
      self.title = title
      self.itemID = itemID
      self.url = url
    }
  }

  /// The editors' notes about the copy: «3 сезон - перевод субтитрами!».
  public var notes: [String]
  public var links: [Link]

  public init(notes: [String] = [], links: [Link] = []) {
    self.notes = notes
    self.links = links
  }

  public var isEmpty: Bool { notes.isEmpty && links.isEmpty }
}

public struct KinoPubPlot: Equatable, Sendable {
  public let text: String
  public let extras: PlotExtras

  /// A text already read comes out the same: titles kept on disk pass here again.
  public init(_ raw: String) {
    var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    guard Self.markers.contains(where: { text.contains($0) }) else {
      self.text = text
      extras = PlotExtras()
      return
    }
    var extras = PlotExtras()
    text = Self.takeTaggedNotes(from: text, into: &extras)
    text = HTMLText.decodeEntities(Self.withoutMarkup(text))
    text = Self.takeTitleLinks(from: text, into: &extras)
    text = Self.takeUntaggedNote(from: text, into: &extras)
    text = text.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
      .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    // A description that is nothing but a note stays the description.
    if text.isEmpty, !extras.notes.isEmpty {
      text = extras.notes.joined(separator: "\n")
      extras.notes = []
    }
    self.text = text
    self.extras = extras
  }

  /// Nearly every description has none of these, and is passed through untouched.
  private static let markers = ["<", "[", "&", "**", "/item/view/", "нимание!", "НИМАНИЕ!", "ез перевода"]

  // MARK: Notes

  private static func takeTaggedNotes(from text: String, into extras: inout PlotExtras) -> String {
    var text = text
    while let range = text.range(of: #"<code>[\s\S]*?</code>"#, options: [.regularExpression, .caseInsensitive]) {
      var note = clean(String(text[range].dropFirst("<code>".count).dropLast("</code>".count)))
      var end = range.upperBound
      // «Порядок просмотра:» and its list, which stands after the tag.
      if note.hasSuffix(":") {
        note += "\n" + clean(String(text[end...]))
        end = text.endIndex
      }
      text.replaceSubrange(range.lowerBound..<end, with: "\n")
      if note.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil {
        if let url = URL(string: note), let host = url.host {
          extras.links.append(.init(title: host, url: url))
        }
      } else if !note.isEmpty {
        extras.notes.append(note)
      }
    }
    return text
  }

  /// The same note typed without the tag: the last paragraph, «Внимание! …» or «Без перевода».
  private static func takeUntaggedNote(from text: String, into extras: inout PlotExtras) -> String {
    let lines = text.components(separatedBy: "\n")
    guard let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return text }
    let start = lines.indices.first { index in
      guard index > first else { return false }
      let line = lines[index].trimmingCharacters(in: .whitespaces).lowercased()
      if line.hasPrefix("внимание!") { return true }
      return line.trimmingCharacters(in: CharacterSet(charactersIn: ".!")) == "без перевода"
        && lines[(index + 1)...].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    guard let start else { return text }
    let note = lines[start...].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard note.count <= 600 else { return text }
    extras.notes.append(note)
    return lines[..<start].joined(separator: "\n")
  }

  // MARK: Links

  /// «Название - https://kino.pub/item/view/82750», or the address first: the line leaves the
  /// text and becomes a link of those words.
  private static func takeTitleLinks(from text: String, into extras: inout PlotExtras) -> String {
    guard text.contains("/item/view/") else { return text }
    let address = #"https?://[^/\s]+/item/view/\d{1,9}[^\s]*"#
    var kept: [String] = []
    for line in text.components(separatedBy: "\n") {
      guard let range = line.range(of: address, options: [.regularExpression, .caseInsensitive]),
            let tail = line[range].range(of: "/item/view/"),
            let id = Int(line[tail.upperBound..<range.upperBound].prefix(while: \.isNumber)) else {
        kept.append(line)
        continue
      }
      let words = line.replacingCharacters(in: range, with: " ")
        .trimmingCharacters(in: CharacterSet(charactersIn: " \t-–—:"))
      if !words.isEmpty { extras.links.append(.init(title: words, itemID: id)) }
    }
    return kept.joined(separator: "\n")
  }

  // MARK: Markup

  /// Only tags known by name: «<...>», «[UNVRS]» and «A*******» are text.
  private static func withoutMarkup(_ text: String) -> String {
    var text = text.replacingOccurrences(of: #"<br\s*/?>|</p>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
    text = text.replacingOccurrences(of: #"</?(?:b|i|u|s|em|strong|p|span|div|font|a|code)(?:\s[^<>]*)?>"#, with: "",
                                     options: [.regularExpression, .caseInsensitive])
    let paired = #"\[(b|i|u|s|size|color|font|center|quote|url)(?:\s*=[^\]\n]*)?\]([\s\S]*?)\[/\1\]"#
    while text.range(of: paired, options: [.regularExpression, .caseInsensitive]) != nil {
      text = text.replacingOccurrences(of: paired, with: "$2", options: [.regularExpression, .caseInsensitive])
    }
    return text
      .replacingOccurrences(of: #"(?<![*\w])\*\*([^*\n]+)\*\*(?!\*)"#, with: "$1", options: .regularExpression)
      .replacingOccurrences(of: #"(?<=[»"”!.)])\*\*(?=\s|$)"#, with: "", options: .regularExpression)
  }

  private static func clean(_ text: String) -> String {
    HTMLText.decodeEntities(withoutMarkup(text)).components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
