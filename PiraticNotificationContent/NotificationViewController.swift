//
//  NotificationViewController.swift
//  PiraticNotificationContent
//
//  A new-episode notification pressed and held, as Podcasts shows one (Sasha
//  2026-12-13): «Новая серия» over the series' name and its poster, the episode's day,
//  name, synopsis and length; several episodes as a list, each with its own play button.
//  Watch / Open / Download stay the system's buttons under it.
//

import SwiftUI
import UIKit
import UserNotifications
import UserNotificationsUI

final class NotificationViewController: UIViewController, UNNotificationContentExtension {
  private var host: UIHostingController<NewEpisodeCardView>?

  func didReceive(_ notification: UNNotification) {
    let content = notification.request.content
    guard let card = NewEpisodeCard(userInfo: content.userInfo) else { return }
    let view = NewEpisodeCardView(card: card, poster: Self.image(content.attachments.first)) { [weak self] episode in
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
    context.open(link) { opened in
      DispatchQueue.main.async {
        if opened {
          context.dismissNotificationContentExtension()
        } else {
          context.performNotificationDefaultAction()
        }
      }
    }
  }

  /// The poster the app attached, read where the system keeps it.
  private static func image(_ attachment: UNNotificationAttachment?) -> UIImage? {
    guard let url = attachment?.url else { return nil }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return UIImage(contentsOfFile: url.path)
  }
}

// MARK: - Card

struct NewEpisodeCardView: View {
  let card: NewEpisodeCard
  let poster: UIImage?
  let play: (NewEpisodeCard.Episode) -> Void

  var body: some View {
    Group {
      if card.episodes.count == 1, let episode = card.episodes.first {
        single(episode)
      } else {
        list
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: One episode

  private func single(_ episode: NewEpisodeCard.Episode) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 0) {
          heading
          Text([card.day(of: episode), episode.name == nil ? nil : episode.reference]
            .compactMap { $0 }.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.top, 14)
          Text(episode.name ?? episode.reference)
            .font(.body)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        artwork
          .frame(width: 76)
      }
      .padding(16)
      if episode.overview != nil || episode.duration != nil {
        Divider()
        VStack(alignment: .leading, spacing: 12) {
          if let overview = episode.overview {
            Text(overview).font(.body)
          }
          if let duration = episode.duration {
            Text(duration).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        .padding(16)
      }
    }
  }

  // MARK: Several

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      heading
        .padding([.horizontal, .top], 16)
        .padding(.bottom, 8)
      ForEach(Array(card.episodes.enumerated()), id: \.element) { index, episode in
        if index > 0 { Divider().padding(.leading, 16 + 96 + 12) }
        row(episode)
      }
      if let more = card.more {
        Text(more)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 16)
          .padding(.top, 4)
      }
    }
    .padding(.bottom, 12)
  }

  private func row(_ episode: NewEpisodeCard.Episode) -> some View {
    HStack(spacing: 12) {
      AsyncImage(url: episode.still) { image in
        image.resizable().aspectRatio(contentMode: .fill)
      } placeholder: {
        Rectangle().fill(.quaternary)
      }
      .frame(width: 96, height: 54)
      .clipShape(.rect(cornerRadius: 6))
      VStack(alignment: .leading, spacing: 2) {
        Text(episode.name ?? episode.reference)
          .font(.body)
          .lineLimit(2)
        Text([episode.name == nil ? nil : episode.reference, episode.duration]
          .compactMap { $0 }.joined(separator: " · "))
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if episode.link != nil {
        Button {
          play(episode)
        } label: {
          Image(systemName: "play.fill")
            .font(.body)
            .foregroundStyle(.tint)
            .frame(width: 36, height: 36)
            .background(.fill.tertiary, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(card.play), \(episode.name ?? episode.reference)")
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  // MARK: Shared

  /// «Новая серия» over the series' name, in the tint, as Podcasts puts «From <show>».
  private var heading: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(card.header)
        .font(.title.bold())
      Text(card.series)
        .font(.body)
        .foregroundStyle(.tint)
    }
  }

  @ViewBuilder
  private var artwork: some View {
    Group {
      if let poster {
        Image(uiImage: poster).resizable().aspectRatio(contentMode: .fill)
      } else {
        AsyncImage(url: card.poster) { image in
          image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
          Rectangle().fill(.quaternary)
        }
      }
    }
    .aspectRatio(2 / 3, contentMode: .fit)
    .clipShape(.rect(cornerRadius: 6))
    .accessibilityHidden(true)
  }
}
