//
//  String+Localization.swift
//  Piratic

import Foundation
import PiraticMedia

extension String {
  /// Looks up this key in the app's interface language (`selectedLanguage`), not the
  /// process/`Locale.current` pin that only refreshes after a cold launch.
  var localized: String {
    String(
      localized: String.LocalizationValue(self),
      locale: AppLanguage.lookupLocale
    )
  }

  /// The same words about a title's episodes: a TV show's say «выпуск» (`EpisodeNoun`).
  func localized(_ noun: EpisodeNoun) -> String { noun.key(self).localized }
}
