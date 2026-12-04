#if os(Linux)
import Foundation
import Observation
import PlayhouseCore
import SwiftCrossUI

/// SwiftUI's `@AppStorage` over a `UserDefaults` store, the one the daemon and CLI read too
/// (`WorkspaceSettings.preferencesStore`). Reading it in a body observes the key, so a write from
/// any view, or a change the store reports, updates every view showing it.
@propertyWrapper
public struct PHAppStorage<Value> {
    private let key: String
    private let defaultValue: Value
    private let store: UserDefaults
    private let read: (UserDefaults, String) -> Value?
    private let write: (UserDefaults, String, Value) -> Void

    public var wrappedValue: Value {
        get {
            PHDefaultsVersions.shared.observe(key, in: store)
            return read(store, key) ?? defaultValue
        }
        nonmutating set {
            write(store, key, newValue)
            PHDefaultsVersions.shared.bump(key, in: store)
        }
    }

    public var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }

    private init(key: String, defaultValue: Value, store: UserDefaults?,
                 read: @escaping (UserDefaults, String) -> Value?, write: @escaping (UserDefaults, String, Value) -> Void) {
        self.key = key
        self.defaultValue = defaultValue
        self.store = store ?? WorkspaceSettings.applicationPreferences
        self.read = read
        self.write = write
        PHDefaultsVersions.shared.startObservingStores()
    }
}

extension PHAppStorage where Value == Bool {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.object(forKey: $1) == nil ? nil : $0.bool(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension PHAppStorage where Value == Int {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.object(forKey: $1) == nil ? nil : $0.integer(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension PHAppStorage where Value == Double {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.object(forKey: $1) == nil ? nil : $0.double(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension PHAppStorage where Value == String {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.string(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension PHAppStorage where Value == Data {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.data(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension PHAppStorage where Value: RawRepresentable, Value.RawValue == String {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.string(forKey: $1).flatMap(Value.init(rawValue:)) }, write: { $0.set($2.rawValue, forKey: $1) })
    }
}

extension PHAppStorage where Value: RawRepresentable, Value.RawValue == Int {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        self.init(key: key, defaultValue: wrappedValue, store: store,
                  read: { $0.object(forKey: $1) == nil ? nil : Value(rawValue: $0.integer(forKey: $1)) }, write: { $0.set($2.rawValue, forKey: $1) })
    }
}

/// One observable version per defaults key: a view reading a key observes only that key, and
/// only a change to the key's stored value bumps it.
final class PHDefaultsVersions: @unchecked Sendable {
    static let shared = PHDefaultsVersions()

    @Observable
    final class Key {
        var version = 0
        @ObservationIgnored var lastValue: String?
        @ObservationIgnored var store: UserDefaults?
    }

    private var keys: [String: Key] = [:]
    private var observing = false

    private func entry(_ key: String) -> Key {
        if let existing = keys[key] { return existing }
        let created = Key()
        keys[key] = created
        return created
    }

    func observe(_ key: String, in store: UserDefaults) {
        let entry = entry(key)
        if entry.store == nil {
            entry.store = store
            entry.lastValue = Self.describe(store.object(forKey: key))
        }
        _ = entry.version
    }

    func bump(_ key: String, in store: UserDefaults) {
        let entry = entry(key)
        entry.store = store
        let value = Self.describe(store.object(forKey: key))
        guard value != entry.lastValue else { return }
        entry.lastValue = value
        entry.version += 1
    }

    /// Bumps the keys whose stored values changed, after a write anywhere in the process.
    func refreshChangedKeys() {
        for (key, entry) in keys {
            guard let store = entry.store else { continue }
            let value = Self.describe(store.object(forKey: key))
            if value != entry.lastValue {
                entry.lastValue = value
                entry.version += 1
            }
        }
    }

    private static func describe(_ value: Any?) -> String? {
        value.map { "\($0)" }
    }

    func startObservingStores() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            // A write in a view's action shows in that action's update rather than at the main
            // queue's next turn, which GTK's loop can reach only at a later event.
            if Thread.isMainThread {
                self?.refreshChangedKeys()
            } else {
                DispatchQueue.main.async { self?.refreshChangedKeys() }
            }
        }
    }
}
#endif
