//
//  LiveBadge.swift
//  PiraticUI
//

import SwiftUI

/// LIVE on a programme that is broadcast live, everywhere the app says so: the same word in
/// every language, on a pink-red gradient as the system's own live badge (Sasha, 2026-12-26).
/// Not the player's LIVE, which says the picture is at the live edge.
public struct LiveBadge: View {
  public static let text = "LIVE"
  /// Top to bottom, the pink end first.
  static let colors = [Color(red: 1, green: 0.27, blue: 0.43), Color(red: 0.89, green: 0.05, blue: 0.24)]

  private let spoken: String

  /// - Parameter spoken: what VoiceOver says, in the app's language.
  public init(spoken: String) {
    self.spoken = spoken
  }

  public var body: some View {
    Text(verbatim: Self.text)
      .font(.caption2.weight(.heavy))
      .foregroundStyle(.white)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(LinearGradient(colors: Self.colors, startPoint: .top, endPoint: .bottom),
                  in: RoundedRectangle(cornerRadius: 5, style: .continuous))
      .accessibilityLabel(Text(verbatim: spoken))
  }
}
