import Foundation

/// A test copy run beside the viewer's app (`-PIRATICBackgroundCopy YES`). On a Mac it has the
/// viewer's own preferences, files, iCloud and Keychain, so it only reads what is shared and
/// has no accounts: renewing a session from a copy can end the viewer's.
public enum BackgroundCopy {
  public static let isOn = UserDefaults.standard.bool(forKey: "PIRATICBackgroundCopy")
}
