//
//  LazyModel.swift
//  Piratic
//
//  `@State`'s initial value is not an autoclosure: `State(wrappedValue: Model())` builds a
//  model on every init of the view and throws away all but the first, where `@StateObject`
//  built one. A view that owns an `@Observable` model keeps this in its `@State` instead,
//  and the model is made once, when the view first asks for it.
//

import Foundation

@MainActor
final class LazyModel<Model> {
  private let make: () -> Model
  /// Nil until someone asked for `value`.
  private(set) var made: Model?

  init(_ make: @escaping () -> Model) {
    self.make = make
  }

  var value: Model {
    if let made { return made }
    let model = make()
    made = model
    return model
  }
}
