//
//  TVListFocus.swift
//  Piratic
//
//  Keep tvOS focus on the row the viewer is on while a list grows underneath.
//

import Foundation

enum TVListFocus {
  /// The currently focused id if it is still in `ids`; otherwise the first id.
  /// A list that streams more rows in must not jump back to the top.
  static func anchored(_ current: String?, in ids: [String]) -> String? {
    if let current, ids.contains(current) { return current }
    return ids.first
  }
}
