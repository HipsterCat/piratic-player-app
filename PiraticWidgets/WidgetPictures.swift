//
//  WidgetPictures.swift
//  PiraticWidgets
//

import CryptoKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The covers a widget draws, made small before they are drawn (an extension has about 30 MB)
/// and kept beside the feed, so a widget redrawn offline still has them.
enum WidgetPictures {
  /// As many as the widest widget shows at once, across both kinds.
  private static let kept = 24

  static func load(_ urls: [URL], pixels: Int) async -> [URL: Data] {
    await withTaskGroup(of: (URL, Data?).self) { group in
      for url in Set(urls) { group.addTask { (url, await picture(url, pixels: pixels)) } }
      var found: [URL: Data] = [:]
      for await (url, data) in group { found[url] = data }
      return found
    }
  }

  static func image(_ data: Data) -> Image? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return Image(decorative: image, scale: 1)
  }

  private static func picture(_ url: URL, pixels: Int) async -> Data? {
    let file = file(for: url, pixels: pixels)
    if let file, let data = try? Data(contentsOf: file) {
      try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
      return data
    }
    guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10)),
          (response as? HTTPURLResponse)?.statusCode == 200, let small = shrunk(data, pixels: pixels) else { return nil }
    if let file {
      try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? small.write(to: file, options: .atomic)
      dropOldest(in: file.deletingLastPathComponent())
    }
    return small
  }

  private static func file(for url: URL, pixels: Int) -> URL? {
    let name = SHA256.hash(data: Data("\(pixels) \(url.absoluteString)".utf8)).map { String(format: "%02x", $0) }.joined()
    return WidgetFeed.folder?.appending(path: "Pictures/\(name).jpg")
  }

  private static func shrunk(_ data: Data, pixels: Int) -> Data? {
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: pixels]
    let out = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(target) ? out as Data : nil
  }

  private static func dropOldest(in folder: URL) {
    let files = (try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    guard files.count > kept else { return }
    func date(_ file: URL) -> Date {
      (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
    for file in files.sorted(by: { date($0) > date($1) }).dropFirst(kept) { try? FileManager.default.removeItem(at: file) }
  }
}
