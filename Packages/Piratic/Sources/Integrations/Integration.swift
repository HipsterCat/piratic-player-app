//
//  Integration.swift
//  Integrations
//
//  An outside service in Settings › Integrations, described by itself: one file per service
//  in `Services/`, and its line in `Integration.allCases`. Wording is keys of the app's
//  strings, colours and marks are names: no UI here. What a service says about itself reaches
//  the settings of every platform, search, Watch Tracking and iCloud sync from this one place.
//

import Foundation
import PiraticMetadata

/// An outside source of metadata or sync.
public struct Integration: Sendable, Identifiable {
  public let id: String
  /// Looked up in the app's strings. A brand that isn't there stays as its owner writes it.
  public let nameKey: String
  /// The page's explanation: where the data comes from and what it is used for.
  public let aboutKey: String
  /// What the "?" beside Connect explains: how to get a key, or how signing in works.
  public let helpKey: String
  /// The source's own site.
  public let website: URL
  public let icon: Icon
  /// What the source brings to the title page, one row each on its page.
  public let provides: [Provided]
  public let notes: [Note]
  /// Listed under Details › Sources.
  public let isDetailsSource: Bool
  /// Wired into the app. One listed ahead of time has its place, wording and links; its page
  /// says it is coming.
  public let isSupported: Bool
  /// Its data on the title page or in the player can be switched off here.
  public let dataSwitch: Switch?
  /// The skip times it answers for in the player.
  public let skipTimes: MetadataSourceID?
  public let connection: Connection
  /// What it is told about the viewer's watching.
  public let tracking: Tracking?

  let worksWithoutViewer: Bool
  let clientIDInfoKey: String?

  /// - Parameters:
  ///   - worksByDefault: works without anything from the viewer.
  ///   - clientIDInfoKey: the app's own Client ID in Info.plist, without which it works only
  ///     for a viewer who connects.
  init(id: String, nameKey: String, aboutKey: String, helpKey: String, website: StaticString, icon: Icon,
       provides: [Provided] = [], notes: [Note] = [],
       worksByDefault: Bool = true, clientIDInfoKey: String? = nil,
       isDetailsSource: Bool = true, isSupported: Bool = true,
       dataSwitch: Switch? = nil, skipTimes: MetadataSourceID? = nil,
       connection: Connection = .builtIn, tracking: Tracking? = nil) {
    self.id = id
    self.nameKey = nameKey
    self.aboutKey = aboutKey
    self.helpKey = helpKey
    self.website = URL(string: "\(website)")!
    self.icon = icon
    self.provides = provides
    self.notes = notes
    self.worksWithoutViewer = worksByDefault
    self.clientIDInfoKey = clientIDInfoKey
    self.isDetailsSource = isDetailsSource
    self.isSupported = isSupported
    self.dataSwitch = dataSwitch
    self.skipTimes = skipTimes
    self.connection = connection
    self.tracking = tracking
  }

  /// The site's address as plain text, where a link cannot be opened (tvOS).
  public var host: String {
    website.host()?.replacingOccurrences(of: "www.", with: "") ?? website.absoluteString
  }
}

/// A service is its id: `==`, and `case .plex` in a `switch`.
extension Integration: Hashable {
  public static func == (lhs: Integration, rhs: Integration) -> Bool { lhs.id == rhs.id }
  public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - What a service says

extension Integration {
  /// A named colour of the system's palette.
  public enum Palette: String, Sendable {
    case blue, gray, green, indigo, orange, pink, purple, red, teal, yellow
  }

  /// The service's mark in PiraticUI's `ratings/` catalog (Sasha's set, 2026-11-09). A service
  /// with no mark is drawn as Settings draws its panes: a symbol on the brand colour. Never an
  /// invented logo or acronym.
  public struct Icon: Sendable {
    public let mark: String?
    public let symbol: String
    public let red: Double
    public let green: Double
    public let blue: Double

    init(mark: String? = nil, symbol: String = "puzzlepiece.extension.fill",
         red: Double, green: Double, blue: Double) {
      self.mark = mark
      self.symbol = symbol
      self.red = red
      self.green = green
      self.blue = blue
    }
  }

  /// One thing the source brings, with the mark of the score it relays or a symbol.
  public struct Provided: Sendable, Hashable {
    public let titleKey: String
    public let mark: String?
    public let symbol: String
    public let color: Palette

    init(_ titleKey: String, mark: String) {
      self.titleKey = titleKey
      self.mark = mark
      self.symbol = "circle.fill"
      self.color = .gray
    }

    init(_ titleKey: String, symbol: String, _ color: Palette) {
      self.titleKey = titleKey
      self.mark = nil
      self.symbol = symbol
      self.color = color
    }
  }

  /// A fact that rides on the source's page without a page of its own.
  public struct Note: Sendable, Hashable {
    public let titleKey: String
    public let textKey: String

    static func attribution(_ textKey: String) -> Note { Note(titleKey: "Attribution", textKey: textKey) }
  }

  /// A switch in Settings: on until the viewer turns it off, unless it says otherwise.
  public struct Switch: Sendable, Hashable, Identifiable {
    /// UserDefaults. No dots: TVSettingKit reads one as a path.
    public let key: String
    public let titleKey: String
    public let footerKey: String
    public let isOnByDefault: Bool
    public var id: String { key }

    init(_ key: String, title: String, footer: String, isOnByDefault: Bool = true) {
      self.key = key
      self.titleKey = title
      self.footerKey = footer
      self.isOnByDefault = isOnByDefault
    }

    public var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? isOnByDefault }
  }
}

// MARK: - Connecting

extension Integration {
  /// How the viewer connects their own access.
  public enum Connection: Sendable {
    /// Nothing to connect: the source works through our worker.
    case builtIn
    /// The viewer's own API key, entered in an alert and checked before it is kept.
    case key(KeyEntry)
    case account(Account)
  }

  public struct KeyEntry: Sendable {
    public let keychainService: String
    /// UserDefaults: the stored key passed a check.
    public let validatedKey: String
    /// UserDefaults: the viewer's switch beside the key. A key switched off stays stored.
    public let enabledKey: String
    /// Where a key is issued.
    public let page: URL
    public let promptKey: String
    /// An account may go with the key.
    public let takesLogin: Bool
    public let rejectedKey: String
    /// The answer that means a real key whose quota for today is used up.
    public let quotaStatus: Int?
    public let check: Check

    /// How a key is told to work.
    public enum Check: Sendable {
      /// One cheap call that only a working key answers.
      case request(@Sendable (_ key: String) -> (url: URL, headers: [String: String]))
      /// The subtitle service's own client asks.
      case subtitles(ExternalSubtitleProviderID)
    }

    init(keychainService: String, validatedKey: String, enabledKey: String, page: StaticString, promptKey: String,
         takesLogin: Bool = false, rejectedKey: String = "That key was rejected — check it and try again.",
         quotaStatus: Int? = nil, check: Check) {
      self.keychainService = keychainService
      self.validatedKey = validatedKey
      self.enabledKey = enabledKey
      self.page = URL(string: "\(page)")!
      self.promptKey = promptKey
      self.takesLogin = takesLogin
      self.rejectedKey = rejectedKey
      self.quotaStatus = quotaStatus
      self.check = check
    }
  }

  /// An account of the viewer's. The sign-in itself is the app's (`Integration.account`).
  public struct Account: Sendable {
    public enum SignIn: Sendable {
      /// A code of so many characters, entered on the service's site.
      case code(length: Int)
      /// A token pasted from the service's page.
      case token(page: URL, promptKey: String)
    }

    /// UserDefaults: the account's name, or for a token, which carries none, that it is there.
    public let storageKey: String
    public let signIn: SignIn
    /// The sign-in page's own title; nil says «Sign in to …».
    public let titleKey: String?
    public let signOutKey: String

    static func code(_ storageKey: String, length: Int, titleKey: String? = nil) -> Account {
      Account(storageKey: storageKey, signIn: .code(length: length), titleKey: titleKey,
              signOutKey: "Integration_SignOut_Message")
    }

    static func token(_ storageKey: String, page: StaticString, promptKey: String, signOutKey: String) -> Account {
      Account(storageKey: storageKey, signIn: .token(page: URL(string: "\(page)")!, promptKey: promptKey),
              titleKey: nil, signOutKey: signOutKey)
    }
  }

  public var keyEntry: KeyEntry? { if case .key(let entry) = connection { entry } else { nil } }
  public var accountEntry: Account? { if case .account(let account) = connection { account } else { nil } }
  public var isBuiltIn: Bool { if case .builtIn = connection { true } else { false } }

  /// The token a service is signed in to with, instead of a code.
  public var tokenEntry: (page: URL, promptKey: String)? {
    if case .token(let page, let promptKey) = accountEntry?.signIn { (page, promptKey) } else { nil }
  }

  /// Where the viewer gets the key or token it asks for.
  public var keyPage: URL? { keyEntry?.page ?? tokenEntry?.page }
}
