import Foundation

/// **Language codes in one form**, whatever a source writes: kino.pub, a Plex or Jellyfin
/// server, an HLS manifest. Their names are `LanguageNames`'.
public enum LanguageCodes {
  /// Common bibliographic / kino.pub codes → ISO 639-1 when Locale needs the short form.
  ///
  /// **The one table.** `SubtitleTracks.languageKey` — and through it every audio and
  /// subtitle match in the app — resolves codes here rather than keeping a second, shorter
  /// copy of the same idea; the copy that used to live there was missing `uzb` and `phi`,
  /// both of which kino.pub ships.
  public static let aliases: [String: String] = [
    "rus": "ru", "ukr": "uk", "eng": "en", "jpn": "ja", "deu": "de", "ger": "de",
    "fra": "fr", "fre": "fr", "spa": "es", "ita": "it", "zho": "zh", "chi": "zh",
    "pol": "pl", "tur": "tr", "kaz": "kk", "bel": "be", "por": "pt", "hin": "hi",
    "kor": "ko", "ara": "ar", "heb": "he", "tha": "th", "vie": "vi", "ell": "el",
    "gre": "el", "hun": "hu", "ces": "cs", "cze": "cs", "swe": "sv", "nld": "nl",
    "dut": "nl", "fin": "fi", "ron": "ro", "rum": "ro", "bul": "bg", "hrv": "hr",
    "srp": "sr", "slk": "sk", "slo": "sk", "lit": "lt", "lav": "lv", "est": "et",
    "kat": "ka", "geo": "ka", "hye": "hy", "arm": "hy", "aze": "az", "uzb": "uz",
    "fas": "fa", "per": "fa", "ind": "id", "msa": "ms", "may": "ms", "fil": "fil",
    "tgl": "tl", "nor": "no", "dan": "da", "isl": "is", "ice": "is", "gle": "ga",
    "cym": "cy", "wel": "cy", "cat": "ca", "eus": "eu", "baq": "eu", "glg": "gl",
    "sqi": "sq", "alb": "sq", "mkd": "mk", "mac": "mk", "slv": "sl", "bos": "bs",
    "mlt": "mt", "epo": "eo", "lat": "la", "mon": "mn", "nep": "ne", "urd": "ur",
    "ben": "bn", "tam": "ta", "tel": "te", "kan": "kn", "mal": "ml", "pan": "pa",
    "guj": "gu", "mar": "mr", "sin": "si", "mya": "my", "bur": "my", "khm": "km",
    "lao": "lo", "amh": "am", "swa": "sw", "afr": "af", "glv": "gv", "fao": "fo",
    "ltz": "lb", "roh": "rm", "yid": "yi", "jav": "jv", "sun": "su", "ceb": "ceb",
    "haw": "haw", "smo": "sm", "ton": "to", "mlg": "mg", "xho": "xh", "zul": "zu",
    "sna": "sn", "sot": "st", "tsn": "tn", "tso": "ts", "ven": "ve", "nbl": "nr",
    "ssw": "ss", "kin": "rw", "run": "rn", "orm": "om", "som": "so", "tir": "ti",
    "hau": "ha", "yor": "yo", "ibo": "ig", "ful": "ff",
    // kino.pub's own id for Filipino: `phi` is the collective code for the Philippine
    // languages, not a language, and the master tags these `fil`.
    "phi": "fil"
  ]

  /// kino.pub's machine-translated Russian, which their reference list calls `РусскийAI`.
  /// **Not a language and deliberately not an alias of `ru`:** an item can carry both, and
  /// collapsing them would let a match land on the wrong one — the whole reason a track is
  /// identified by language in the first place.
  public static let machineTranslatedRussian = "ai"

  /// The same track's `LANGUAGE=` once the player's master rewrite has it (BCP 47
  /// private use, «Russian, AI»): AVKit sees a bare `ai` as no language and shows «ai»,
  /// while `ru-x-ai` reads as Russian — our `NAME=` shows in a Russian UI — and the tag
  /// still tells it from the human `rus` (probed on the Mac 2026-12-15:
  /// `extendedLanguageTag` = `ru-x-ai`, locale `ru-x-AI`).
  public static let machineTranslatedTag = "ru-x-ai"

  /// The canonical form of a language code — `eng`, `en-US` and `EN` all land on `en`.
  /// Unknown codes are returned as they came so they can still match themselves.
  public static func canonical(_ code: String) -> String {
    let trimmed = code.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    // How the player's master hands the AI track to AVKit (`machineTranslatedTag`): still
    // the AI track, not Russian.
    if trimmed == machineTranslatedTag.lowercased() { return machineTranslatedRussian }
    let base = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
    return aliases[base] ?? base
  }
}
