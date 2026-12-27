//
//  PreviewArt.swift
//  PiraticUI
//
//  Pictures for previews, drawn on the spot and handed over as `file://` links, so a
//  preview goes through the real `Artwork` pipeline with no network and looks the same
//  on every run.
//

#if DEBUG
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PreviewArt {
  /// A 2:3 cover with the name lettered on it, as real covers have.
  static func poster(_ name: String, hue: Double) -> URL {
    file(name, hue: hue, size: CGSize(width: 480, height: 720), lettering: name)
  }

  /// A textless 16:9 picture. `scene` varies it: an episode's still differs from the cover.
  static func wide(_ name: String, hue: Double, scene: Int = 0) -> URL {
    file("\(name)-wide-\(scene)", hue: hue, size: CGSize(width: 1280, height: 720), scene: scene)
  }

  private static let folder: URL = {
    // The number goes up when the drawing changes: pictures are cached by address.
    let folder = FileManager.default.temporaryDirectory.appending(path: "PiraticPreviewArt-1", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }()

  private static func file(_ name: String, hue: Double, size: CGSize, scene: Int = 0, lettering: String? = nil) -> URL {
    let shape = size.width > size.height ? "wide" : "poster"
    let url = folder.appending(path: "\(shape)-\(name.replacingOccurrences(of: "/", with: "-")).png")
    guard !FileManager.default.fileExists(atPath: url.path),
          let image = draw(hue: hue, size: size, scene: scene, lettering: lettering) else { return url }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return url }
    CGImageDestinationAddImage(destination, image, nil)
    if CGImageDestinationFinalize(destination) { try? (data as Data).write(to: url, options: .atomic) }
    return url
  }

  /// A sky, a sun and two ridges: something with a bright and a dark side, to judge
  /// lettering and badges over.
  private static func draw(hue: Double, size: CGSize, scene: Int, lettering: String?) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let sky = [color(hue, 0.75, 0.30), color(hue + 0.09, 0.55, 0.92)] as CFArray
    if let gradient = CGGradient(colorsSpace: space, colors: sky, locations: [0, 1]) {
      context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: .zero, options: [])
    }

    let step = CGFloat(scene % 5)
    let radius = min(size.width, size.height) * (0.16 + 0.02 * step)
    let sun = CGPoint(x: size.width * (0.72 - 0.11 * step), y: size.height * (0.52 + 0.04 * step))
    context.setFillColor(color(hue + 0.12, 0.25, 1))
    context.fillEllipse(in: CGRect(x: sun.x - radius, y: sun.y - radius, width: radius * 2, height: radius * 2))

    for (index, height) in [0.40, 0.24].enumerated() {
      let ridge = CGMutablePath()
      ridge.move(to: .zero)
      for x in stride(from: CGFloat(0), through: size.width, by: 8) {
        let phase = Double(x / size.width) * 7 + Double(scene) * 1.3 + Double(index) * 2
        ridge.addLine(to: CGPoint(x: x, y: size.height * (height + 0.05 * sin(phase) + 0.025 * sin(phase * 2.7))))
      }
      ridge.addLine(to: CGPoint(x: size.width, y: 0))
      ridge.closeSubpath()
      context.addPath(ridge)
      context.setFillColor(color(hue, 0.7, index == 0 ? 0.34 : 0.16))
      context.fillPath()
    }

    if let lettering { letter(lettering, in: context, size: size) }
    return context.makeImage()
  }

  private static func letter(_ text: String, in context: CGContext, size: CGSize) {
    let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size.width * 0.12, nil)
    let string = NSAttributedString(string: text.uppercased(), attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    ])
    let margin = size.width * 0.08
    let box = CGRect(x: margin, y: margin, width: size.width - margin * 2, height: size.height * 0.36)
    let setter = CTFramesetterCreateWithAttributedString(string)
    let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)
    CTFrameDraw(frame, context)
  }

  private static func color(_ hue: Double, _ saturation: Double, _ brightness: Double) -> CGColor {
    let position = (hue - hue.rounded(.down)) * 6
    func channel(_ offset: Double) -> Double {
      let k = (offset + position).truncatingRemainder(dividingBy: 6)
      return brightness * (1 - saturation * max(0, min(k, 4 - k, 1)))
    }
    return CGColor(red: channel(5), green: channel(3), blue: channel(1), alpha: 1)
  }
}
#endif
