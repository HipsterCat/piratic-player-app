import Foundation

/// **A test copy only looks at the downloads.** One started beside the viewer's app
/// (`-PIRATICBackgroundCopy YES`) has the same folder, lists, settings and system download
/// sessions, so whatever it did would happen to the viewer's own downloads: an episode being
/// watched was deleted (Sasha, 2026-12-30). It lists what is there, and never starts,
/// continues, records or deletes anything, by itself or by hand. It does not open the
/// system's sessions either: the events of a download belong to one process.
public enum DownloadsReadOnly {
  public static let isOn = UserDefaults.standard.bool(forKey: "PIRATICBackgroundCopy")
}
