//
//  DNSMessage.swift
//  PiraticMetadata
//
//  The little of RFC 1035 a DNS-over-HTTPS question needs (RFC 8484 carries the plain
//  wire format): one question for a name's IPv4 addresses, and those addresses out of the
//  answer. `EncryptedDNS` compares them with what the network's own DNS says.
//

import Foundation

enum DNSMessage {

  /// A question for `host`'s A records. Nil for what is not a host name.
  static func question(for host: String) -> Data? {
    let labels = host.split(separator: ".", omittingEmptySubsequences: true).map { Array($0.utf8) }
    guard labels.count > 1, labels.allSatisfy({ $0.count < 64 }), host.utf8.count < 254 else { return nil }
    // ID 0 (RFC 8484 §4.1: answers stay cacheable), recursion desired, one question.
    var message = Data([0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    for label in labels {
      message.append(UInt8(label.count))
      message.append(contentsOf: label)
    }
    message.append(contentsOf: [0, 0, 1, 0, 1])
    return message
  }

  /// The IPv4 addresses in an answer; empty when the name has none. Nil when this is not
  /// an answer at all (a block page, a server failure).
  static func addresses(in data: Data) -> Set<String>? {
    let bytes = [UInt8](data)
    guard bytes.count >= 12, bytes[2] & 0x80 != 0 else { return nil }
    let code = bytes[3] & 0x0F
    // 0 is an answer, 3 «no such name»; the rest say the server could not tell.
    guard code == 0 || code == 3 else { return nil }
    func short(_ index: Int) -> Int { Int(bytes[index]) << 8 | Int(bytes[index + 1]) }
    var index = 12
    for _ in 0..<short(4) {
      guard let next = skipName(bytes, index), next + 4 <= bytes.count else { return nil }
      index = next + 4
    }
    var found: Set<String> = []
    for _ in 0..<short(6) {
      guard let next = skipName(bytes, index), next + 10 <= bytes.count else { return nil }
      let length = short(next + 8)
      let start = next + 10
      guard start + length <= bytes.count else { return nil }
      if short(next) == 1, length == 4 {
        found.insert(bytes[start..<start + 4].map(String.init).joined(separator: "."))
      }
      index = start + length
    }
    return found
  }

  /// Where the name at `index` ends. A compressed tail is two bytes and ends it.
  private static func skipName(_ bytes: [UInt8], _ start: Int) -> Int? {
    var index = start
    while index < bytes.count {
      let length = Int(bytes[index])
      if length == 0 { return index + 1 }
      if length & 0xC0 == 0xC0 { return index + 2 <= bytes.count ? index + 2 : nil }
      index += 1 + length
    }
    return nil
  }
}
