//
//  LoopbackFile.swift
//  Piratic
//
//  One small file from memory under an `http://127.0.0.1` address, for AVPlayer: an HLS
//  media segment has to come from a real URL (`ExternalSubtitleInjection`). Only this device
//  can reach it, on a port the system picks and a path nobody else knows.
//

import Foundation
import Network
import PiraticLogging

final class LoopbackFile: Sendable {

  private let path: String
  private let response: Data
  private let listener: NWListener?
  private static let queue = DispatchQueue(label: "piratic.loopback-file")
  /// AVPlayer's request is a few hundred bytes.
  private static let requestLimit = 16 * 1024

  init(body: Data, contentType: String, name: String) {
    path = "/\(UUID().uuidString.lowercased())/\(name)"
    var response = Data("""
    HTTP/1.1 200 OK\r
    Content-Type: \(contentType)\r
    Content-Length: \(body.count)\r
    Cache-Control: no-store\r
    Connection: close\r
    \r

    """.utf8)
    response.append(body)
    self.response = response
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try? NWListener(using: parameters)
  }

  deinit { listener?.cancel() }

  /// Starts answering. The file's address, or nil when the system gives no port.
  func start() async -> URL? {
    guard let listener else { return nil }
    let path = path
    let response = response
    listener.newConnectionHandler = { connection in
      connection.start(queue: Self.queue)
      Self.answer(connection, path: path, response: response, received: Data())
    }
    let ready = FirstAnswer<UInt16?>()
    let port = await withCheckedContinuation { (continuation: CheckedContinuation<UInt16?, Never>) in
      ready.install(continuation)
      listener.stateUpdateHandler = { [weak listener] state in
        switch state {
        case .ready: ready.resume(listener?.port?.rawValue)
        case .failed, .cancelled, .waiting: ready.resume(nil)
        default: break
        }
      }
      listener.start(queue: Self.queue)
    }
    return port.flatMap { URL(string: "http://127.0.0.1:\($0)\(path)") }
  }

  private static func answer(_ connection: NWConnection, path: String, response: Data, received: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: requestLimit) { data, _, isComplete, error in
      let request = received + (data ?? Data())
      guard let head = request.range(of: Data("\r\n\r\n".utf8)) else {
        if isComplete || error != nil || request.count > requestLimit {
          connection.cancel()
        } else {
          answer(connection, path: path, response: response, received: request)
        }
        return
      }
      let line = String(decoding: request[..<head.lowerBound], as: UTF8.self)
        .prefix { !$0.isNewline }.split(separator: " ")
      let isOurs = line.count >= 2 && line[0] == "GET" && line[1] == path
      let answer = isOurs ? response
        : Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
      connection.send(content: answer, contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { _ in connection.cancel() })
    }
  }
}
