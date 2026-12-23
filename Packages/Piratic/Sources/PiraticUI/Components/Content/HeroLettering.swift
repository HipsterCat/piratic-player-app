//
//  HeroLettering.swift
//  PiraticUI
//
//  Whether a wide picture has the title lettered in. The title page writes the name over
//  its picture, so a lettered one says it twice (Sasha, 2026-12-23: the poster instead).
//  Signs, shirts and instruments in a photo are small or out of focus: only big, readable
//  lettering counts.
//

import CoreGraphics
import Vision

enum HeroLettering {
  /// One line Vision read: its text, confidence and box as shares of the picture.
  struct Line {
    var text: String
    var confidence: Float
    var box: CGRect
  }

  /// A line shorter than this share of the picture's height is a sign, not the name.
  static let minimumLineHeight: CGFloat = 0.06
  /// What the big lines cover together, as a share of the picture. Measured 2026-12-24 on
  /// kino.pub's files: 0.037 and more on lettered ones it could read, at most 0.026 on 61 of
  /// 62 clean ones (the last has a big café sign behind the actor, 0.044).
  static let minimumArea: CGFloat = 0.03
  static let minimumLetters = 3
  static let minimumConfidence: Float = 0.3

  /// The second reading's width: decorative lettering Vision misses at one size it often
  /// reads at another («Большой завтрак» at 1200 px, «ДК СССР» at 3840).
  static let secondReadingWidth = 800

  /// About a tenth of a second, and seconds while the system first loads its model: off the
  /// main thread, once per file (`HeroStill` keeps the answer). Nil when Vision failed (seen
  /// while the model was first being compiled): that says nothing about the file.
  static func isLettered(_ image: CGImage) -> Bool? {
    guard let lines = lines(in: image) else { return nil }
    if isLettered(lines) { return true }
    guard image.width > secondReadingWidth, let small = scaled(image, toWidth: secondReadingWidth) else { return false }
    return self.lines(in: small).map(isLettered)
  }

  static func isLettered(_ lines: [Line]) -> Bool {
    let big = lines.filter {
      $0.confidence >= minimumConfidence
        && $0.box.height >= minimumLineHeight
        && $0.text.filter(\.isLetter).count >= minimumLetters
    }
    return big.reduce(0) { $0 + $1.box.width * $1.box.height } >= minimumArea
  }

  static func lines(in image: CGImage) -> [Line]? {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ru-RU", "en-US"]
    request.usesLanguageCorrection = false
    request.minimumTextHeight = Float(minimumLineHeight) * 0.75
    guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
    return (request.results ?? []).compactMap { observation in
      observation.topCandidates(1).first.map {
        Line(text: $0.string, confidence: $0.confidence, box: observation.boundingBox)
      }
    }
  }

  private static func scaled(_ image: CGImage, toWidth width: Int) -> CGImage? {
    let height = image.height * width / image.width
    guard height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
