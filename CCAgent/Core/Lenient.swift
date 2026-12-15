import Foundation

/// A field that decodes to nil when it is missing, null, or of a shape the app does not
/// expect, so one odd field never fails a whole reply (tolerant decoding).
@propertyWrapper
struct Lenient<T: Codable & Sendable & Hashable>: Codable, Sendable, Hashable {
    var wrappedValue: T?
    init(wrappedValue: T?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        wrappedValue = c.decodeNil() ? nil : try? c.decode(T.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let v = wrappedValue { try c.encode(v) } else { try c.encodeNil() }
    }
}

extension KeyedDecodingContainer {
    func decode<T>(_ type: Lenient<T>.Type, forKey key: Key) throws -> Lenient<T> {
        (try? decodeIfPresent(type, forKey: key)) ?? Lenient(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {
    mutating func encode<T>(_ value: Lenient<T>, forKey key: Key) throws {
        if let v = value.wrappedValue { try encode(v, forKey: key) }
    }
}
