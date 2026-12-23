//
//  PlayerChoice.swift
//  Piratic
//
//  What the viewer chooses in the player of a Plex or Jellyfin server's video: the file, the
//  quality, the voice.
//

import KinoPubBackend

struct PlayerChoice: Identifiable, Equatable {
  enum Kind: String {
    case file, quality, voice

    var title: String {
      switch self {
      case .file: "Player_File".localized
      case .quality: "Player_Quality".localized
      case .voice: "Player_Voices".localized
      }
    }

    var symbol: String {
      switch self {
      case .file: "film.stack"
      case .quality: "slider.horizontal.3"
      case .voice: "person.wave.2"
      }
    }
  }

  let kind: Kind
  let choice: ExternalVideo.Choice

  var id: String { kind.rawValue }
}
