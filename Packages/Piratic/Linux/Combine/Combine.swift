// Stands in for Apple's `Combine` when the logic modules are built on Linux: the two names
// an observable class is declared with. Nothing is published.

public protocol ObservableObject: AnyObject {}

@propertyWrapper
public struct Published<Value> {
  public var wrappedValue: Value
  public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
