#if os(tvOS)
import AVKit
import SwiftUI

/// The TVUIKit rail is the only focus region. Its focused cell selects the full-size
/// image, so swipes and discrete presses use the same system paging and restoration.
public struct TVImageGallery: UIViewControllerRepresentable {
  private let items: [GalleryImage]
  private let initialIndex: Int
  private let title: String?

  public init(items: [GalleryImage], initialIndex: Int = 0, title: String?) {
    self.items = items
    self.initialIndex = initialIndex
    self.title = title
  }

  public func makeUIViewController(context: Context) -> UIViewController {
    GalleryController(items: items, initialIndex: initialIndex, title: title)
  }

  public func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

private final class GalleryController: UIViewController {
  private let items: [GalleryImage]
  private var index: Int
  private let picture = UIImageView()
  private let controls = UIView()
  private let visibility = CALayer()
  private let heading = UILabel()
  private let shade = CAGradientLayer()
  private var load: Task<Void, Never>?
  private var hide: Task<Void, Never>?

  init(items: [GalleryImage], initialIndex: Int, title: String?) {
    self.items = items
    index = items.indices.contains(initialIndex) ? initialIndex : 0
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    picture.contentMode = .scaleAspectFit
    picture.tintColor = .white
    view.addSubview(picture)
    view.addSubview(controls)
    visibility.backgroundColor = UIColor.white.cgColor
    controls.layer.mask = visibility
    shade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.85).cgColor]
    controls.layer.addSublayer(shade)
    heading.font = .preferredFont(forTextStyle: .callout)
    heading.adjustsFontForContentSizeCategory = true
    heading.textAlignment = .center
    heading.textColor = .white
    heading.accessibilityIdentifier = "piratic.viewer.page"
    controls.addSubview(heading)
    guard !items.isEmpty else { return }
    let tiles = items.enumerated().map { i, item in
      TVUIKitMediaItem(id: i, imageURL: item.thumbnail,
                       caption: item.isVideo ? String(localized: "Trailer") : "\(i + 1) / \(items.count)",
                       focusGlyph: item.isVideo ? .play : nil,
                       accessibilityID: "piratic.viewer.thumbnail.\(i)")
    }
    let rail = TVUIKitMediaItemRail(
      items: tiles, entryItemID: index, animatesEntryScroll: false,
      onSelect: { [weak self] i in self?.select(i) },
      onFocusedItem: { [weak self] i in self?.show(i) },
      fillsHeight: true, tileRun: .init(height: 106, spacing: 24, inset: 80)
    ).makeController()
    addChild(rail)
    controls.addSubview(rail.view)
    rail.didMove(toParent: self)
    show(index)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    picture.frame = view.bounds
    controls.frame = view.bounds
    visibility.frame = controls.bounds
    let bottom = view.safeAreaLayoutGuide.layoutFrame.maxY
    let captionHeight = ceil(heading.font.lineHeight)
    heading.frame = CGRect(x: 80, y: bottom - 160 - captionHeight,
                           width: max(0, view.bounds.width - 160), height: captionHeight)
    shade.frame = CGRect(x: 0, y: heading.frame.minY - 100, width: view.bounds.width,
                         height: view.bounds.maxY - heading.frame.minY + 100)
    children.first?.view.frame = CGRect(x: 0, y: bottom - 120, width: view.bounds.width, height: 120)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if items.isEmpty { dismiss(animated: true); return }
    showControls(true)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    hide?.cancel()
    if presentedViewController == nil { load?.cancel() }
  }

  private func show(_ i: Int) {
    showControls(true)
    guard i != index || load == nil else { return }
    load?.cancel()
    index = i
    let item = items[i]
    let name = item.isVideo ? String(localized: "Trailer") : title
    heading.text = [name, "\(i + 1) / \(items.count)"].compactMap { $0 }.joined(separator: "   ·   ")
    let url = item.isVideo ? item.previewURL : item.url
    let preview = url.flatMap { Artwork.cachedImage(for: $0) }
      ?? item.thumbnail.flatMap { Artwork.anyCachedImage(for: $0) }
    display(preview, fallback: item.isVideo ? "play.circle" : nil)
    GalleryImage.prefetch(items, around: i)
    load = Task { [weak self] in
      guard let url else { return }
      let original = try? await Artwork.image(for: url)
      guard !Task.isCancelled, let self, self.index == i else { return }
      if let original { self.display(original, fallback: nil) }
      else if preview == nil { self.display(nil, fallback: item.isVideo ? "play.circle" : "photo.badge.exclamationmark") }
    }
  }

  private func display(_ image: UIImage?, fallback: String?) {
    let next = image ?? fallback.flatMap { UIImage(systemName: $0) }
    guard picture.image !== next else { return }
    UIView.transition(with: picture, duration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18,
                      options: [.transitionCrossDissolve, .beginFromCurrentState]) {
      self.picture.contentMode = image == nil ? .center : .scaleAspectFit
      self.picture.image = next
    }
  }

  private func select(_ i: Int) {
    guard items[i].isVideo else {
      showControls(visibility.opacity == 0)
      return
    }
    guard presentedViewController == nil else { return }
    let player = AVPlayerViewController()
    player.player = AVPlayer(url: items[i].url)
    present(player, animated: true) { player.player?.play() }
  }

  private func showControls(_ visible: Bool) {
    hide?.cancel()
    // On tvOS 26.5 even controls.layer.opacity = 0 drops the focused cell. Fade
    // the mask so the collection keeps receiving the next remote gesture.
    let show = visible || UIAccessibility.isVoiceOverRunning
    visibility.opacity = show ? 1 : 0
    guard show, !UIAccessibility.isVoiceOverRunning else { return }
    hide = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      self?.showControls(false)
    }
  }
}

#Preview("TV gallery") {
  TVImageGallery(items: [10, 29, 42].map {
    GalleryImage(url: URL(string: "https://picsum.photos/id/\($0)/1600/900")!)
  }, title: "Gallery")
}
#endif
