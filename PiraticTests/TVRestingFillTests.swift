#if os(tvOS)
import SwiftUI
import UIKit
import XCTest
@testable import PiraticUI

/// Buttons without focus on a light page: a dark see-through fill, drawn; the system's own
/// look in dark. tvOS paints them white on white in light (2026-12-26).
///
/// The page is the light grey the Home banner's buttons stand on, not white: glass over white
/// has nothing left to lighten, and a fill it swallows on the banner passed there.
@MainActor
final class TVRestingFillTests: XCTestCase {
  private var window: UIWindow!

  override func setUp() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 600, height: 200)
    window.isUserInteractionEnabled = false  // nothing here takes focus
    window.rootViewController = UIViewController()
    window.isHidden = false
  }

  override func tearDown() async throws {
    window.isHidden = true
    window = nil
  }

  func testPillIsDarkOnALightPageFromTheFirstFrame() throws {
    let pill = TVPageChipView()
    pill.configure(chip: TVPageChip(id: "sort", title: "Type"))
    XCTAssertEqual(try fill(of: pill, .light), 0.9, accuracy: 0.03)
    // A new configuration (another sort picked) keeps it.
    pill.configure(chip: TVPageChip(id: "sort", title: "Year"))
    XCTAssertEqual(try fill(of: pill, .light), 0.9, accuracy: 0.03)
  }

  func testPillIsDenserUnderIncreaseContrast() throws {
    let pill = TVPageChipView()
    pill.configure(chip: TVPageChip(id: "sort", title: "Type"))
    XCTAssertEqual(try fill(of: pill, .light, contrast: .high), 0.75, accuracy: 0.03)
  }

  func testDarkIsTheSystemsAlsoAfterLight() throws {
    let system = UIButton(configuration: .bordered())
    system.configuration?.cornerStyle = .capsule
    system.configuration?.title = "Type"
    let wanted = try fill(of: system, .dark)

    let pill = TVPageChipView()
    pill.configure(chip: TVPageChip(id: "sort", title: "Type"))
    XCTAssertEqual(try fill(of: pill, .dark), wanted, accuracy: 0.03)
    _ = try fill(of: pill, .light)
    XCTAssertEqual(try fill(of: pill, .dark), wanted, accuracy: 0.03)
  }

  func testActiveFilterKeepsTheSystemsCapsule() throws {
    let pill = TVPageChipView()
    pill.configure(chip: TVPageChip(id: "sort", title: "Type", isActive: true))
    XCTAssertGreaterThan(try fill(of: pill, .light), 1.05)
  }

  func testGlassIsDarkInLightAndTheSystemsInDark() throws {
    let system = UIButton(configuration: .glass())
    system.configuration?.title = "Play"
    let wanted = try fill(of: system, .dark)
    let size = system.bounds.size

    let button = UIButton(configuration: .glass())
    button.configuration?.title = "Play"
    let resting = TVRestingFill(button)
    XCTAssertEqual(try fill(of: button, .light), 0.9, accuracy: 0.02)
    XCTAssertEqual(button.bounds.size, size, "the button must not change size with its fill")
    XCTAssertEqual(try fill(of: button, .light, contrast: .high), 0.75, accuracy: 0.02)
    XCTAssertEqual(try fill(of: button, .dark), wanted, accuracy: 0.03)
    XCTAssertEqual(button.bounds.size, size)
    withExtendedLifetime(resting) {}
  }

  /// The banner writes Play's title, resume bar and spinner whenever they come, also at rest.
  func testChangesMadeAtRestStayWhenTheGlassComesBack() throws {
    let button = UIButton(configuration: .glass())
    button.configuration?.title = "Play"
    let glass = button.configuration?.background
    let resting = TVRestingFill(button)
    _ = try fill(of: button, .light)
    XCTAssertEqual(button.configuration?.title, "Play")

    let bar = UIImage(systemName: "play.fill")
    button.configuration?.title = "Resume"
    button.configuration?.image = bar
    button.configuration?.contentInsets.leading = 41
    button.configuration?.showsActivityIndicator = true
    XCTAssertEqual(try fill(of: button, .light), 0.9, accuracy: 0.02)
    _ = try fill(of: button, .dark)

    let back = try XCTUnwrap(button.configuration)
    XCTAssertEqual(back.title, "Resume")
    XCTAssertEqual(back.image, bar)
    XCTAssertEqual(back.contentInsets.leading, 41)
    XCTAssertTrue(back.showsActivityIndicator)
    XCTAssertEqual(back.background, glass)
    XCTAssertNil(back.baseForegroundColor)
    withExtendedLifetime(resting) {}
  }

  /// The brightness beside the title, at half height: in light as a share of the page's just
  /// outside the button, in dark on a black page as it is.
  private func fill(of view: UIView, _ style: UIUserInterfaceStyle,
                    contrast: UIAccessibilityContrast = .normal) throws -> CGFloat {
    let page = try XCTUnwrap(window.rootViewController?.view)
    page.subviews.forEach { $0.removeFromSuperview() }
    window.overrideUserInterfaceStyle = style
    window.traitOverrides.accessibilityContrast = contrast
    page.backgroundColor = style == .light ? UIColor(white: 0.9, alpha: 1) : .black
    view.translatesAutoresizingMaskIntoConstraints = false
    page.addSubview(view)
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 60),
      view.topAnchor.constraint(equalTo: page.topAnchor, constant: 60),
    ])
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))

    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    let shot = XCTAttachment(image: image)
    shot.lifetime = .keepAlways
    add(shot)

    let frame = view.convert(view.bounds, to: window)
    let inside = try brightness(of: image, at: CGPoint(x: frame.minX + 14, y: frame.midY))
    guard style == .light else { return inside }
    return inside / (try brightness(of: image, at: CGPoint(x: frame.minX - 14, y: frame.midY)))
  }

  private func brightness(of image: UIImage, at point: CGPoint) throws -> CGFloat {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let crop = CGRect(x: point.x.rounded(), y: point.y.rounded(), width: 1, height: 1)
    context.draw(try XCTUnwrap(image.cgImage?.cropping(to: crop)), in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 3 / 255
  }
}
#endif
