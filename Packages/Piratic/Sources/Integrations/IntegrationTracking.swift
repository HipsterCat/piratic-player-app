//
//  IntegrationTracking.swift
//  Integrations
//
//  Settings › Integrations › Watch Tracking: the accounts told what the viewer watches.
//  Nothing comes back from any of them.
//

extension Integration {
  /// What a service takes, each with its switch.
  public struct Tracking: Sendable {
    let history: Switch
    let ratings: Switch?
    let bookmarks: Switch?
    /// «Watching now» goes with the history: one call (`TrackerScrobbler`) reports both.
    let reportsLive: Bool
    /// One line on what signing in gives, for a service not connected yet.
    let benefitKey: String

    init(history: Switch, ratings: Switch? = nil, bookmarks: Switch? = nil,
         reportsLive: Bool = false, benefitKey: String) {
      self.history = history
      self.ratings = ratings
      self.bookmarks = bookmarks
      self.reportsLive = reportsLive
      self.benefitKey = benefitKey
    }
  }

  public enum Tracked: String, CaseIterable, Identifiable, Sendable {
    case watchingNow, watched, ratings, bookmarks

    public var id: String { rawValue }

    public var titleKey: String {
      switch self {
      case .watchingNow: "Tracking.watchingNow"
      case .watched: "Tracking.watched"
      case .ratings: "Tracking.ratings"
      case .bookmarks: "Bookmarks"
      }
    }

    public var symbol: String {
      switch self {
      case .watchingNow: "play.fill"
      case .watched: "checkmark"
      case .ratings: "star.fill"
      case .bookmarks: "bookmark.fill"
      }
    }

    public var color: Palette {
      switch self {
      case .watchingNow: .blue
      case .watched: .green
      case .ratings: .yellow
      case .bookmarks: .orange
      }
    }

    public var trackers: [Integration] { Integration.trackers.filter { $0.trackingSwitch(self) != nil } }
  }

  /// The switch behind it; nil when the service isn't told that.
  public func trackingSwitch(_ tracked: Tracked) -> Switch? {
    switch tracked {
    case .watchingNow: tracking?.reportsLive == true ? tracking?.history : nil
    case .watched: tracking?.history
    case .ratings: tracking?.ratings
    case .bookmarks: tracking?.bookmarks
    }
  }

  /// Signed in, and not switched off.
  public func isTracking(_ tracked: Tracked) -> Bool {
    isConnected && trackingSwitch(tracked)?.isOn == true
  }

  /// What a tracker's page and Watch Tracking let the viewer switch.
  public var trackingSwitches: [Switch] {
    [tracking?.history, tracking?.ratings, tracking?.bookmarks].compactMap(\.self)
  }

  public var trackingBenefitKey: String { tracking?.benefitKey ?? aboutKey }
}

extension Integration.Switch {
  static func history(_ key: String, footer: String) -> Self {
    Self(key, title: "Integration_Trakt_ScrobbleToggle", footer: footer)
  }

  static func ratings(_ key: String, footer: String = "Tracking.ratings.footer") -> Self {
    Self(key, title: "Tracking.ratings.toggle", footer: footer)
  }
}
