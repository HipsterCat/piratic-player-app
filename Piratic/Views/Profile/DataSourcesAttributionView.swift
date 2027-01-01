import SwiftUI

#if !os(tvOS)
/// Required TMDB attribution (API Terms). Kinopoisk extras always have a keyless
/// third-party path (kpapp.link); the keyed unofficial API is optional enrichment.
/// Exact required wording from those services' terms hasn't been checked —
/// this is a conservative placeholder, not confirmed language.
private struct DataSourceCredit: Identifiable {
  var id: String
  var name: LocalizedStringKey
  var text: LocalizedStringKey
  var host: String?

  static var current: [DataSourceCredit] {
    var credits = [
      DataSourceCredit(id: "tmdb", name: "TMDB",
                       text: "This product uses the TMDB API but is not endorsed or certified by TMDB.",
                       host: "www.themoviedb.org"),
      DataSourceCredit(id: "kinopoisk", name: "Kinopoisk",
                       text: "Facts, stills, reviews and some cast details come from a third-party Kinopoisk data proxy (kpapp.link), not an official Kinopoisk product."),
    ]
    if KinopoiskKeyValidation.isValidated {
      credits.append(DataSourceCredit(id: "kinopoisk-key", name: "Kinopoisk Unofficial API",
                                      text: "Awards and richer metadata also use your own Kinopoisk Unofficial API key (kinopoiskapiunofficial.tech).",
                                      host: "kinopoiskapiunofficial.tech"))
    }
    return credits
  }
}

private struct DataSourceLink: View {
  var host: String

  var body: some View {
    Link(host.replacing("www.", with: ""), destination: URL(string: "https://\(host)")!)
  }
}

#if os(macOS)
/// The info popup's text.
struct DataSourcesAttributionView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      ForEach(DataSourceCredit.current) { credit in
        VStack(alignment: .leading, spacing: 4) {
          Text(credit.name)
            .font(.headline)
            .foregroundStyle(Color.Piratic.text)
          Text(credit.text)
            .foregroundStyle(Color.Piratic.subtitle)
            .fixedSize(horizontal: false, vertical: true)
          if let host = credit.host { DataSourceLink(host: host) }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
#else
/// Settings › About › Data sources.
struct DataSourcesPage: View {
  var body: some View {
    List {
      ForEach(DataSourceCredit.current) { credit in
        Section(credit.name) {
          Text(credit.text)
          if let host = credit.host {
            DataSourceLink(host: host)
              .tint(.blue)
          }
        }
      }
    }
  }
}
#endif
#endif
