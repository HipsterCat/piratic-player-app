//
//  NotificationViewController.swift
//  PiraticNotificationContent
//
//  A new-episode notification pressed and held, as Podcasts shows one (Sasha
//  2026-12-13): «Новая серия» over the series' name and its poster, then the episode —
//  or each of several — as a row that plays. Watch / Open / Download stay the system's buttons under it.
//
//  The target links UserNotificationsUI explicitly (OTHER_LDFLAGS): nothing here calls
//  into it, so the linker dropped it, the system could not find the extension's context
//  class and killed the process before `didReceive` — the empty black card (2026-12-16).
//

import PiraticUI
import SwiftUI
import UIKit
import UserNotifications
import UserNotificationsUI

final class NotificationViewController: UIViewController, UNNotificationContentExtension {
  private var host: UIHostingController<NewEpisodeCardView>?

  func didReceive(_ notification: UNNotification) {
    guard let card = NewEpisodeCard(userInfo: notification.request.content.userInfo) else { return }
    // The app's language for PiraticUI's formatters (`MediaLanguage.current` reads
    // `StoredLanguageCode.key` from standard defaults — the extension's own): «34 мин»,
    // not «34m» (2026-12-16).
    if let language = card.language {
      UserDefaults.standard.set(language, forKey: "selectedLanguage")
    }
    let view = NewEpisodeCardView(card: card) { [weak self] episode in
      self?.play(episode)
    }
    if let host {
      host.rootView = view
    } else {
      let host = UIHostingController(rootView: view)
      host.view.backgroundColor = .clear
      addChild(host)
      host.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        host.view.topAnchor.constraint(equalTo: self.view.topAnchor),
      ])
      host.didMove(toParent: self)
      self.host = host
    }
    fitHeight()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    fitHeight()
  }

  /// The card is as tall as its content at the width the system gives it.
  private func fitHeight() {
    guard let host, view.bounds.width > 0 else { return }
    let size = host.sizeThatFits(in: CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude))
    let wanted = CGSize(width: view.bounds.width, height: ceil(size.height))
    if preferredContentSize != wanted { preferredContentSize = wanted }
  }

  /// A row's play button: the app opens on that episode playing. Should the system not
  /// open the link (a cold start, which iOS 26 sometimes refuses an extension), the
  /// notification's own tap — the series' page — is the answer.
  private func play(_ episode: NewEpisodeCard.Episode) {
    guard let link = episode.link, let context = extensionContext else { return }
    Task {
      if await context.open(link) {
        context.dismissNotificationContentExtension()
      } else {
        context.performNotificationDefaultAction()
      }
    }
  }
}

// MARK: - Card

/// Our own rows, not a new design (Sasha 2026-12-13: «переиспользуй наши карточки…
/// как в загрузках»): Download's season header row — the series' poster, «НОВАЯ СЕРИЯ»
/// over the series' name — then a row per episode as in Download's episode list, its
/// still lit as a horizontal card under the pointer is (play circle, time chip), since
/// a tap on it plays. No synopsis.
struct NewEpisodeCardView: View {
  let card: NewEpisodeCard
  let play: (NewEpisodeCard.Episode) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PickerSheetRow(thumbURL: card.poster, thumb: .poster, eyebrow: card.header, title: card.series)
        .padding(.vertical, 8)
      // No dividers and no synopsis (Sasha 2026-12-16: «описание тут не надо,
      // разделитель лишний»): the poster row, then the episodes.
      ForEach(card.episodes, id: \.self) { episode in
        Button {
          play(episode)
        } label: {
          // The tall still Choose a Version plays from: the play circle and the time
          // chip need its height not to collide (they did at 54 pt).
          PickerSheetRow(thumbURL: episode.still, thumb: .playableStill,
                         eyebrow: episode.name == nil ? nil : episode.reference,
                         title: episode.name ?? episode.reference,
                         subtitle: card.day(of: episode),
                         playback: PickerSheetPlayback(durationSeconds: episode.durationSeconds,
                                                       progress: nil, isWatched: false))
            .environment(\.pickerSheetRowHighlighted, episode.link != nil)
            // The name wraps to its two lines instead of ending in «…» on the first.
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .disabled(episode.link == nil)
        .accessibilityHint(Text(card.play))
        .padding(.vertical, 8)
      }
      if let more = card.more {
        Text(more)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.vertical, 8)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
