/// A projection retains its source of truth, not the transient view or state box.
@usableFromInline
protocol BindingLocation<Value>: AnyObject {
    associatedtype Value
    var wrappedValue: Value { get set }
}

private final class CustomLocation<Value>: BindingLocation {
    let getValue: () -> Value
    let setValue: (Value) -> Void

    init(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        getValue = get
        setValue = set
    }

    var wrappedValue: Value {
        get { getValue() }
        set { setValue(newValue) }
    }
}

private final class MemberLocation<Root, Value>: BindingLocation {
    let base: Binding<Root>
    let keyPath: WritableKeyPath<Root, Value>

    init(_ base: Binding<Root>, _ keyPath: WritableKeyPath<Root, Value>) {
        self.base = base
        self.keyPath = keyPath
    }

    var wrappedValue: Value {
        get { base.wrappedValue[keyPath: keyPath] }
        set { base.wrappedValue[keyPath: keyPath] = newValue }
    }
}

/// A value that can read and write a value owned by a source of truth.
///
/// You can create a binding in several different ways:
/// - by accessing the ``projectedValue`` (via leading `$` syntax) on a piece of
///   ``State`` or another `Binding`:
///   ```swift
///   @State var name = "John Appleseed"
///   TextField("Name", text: $name)
///   ```
/// - by _projecting_ a property of an existing binding with dynamic member
///   lookup (``subscript(dynamicMember:)``):
///   ```swift
///   @Binding var account: Account
///   TextField("Email", text: $account.email)
///   Toggle("Notifications", isOn: $account.notificationsEnabled)
///   ```
/// - by calling ``init(get:set:)`` with a custom getter and setter:
///   ```swift
///   let binding = Binding(
///       get: { endpoint.getData() },
///       set: { endpoint.setData(to: $0) }
///   )
///   ```
///
/// Prefer `$state` or `$state.member` when binding existing storage. Use
/// ``init(get:set:)`` for custom behavior without a writable key path.
@dynamicMemberLookup
@propertyWrapper
public struct Binding<Value> {
    /// The binding's wrapped value.
    @inlinable public var wrappedValue: Value {
        get { location.wrappedValue }
        nonmutating set { location.wrappedValue = newValue }
    }

    /// The binding itself.
    ///
    /// This is a handy helper so that you can use ``Binding`` properties like
    /// you would with ``State`` properties.
    public var projectedValue: Binding<Value> {
        self
    }

    @usableFromInline let location: any BindingLocation<Value>

    init(location: any BindingLocation<Value>) {
        self.location = location
    }

    /// Creates a binding with a custom getter and setter.
    ///
    /// To create a binding from a ``State`` property, use its projected value
    /// instead: e.g. `$myStateProperty` will give you a binding for reading and
    /// writing `myStateProperty`.
    ///
    /// - Important: SwiftCrossUI's reactivity relies on a binding's getter and
    ///   setter consistently reading and updating the same source of truth ---
    ///   calling `get` immediately after calling `set` should always return the
    ///   same value (barring data races). Views will not update as you expect
    ///   if you break this assumption.
    ///
    /// - Parameters:
    ///   - get: The binding's getter.
    ///   - set: The binding's setter.
    public init(get: @escaping () -> Value, set: @escaping (Value) -> Void) {
        location = CustomLocation(get: get, set: set)
    }

    /// Converts a `Binding<Value?>` into a `Binding<Value>?`, returning `nil`
    /// if the `wrappedValue` of `other` is `nil`.
    ///
    /// - Parameter other: A binding with an optional value.
    /// - Returns: An optional binding with a non-optional value.
    public init?(_ other: Binding<Value?>) {
        if let initialValue = other.wrappedValue {
            self.init(
                get: {
                    other.wrappedValue ?? initialValue
                },
                set: { newValue in
                    other.wrappedValue = newValue
                }
            )
        } else {
            return nil
        }
    }

    /// Projects a property of a binding.
    ///
    /// - Parameter keyPath: A key path from this binding's value type.
    /// - Returns: A binding to the property referenced by `keyPath`.
    public subscript<T>(dynamicMember keyPath: WritableKeyPath<Value, T>) -> Binding<T> {
        Binding<T>(location: MemberLocation(self, keyPath))
    }

    /// Returns a new binding that will perform an action whenever it is used to set
    /// the source of truth's value.
    ///
    /// - Parameter action: The action to perform.
    /// - Returns: A binding that calls `action` with the new value after
    ///   setting it.
    public func onChange(_ action: @escaping (Value) -> Void) -> Binding<Value> {
        return Binding<Value>(
            get: { self.wrappedValue },
            set: { newValue in
                self.wrappedValue = newValue
                action(newValue)
            }
        )
    }
}
