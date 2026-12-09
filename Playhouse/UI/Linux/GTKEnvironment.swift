#if os(Linux)
import Foundation
import Observation
import SwiftCrossUI

/// SwiftUI's `@Environment`: a key path into the environment, or an `@Observable` object a
/// parent placed there with `environment(_:)`. SwiftCrossUI's own wrapper only finds
/// `ObservableObject`s, which Playhouse never uses.
@propertyWrapper
public struct PHEnvironment<Value>: DynamicProperty {
    private enum Mode {
        case keyPath(KeyPath<EnvironmentValues, Value>)
        case object(ObjectIdentifier)
    }

    private let mode: Mode
    private let box = PHEnvironmentBox<Value>()

    public init(_ keyPath: KeyPath<EnvironmentValues, Value>) {
        mode = .keyPath(keyPath)
    }

    public init(_ type: Value.Type) where Value: AnyObject {
        mode = .object(ObjectIdentifier(type))
    }

    public func update(with environment: EnvironmentValues, previousValue: PHEnvironment<Value>?) {
        switch mode {
        case .keyPath(let keyPath):
            box.value = .some(environment[keyPath: keyPath])
        case .object(let identifier):
            box.value = environment.phObjects[identifier] as? Value
        }
    }

    public var wrappedValue: Value {
        if let value = box.value { return value }
        // A layout probe can evaluate an optional context before installing an
        // environment. Keep required values and observable objects strict.
        if case .keyPath = mode,
           let optional = Value.self as? any PHOptionalEnvironmentValue.Type,
           let fallback = optional.empty as? Value {
            return fallback
        }
        preconditionFailure("\(Value.self) was read from the environment before a parent view supplied it.")
    }
}

private protocol PHOptionalEnvironmentValue {
    static var empty: Self { get }
}

extension Optional: PHOptionalEnvironmentValue {
    fileprivate static var empty: Self { nil }
}

private final class PHEnvironmentBox<Value> {
    var value: Value?
}

private struct PHObjectsKey: EnvironmentKey {
    static let defaultValue: [ObjectIdentifier: AnyObject] = [:]
}

private struct PHControlActiveStateKey: EnvironmentKey {
    static let defaultValue = PHControlActiveState.key
}

/// Whether the view's window is the key window (always key on Linux).
public enum PHControlActiveState: Sendable { case key, active, inactive }

extension EnvironmentValues {
    /// The `@Observable` objects views placed with `environment(_:)`, by type.
    public var phObjects: [ObjectIdentifier: AnyObject] {
        get { self[PHObjectsKey.self] }
        set { self[PHObjectsKey.self] = newValue }
    }

    public var controlActiveState: PHControlActiveState {
        get { self[PHControlActiveStateKey.self] }
        set { self[PHControlActiveStateKey.self] = newValue }
    }
}

extension SwiftCrossUI.View {
    /// Places an `@Observable` object in the environment for `@PHEnvironment(Type.self)` below.
    public func environment<Object: AnyObject & Observation.Observable>(_ object: Object) -> some SwiftCrossUI.View {
        PHObjectEnvironment(content: self, identifier: ObjectIdentifier(Object.self), object: object)
    }

    /// The same for an optional object; nil leaves the environment unchanged.
    public func environment<Object: AnyObject & Observation.Observable>(_ object: Object?) -> some SwiftCrossUI.View {
        PHObjectEnvironment(content: self, identifier: ObjectIdentifier(Object.self), object: object)
    }
}

private struct PHObjectEnvironment<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let identifier: ObjectIdentifier
    let object: AnyObject?
    @SwiftCrossUI.Environment(\.phObjects) private var objects

    var body: some SwiftCrossUI.View {
        var merged = objects
        merged[identifier] = object
        return content.environment(\.phObjects, merged)
    }
}
#endif
