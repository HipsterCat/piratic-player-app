//
//  ServerPlayFailure.swift
//  Piratic
//
//  Why the viewer's own server (Plex, Jellyfin, Emby) gave no picture, said by its real cause,
//  and its file for another player (Sasha, 2026-12-25: «надо было так и написать, предложить
//  открыть сразу в другом плеере»). A Lampac source's stream that AVPlayer can't play is offered
//  to another player the same way (Sasha, 2026-12-31: «а предложить открыть через??»).
//

import AVFoundation
import KinoPubBackend
import PiraticUI
import SwiftUI

enum ServerPlayOutcome {
  case play(ExternalVideo)
  case failed(ServerPlayFailure)

  var video: ExternalVideo? {
    if case .play(let video) = self { return video }
    return nil
  }

  var alternative: PlaybackAlternatives.Outcome {
    switch self {
    case .play(let video): .play(video, .trailer)
    case .failed(let failure): .serverFailed(failure)
    }
  }
}

struct ServerPlayFailure: Identifiable {
  enum Reason: Equatable {
    /// No answer at any of its addresses.
    case noAnswer
    case signedOut
    case noFile
    /// An HTTP error of the server's.
    case refused(Int)
    /// It has the file but no stream of it for us.
    case notPrepared
    /// The same, with the HTTP error the stream ended in.
    case conversionFailed(Int)
    /// It answers, and the video does not arrive in time.
    case tooSlow
    /// The stream came, and AVPlayer could not play it.
    case unplayable
    case unreadable
    /// A Lampac source's stream our player can't play, with the reason already in words.
    case sourceStream(String)

    /// What a stream that failed in the player died of.
    static func stream(error: NSError?, event: AVPlayerItemErrorLogEvent?) -> Reason {
      stream(error: error, status: event?.errorStatusCode ?? 0, comment: event?.errorComment)
    }

    static func stream(error: NSError?, status: Int, comment: String?) -> Reason {
      // AVFoundation keeps the server's status in the log line («HTTP 500: Internal Server Error»)
      // and puts a code of its own beside it.
      let said = comment?.firstMatch(of: /HTTP(?: response code)?:? ?(\d{3})/).flatMap { Int($0.1) }
      if let status = said ?? ((400...599).contains(status) ? status : nil) {
        switch status {
        case 401: return .signedOut
        case 404: return .noFile
        default: return .conversionFailed(status)
        }
      }
      // No error at all is our own wait running out.
      guard let error else { return .tooSlow }
      var current: NSError? = error
      while let next = current {
        if next.domain == NSURLErrorDomain { return next.code == NSURLErrorTimedOut ? .tooSlow : .noAnswer }
        // «No response for media file in 10s»: the playlists came, a piece of video did not.
        if next.domain == "CoreMediaErrorDomain", next.code == -12889 { return .tooSlow }
        current = next.userInfo[NSUnderlyingErrorKey] as? NSError
      }
      return .unplayable
    }
  }

  let id = UUID()
  /// «Plex».
  let source: String
  let reason: Reason
  var file: ExternalVideo.OriginalFile?

  var text: String {
    let format = file.map(\.format).flatMap { $0.isEmpty ? nil : $0 }
    switch reason {
    case .sourceStream(let words): return words
    case .noAnswer: return String(format: String(localized: "ServerPlay_NoAnswer"), source)
    case .signedOut: return String(format: String(localized: "ServerPlay_SignedOut"), source)
    case .noFile: return String(format: String(localized: "ServerPlay_NoFile"), source)
    case .refused(let code): return String(format: String(localized: "ServerPlay_Refused"), source, String(code))
    case .tooSlow: return String(format: String(localized: "ServerPlay_TooSlow"), source)
    case .unreadable: return String(format: String(localized: "ServerPlay_Unreadable"), source)
    case .notPrepared:
      return format.map { String(format: String(localized: "ServerPlay_NotPreparedFormat"), source, $0) }
        ?? String(format: String(localized: "ServerPlay_NotPrepared"), source)
    case .conversionFailed(let code):
      return format.map { String(format: String(localized: "ServerPlay_ConversionFormat"), source, $0, String(code)) }
        ?? String(format: String(localized: "ServerPlay_Refused"), source, String(code))
    case .unplayable:
      return format.map { String(format: String(localized: "ServerPlay_UnplayableFormat"), source, $0) }
        ?? String(format: String(localized: "ServerPlay_Unplayable"), source)
    }
  }

  /// Players here that open any file, when the file itself may still be had.
  @MainActor var players: [ExternalPlayer] {
    guard file != nil, ![.noAnswer, .signedOut, .noFile, .tooSlow].contains(reason) else { return [] }
    if case .sourceStream = reason { return ExternalPlayer.playingAnyStream }
    // QuickTime decodes what our player does, and Documents only downloads.
    return ExternalPlayer.installed.filter { !["quicktime", "documents"].contains($0.id) }
  }

  /// With what the other player is handed, when one is offered.
  @MainActor var message: String {
    guard !players.isEmpty else { return text }
    if case .sourceStream = reason {
      return text + "\n\n" + String(format: String(localized: "Lampac_Handoff"), source)
    }
    return text + "\n\n" + String(localized: "ServerPlay_Handoff")
  }
}

extension View {
  /// The reason with «Открыть в IINA» and the like, for a failure before the player is up.
  func serverFailureAlert(_ failure: Binding<ServerPlayFailure?>) -> some View {
    choiceAlert("Couldn't Load".localized,
                isPresented: Binding(get: { failure.wrappedValue != nil },
                                     set: { if !$0 { failure.wrappedValue = nil } }),
                presenting: failure.wrappedValue) { failure in
      let players = failure.file.map { file in
        failure.players.map { player in
          ChoiceAlertAction(String(format: String(localized: "Lampac_OpenIn"), player.name)) {
            player.open(stream: file.url)
          }
        }
      } ?? []
      return players + [ChoiceAlertAction("Close".localized, role: .cancel)]
    } message: { $0.message }
  }
}
