//
//  SingleVoiceStream.swift
//
//  Кинопаб's `hls` link: one quality with one dub, and the dub is a number in the link.
//

import Foundation

/// **Every dub out of a link that carries one.** `…/master-v1a1.m3u8` is the last link the
/// player tries (`KinoPubDelivery.chain`), and it played the first dub whatever the viewer
/// watches. The number after `a` is the API row's `index`, and the same folder holds the
/// picture alone (`index-v1`) and every dub alone (`index-aN`), the very playlists `hls4`
/// is made of (checked on live links, 2027-01-01; piratic-watch
/// docs/player-app/providers/kinopub/hls.md). So the one-dub master can be written out as a
/// full one, and the system's Audio menu works as it does on the main link.
public enum SingleVoiceStream {

  /// `master-v1aN.m3u8`, with or without a query.
  public static func isLink(_ url: URL) -> Bool {
    url.lastPathComponent.range(of: #"^master-v\d+a\d+\.m3u8$"#, options: .regularExpression) != nil
  }

  /// The same link with dub `index`. Any other link, or a number that can't be a row's, comes
  /// back as it was: a number past the last dub answers 200 with a silent picture.
  public static func link(_ url: URL, audio index: Int?) -> URL {
    guard let index, index > 0, isLink(url) else { return url }
    let voiced = url.absoluteString.replacingOccurrences(
      of: #"(/master-v\d+)a\d+(\.m3u8)(?=$|[?#])"#, with: "$1a\(index)$2", options: .regularExpression)
    return URL(string: voiced) ?? url
  }

  /// The master names a sound codec. One asked for with a number the file lacks names none.
  public static func hasSound(_ master: String) -> Bool {
    ["mp4a", "ac-3", "ec-3"].contains { master.contains($0) }
  }

  /// The one-dub master with every row of `tracks` as a rendition of its own, named and
  /// numbered as `hls4` names them, so the relabel and the dub choice read both alike. Nil
  /// when there is nothing to add or the playlist is not of the known shape.
  public static func master(_ playlist: String, listing tracks: [AudioTrackInfo]) -> String? {
    let rows = tracks.filter { $0.index > 0 }
    guard rows.count > 1, rows.count == tracks.count, Set(rows.map(\.index)).count == rows.count else { return nil }
    let muxed = #"(index-v\d+)-a\d+(\.m3u8)"#
    var media: [String] = []
    var body: [String] = []
    var streams = 0
    var awaitsURI = false
    for line in playlist.components(separatedBy: .newlines) {
      if line.hasPrefix("#EXT-X-STREAM-INF:") {
        guard !line.contains("AUDIO=\"") else { return nil }
        streams += 1
        awaitsURI = true
        // As `hls4` says it, AC-3 rows or not.
        let codecs = line.replacingOccurrences(of: #"(mp4a\.[0-9A-Za-z.]+|ac-3|ec-3)"#, with: "mp4a.40.2",
                                               options: .regularExpression)
        body.append(codecs + ",AUDIO=\"\(groupID(streams))\"")
      } else if awaitsURI, !line.isEmpty, !line.hasPrefix("#") {
        awaitsURI = false
        guard line.range(of: muxed, options: .regularExpression) != nil else { return nil }
        for row in rows {
          let uri = line.replacingOccurrences(of: #"index-v\d+-a\d+(\.m3u8)"#, with: "index-a\(row.index)$1",
                                              options: .regularExpression)
          media.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"\(groupID(streams))\",NAME=\"\(name(of: row))\""
                       + language(of: row) + ",DEFAULT=\(row == rows[0] ? "YES" : "NO"),URI=\"\(uri)\"")
        }
        body.append(line.replacingOccurrences(of: muxed, with: "$1$2", options: .regularExpression))
      } else {
        body.append(line)
      }
    }
    guard streams > 0, !awaitsURI, let head = body.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) else { return nil }
    body.insert(contentsOf: media, at: head + 1)
    return body.joined(separator: "\n")
  }

  private static func groupID(_ stream: Int) -> String { "audio\(stream)" }

  /// `NN. Kind. Studio (LANG)`, the CDN's own pattern.
  private static func name(of row: AudioTrackInfo) -> String {
    let words = [String(format: "%02d", row.index), row.typeTitle, row.authorTitle]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
    let language = row.lang.isEmpty ? "" : " (\(row.lang.uppercased()))"
    let codec = row.isDolbyDigital ? " AC3" : ""
    return (words + language + codec).replacingOccurrences(of: "\"", with: "'")
  }

  private static func language(of row: AudioTrackInfo) -> String {
    row.lang.isEmpty ? "" : ",LANGUAGE=\"\(row.lang)\""
  }
}
