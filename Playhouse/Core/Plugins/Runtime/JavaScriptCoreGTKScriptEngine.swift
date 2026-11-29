#if canImport(CJavaScriptCoreGTK)
import CJavaScriptCoreGTK
import Foundation

package final class JavaScriptCoreGTKScriptEngine: ScriptEngine {
    private let context: OpaquePointer
    private let values: GTKValueReader
    package var onError: ((String) -> Void)?

    package init() throws {
        guard let context = jsc_context_new() else {
            throw PluginTreeError(message: "Couldn't create a JavaScript context.")
        }
        self.context = context
        self.values = GTKValueReader(context: context)
    }

    deinit {
        values.release()
        g_object_unref(UnsafeMutableRawPointer(context))
    }

    package func evaluate(_ source: String, sourceURL: URL) {
        if let result = jsc_context_evaluate_with_source_uri(context, source, source.utf8.count, sourceURL.absoluteString, 1) {
            g_object_unref(UnsafeMutableRawPointer(result))
        }
        reportException()
    }

    package func setGlobal(_ name: String, to value: PluginValue) {
        let object = makeValue(value)
        defer { g_object_unref(UnsafeMutableRawPointer(object)) }
        jsc_context_set_value(context, name, object)
        reportException()
    }

    package func call(_ name: String, _ arguments: [PluginValue]) -> PluginValue? {
        defer { reportException() }
        guard let function = jsc_context_get_value(context, name) else { return nil }
        defer { g_object_unref(UnsafeMutableRawPointer(function)) }
        guard jsc_value_is_function(function) != 0 else { return nil }
        var values = arguments.map { Optional(makeValue($0)) }
        defer { for value in values { if let value { g_object_unref(UnsafeMutableRawPointer(value)) } } }
        let result = values.withUnsafeMutableBufferPointer {
            jsc_value_function_callv(function, UInt32($0.count), $0.baseAddress)
        }
        guard let result else { return nil }
        defer { g_object_unref(UnsafeMutableRawPointer(result)) }
        return try? self.values.decode(result)
    }

    package func defineNativeObject(_ name: String, functions: [String: ScriptNativeFunction]) {
        let object = jsc_value_new_object(context, nil, nil)!
        defer { g_object_unref(UnsafeMutableRawPointer(object)) }
        for (functionName, function) in functions {
            let native = Unmanaged.passRetained(NativeFunction(function, reader: values))
            let callable = playhouse_jsc_function(context, functionName, { arguments, data in
                guard let arguments, let data else { return }
                let box = Unmanaged<NativeFunction>.fromOpaque(data).takeUnretainedValue()
                box.call(GTKArguments(values: arguments, reader: box.reader))
            }, native.toOpaque(), { data in
                if let data { Unmanaged<NativeFunction>.fromOpaque(data).release() }
            })!
            jsc_value_object_set_property(object, functionName, callable)
            g_object_unref(UnsafeMutableRawPointer(callable))
        }
        jsc_context_set_value(context, name, object)
        reportException()
    }

    private func reportException() {
        guard let exception = jsc_context_get_exception(context) else { return }
        let base = jsc_exception_get_message(exception).map(String.init(cString:)) ?? "Unknown JavaScript error"
        let source = jsc_exception_get_source_uri(exception).map(String.init(cString:))
        let line = jsc_exception_get_line_number(exception)
        jsc_context_clear_exception(context)
        if let source, let url = URL(string: source), line > 0 {
            onError?("\(base) (\(url.lastPathComponent):\(line))")
        } else {
            onError?(base)
        }
    }

    private func makeValue(_ value: PluginValue) -> OpaquePointer {
        switch value {
        case .null: return jsc_value_new_null(context)
        case .bool(let flag): return jsc_value_new_boolean(context, flag ? 1 : 0)
        case .number(let number): return jsc_value_new_number(context, number)
        case .string(let text): return makeString(text, context: context)
        case .array(let items):
            let array = playhouse_jsc_array(context)!
            for (index, item) in items.enumerated() {
                let child = makeValue(item)
                jsc_value_object_set_property_at_index(array, UInt32(index), child)
                g_object_unref(UnsafeMutableRawPointer(child))
            }
            return array
        case .object(let properties):
            let object = jsc_value_new_object(context, nil, nil)!
            for (key, property) in properties {
                let child = makeValue(property)
                values.setProperty(key, in: object, to: child)
                g_object_unref(UnsafeMutableRawPointer(child))
            }
            return object
        }
    }

    private final class NativeFunction {
        let call: ScriptNativeFunction
        let reader: GTKValueReader

        init(_ call: @escaping ScriptNativeFunction, reader: GTKValueReader) {
            self.call = call
            self.reader = reader
        }
    }
}

private struct GTKArguments: ScriptArguments {
    let values: UnsafeMutablePointer<GPtrArray>
    let reader: GTKValueReader

    func value(_ index: Int) throws -> PluginValue {
        guard let argument = argument(index) else { return .null }
        return try reader.decode(argument)
    }

    func string(_ index: Int) -> String { argument(index).flatMap(jscString) ?? "undefined" }
    func number(_ index: Int) -> Double { argument(index).map(jsc_value_to_double) ?? .nan }
    func int(_ index: Int) -> Int { argument(index).map { Int(jsc_value_to_int32($0)) } ?? 0 }
    func bool(_ index: Int) -> Bool { argument(index).map { jsc_value_to_boolean($0) != 0 } ?? false }

    private func argument(_ index: Int) -> OpaquePointer? {
        guard let offset = UInt32(exactly: index) else { return nil }
        return playhouse_jsc_argument(values, offset)
    }
}

private func jscString(_ value: OpaquePointer) -> String? {
    guard let bytes = jsc_value_to_string_as_bytes(value) else { return nil }
    defer { g_bytes_unref(bytes) }
    var count = 0
    let data = g_bytes_get_data(bytes, &count)
    return String(decoding: UnsafeRawBufferPointer(start: data, count: count), as: UTF8.self)
}

private func makeString(_ text: String, context: OpaquePointer) -> OpaquePointer {
    let bytes = Data(text.utf8).withUnsafeBytes { g_bytes_new($0.baseAddress, UInt($0.count)) }
    defer { g_bytes_unref(bytes) }
    return jsc_value_new_string_from_bytes(context, bytes)
}

/// Reads native values with JSON.stringify semantics without serializing each
/// plugin commit to JSON text first.
private struct GTKValueReader {
    let context: OpaquePointer
    let equal: OpaquePointer
    let isSymbol: OpaquePointer
    let getKey: OpaquePointer
    let setKey: OpaquePointer

    init(context: OpaquePointer) {
        self.context = context
        equal = jsc_context_evaluate(context, "(left, right) => left === right", -1)
        isSymbol = jsc_context_evaluate(context, "value => typeof value === 'symbol'", -1)
        getKey = jsc_context_evaluate(context, "(object, key) => object[key]", -1)
        setKey = jsc_context_evaluate(context, "(object, key, value) => { object[key] = value; }", -1)
    }

    func release() {
        for function in [equal, isSymbol, getKey, setKey] {
            g_object_unref(UnsafeMutableRawPointer(function))
        }
    }

    func setProperty(_ name: String, in object: OpaquePointer, to value: OpaquePointer) {
        if !name.utf8.contains(0) {
            jsc_value_object_set_property(object, name, value)
            return
        }
        let key = makeString(name, context: context)
        defer { g_object_unref(UnsafeMutableRawPointer(key)) }
        if let result = call(setKey, [object, key, value]) {
            g_object_unref(UnsafeMutableRawPointer(result))
        }
    }

    func decode(_ value: OpaquePointer) throws -> PluginValue {
        var path: [OpaquePointer] = []
        return try decode(value, path: &path) ?? .null
    }

    private func decode(_ value: OpaquePointer, path: inout [OpaquePointer], callToJSON: Bool = true) throws -> PluginValue? {
        if jsc_value_is_undefined(value) != 0 || jsc_value_is_function(value) != 0 { return nil }
        if jsc_value_is_null(value) != 0 { return .null }
        if jsc_value_is_boolean(value) != 0 { return .bool(jsc_value_to_boolean(value) != 0) }
        if jsc_value_is_number(value) != 0 {
            let number = jsc_value_to_double(value)
            return number.isFinite ? .number(number == 0 ? 0 : number) : .null
        }
        if jsc_value_is_string(value) != 0 { return jscString(value).map(PluginValue.string) }
        guard jsc_value_is_object(value) != 0 else {
            if predicate(isSymbol, [value]) { return nil }
            throw PluginTreeError(message: "Can't pass this JavaScript value to Swift.")
        }
        if callToJSON, let method = jsc_value_object_get_property(value, "toJSON") {
            defer { g_object_unref(UnsafeMutableRawPointer(method)) }
            if jsc_value_is_function(method) != 0,
               let json = jsc_value_object_invoke_methodv(value, "toJSON", 0, nil) {
                defer { g_object_unref(UnsafeMutableRawPointer(json)) }
                return try decode(json, path: &path, callToJSON: false)
            }
        }
        if path.contains(where: { $0 == value || predicate(equal, [$0, value]) }) {
            throw PluginTreeError(message: "A value is circular. JSON can't hold it.")
        }
        guard path.count < PluginValue.maxJavaScriptDepth else {
            throw PluginTreeError(message: "A value nests more than \(PluginValue.maxJavaScriptDepth) levels deep.")
        }
        path.append(value)
        defer { path.removeLast() }
        if jsc_value_is_array(value) != 0 {
            return .array(try (0..<length(of: value)).map { index in
                guard let child = jsc_value_object_get_property_at_index(value, index) else { return .null }
                defer { g_object_unref(UnsafeMutableRawPointer(child)) }
                return try decode(child, path: &path) ?? .null
            })
        }
        guard let object = jsc_context_get_value(context, "Object") else { return .object([:]) }
        defer { g_object_unref(UnsafeMutableRawPointer(object)) }
        var argument: OpaquePointer? = value
        guard let keys = jsc_value_object_invoke_methodv(object, "keys", 1, &argument) else { return .object([:]) }
        defer { g_object_unref(UnsafeMutableRawPointer(keys)) }
        var properties: [String: PluginValue] = [:]
        for index in 0..<length(of: keys) {
            guard let key = jsc_value_object_get_property_at_index(keys, index) else { continue }
            defer { g_object_unref(UnsafeMutableRawPointer(key)) }
            guard let name = jscString(key) else { continue }
            let child = name.utf8.contains(0) ? call(getKey, [value, key]) : jsc_value_object_get_property(value, name)
            guard let child else { continue }
            defer { g_object_unref(UnsafeMutableRawPointer(child)) }
            properties[name] = try decode(child, path: &path)
        }
        return .object(properties)
    }

    private func length(of value: OpaquePointer) -> UInt32 {
        guard let count = jsc_value_object_get_property(value, "length") else { return 0 }
        defer { g_object_unref(UnsafeMutableRawPointer(count)) }
        return UInt32(exactly: jsc_value_to_double(count)) ?? 0
    }

    private func predicate(_ function: OpaquePointer, _ arguments: [OpaquePointer]) -> Bool {
        guard let result = call(function, arguments) else { return false }
        defer { g_object_unref(UnsafeMutableRawPointer(result)) }
        return jsc_value_to_boolean(result) != 0
    }

    private func call(_ function: OpaquePointer, _ arguments: [OpaquePointer]) -> OpaquePointer? {
        var values = arguments.map(Optional.some)
        return values.withUnsafeMutableBufferPointer {
            jsc_value_function_callv(function, UInt32($0.count), $0.baseAddress)
        }
    }
}
#endif
