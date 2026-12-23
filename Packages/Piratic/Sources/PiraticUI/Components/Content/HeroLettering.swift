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
  /// What the big lines cover together, as a share of the picture.
  static let minimumArea: CGFloat = 0.012
  static let minimumLetters = 3
  static let minimumConfidence: Float = 0.3

  /// Tens of milliseconds and more: off the main thread, once per file (`HeroStill` keeps
  /// the answer). False when Vision cannot run: the picture stays.
  static func isLettered(_ image: CGImage) -> Bool {
    isLettered(lines(in: image))
  }

  static func isLettered(_ lines: [Line]) -> Bool {
    let big = lines.filter {
      $0.confidence >= minimumConfidence
        && $0.box.height >= minimumLineHeight
        && $0.text.filter(\.isLetter).count >= minimumLetters
    }
    return big.reduce(0) { $0 + $1.box.width * $1.box.height } >= minimumArea
  }

  static func lines(in image: CGImage) -> [Line] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ru-RU", "en-US"]
    request.usesLanguageCorrection = false
    request.minimumTextHeight = Float(minimumLineHeight) * 0.75
    guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
    return (request.results ?? []).compactMap { observation in
      observation.topCandidates(1).first.map {
        Line(text: $0.string, confidence: $0.confidence, box: observation.boundingBox)
      }
    }
  }
}
