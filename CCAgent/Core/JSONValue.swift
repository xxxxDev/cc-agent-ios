import Foundation

/// Any JSON, for fields the app shows without a fixed shape and for tolerant decoding.
enum JSONValue: Codable, Sendable, Hashable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    var string: String? { if case .string(let s) = self { return s }; if case .number(let n) = self { return n == n.rounded() ? String(Int(n)) : String(n) }; return nil }
    var double: Double? { if case .number(let n) = self { return n }; if case .string(let s) = self { return Double(s) }; return nil }
    var int: Int? { double.map { Int($0) } }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }

    /// Turn back into Foundation objects for a request body.
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map(\.any)
        case .object(let o): return o.mapValues(\.any)
        }
    }

    /// A readable one-line rendering for settings shown as-is.
    var display: String {
        switch self {
        case .null: return "-"
        case .bool(let b): return b ? L.t("開", "On") : L.t("關", "Off")
        case .number, .string: return string ?? ""
        case .array(let a): return a.map(\.display).joined(separator: ", ")
        case .object(let o): return o.keys.sorted().map { "\($0): \(o[$0]!.display)" }.joined(separator: "; ")
        }
    }
}

/// Short bilingual strings, following the language set in Settings (English until one is, as i18n.js).
enum L {
    static var english: Bool { UserDefaults.standard.string(forKey: "language") != "zh-TW" }
    static func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    static var isZH: Bool { !english }
}

extension JSONValue {
    /// Indented JSON, its keys sorted: the order they came in is not kept here (JSONText).
    var pretty: String {
        guard let d = try? JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return display }
        return String(decoding: d, as: UTF8.self)
    }
}

/// JSON as it was sent, its keys in their order: one value of it, as JSON.stringify(v, null, 2).
struct JSONText {
    private let b: [UInt8]
    private var i = 0
    private var out: [UInt8] = []
    private init(_ d: Data) { b = [UInt8](d) }

    /// The value at a path of keys; nil when it is not there or the text is not JSON.
    static func pretty(_ d: Data, at path: [String]) -> String? {
        guard (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])) != nil else { return nil }
        var p = JSONText(d)
        p.space()
        for k in path { guard p.enter(k) else { return nil } }
        p.value(0)
        return String(decoding: p.out, as: UTF8.self)
    }

    private mutating func space() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }
    private mutating func string() -> ArraySlice<UInt8> {
        let from = i
        i += 1
        while i < b.count, b[i] != 0x22 { i += b[i] == 0x5C ? 2 : 1 }
        i = min(i + 1, b.count)
        return b[from..<i]
    }
    /// To the value of one key of the object here.
    private mutating func enter(_ key: String) -> Bool {
        guard i < b.count, b[i] == UInt8(ascii: "{") else { return false }
        i += 1
        while true {
            space()
            guard i < b.count, b[i] == 0x22 else { return false }
            let name = try? JSONDecoder().decode(String.self, from: Data(string()))
            space(); i += 1; space()
            if name == key { return true }
            let kept = out
            value(0)
            out = kept
            space()
            guard i < b.count, b[i] == UInt8(ascii: ",") else { return false }
            i += 1
        }
    }
    private mutating func line(_ depth: Int) { out.append(0x0A); out += [UInt8](repeating: 0x20, count: depth * 2) }
    private mutating func value(_ depth: Int) {
        space()
        guard i < b.count else { return }
        switch b[i] {
        case 0x22: out += string()
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            let object = b[i] == UInt8(ascii: "{"), close = b[i] + 2
            out.append(b[i]); i += 1
            space()
            if i < b.count, b[i] == close { out.append(close); i += 1; return }
            while i < b.count {
                line(depth + 1)
                if object {
                    space(); out += string(); space()
                    i += 1
                    out += [UInt8(ascii: ":"), 0x20]
                }
                value(depth + 1)
                space()
                guard i < b.count, b[i] == UInt8(ascii: ",") else { break }
                out.append(b[i]); i += 1
            }
            line(depth); out.append(close); i += 1
        default:
            while i < b.count, !",]} \n\r\t".utf8.contains(b[i]) { out.append(b[i]); i += 1 }
        }
    }
}

extension JSONValue {
    /// Foundation objects (a request body being built) as JSON.
    static func from(_ any: Any) -> JSONValue {
        switch any {
        case let b as Bool: return .bool(b)
        case let n as Int: return .number(Double(n))
        case let n as Double: return .number(n)
        case let s as String: return .string(s)
        case let a as [Any]: return .array(a.map(from))
        case let o as [String: Any]: return .object(o.mapValues(from))
        case let v as JSONValue: return v
        default: return .null
        }
    }
}
