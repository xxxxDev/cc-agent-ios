import Foundation

/// One agent's commands and skills, and what the menu offers for a draft (js/slashMenu.js).
struct SlashCommands {
    var items: [CommandsReply.Item] = []
    var lists: JSONValue?
    var at: Date?
    /// Asked again after a minute, and while no skill is known: a new agent may not have named them yet.
    var fresh: Bool { at.map { Date().timeIntervalSince($0) < 60 } == true && items.contains { $0.kind == "skill" } }

    /// "/name" lists what it starts, the best matches first; after a name and a space, its options.
    func matches(_ draft: String) -> [CommandsReply.Item] {
        guard draft.hasPrefix("/") else { return [] }
        let rest = draft.dropFirst()
        if !rest.contains(where: \.isWhitespace) {
            let q = rest.lowercased()
            let starts = items.filter { i in i.names.contains { $0.hasPrefix(q) } }
            let known = Set(starts.map(\.id))
            return Array((starts + items.filter { i in !known.contains(i.id) && i.names.contains { $0.contains(q) } }).prefix(80))
        }
        guard !draft.contains("\n"), let space = rest.firstIndex(of: " ") else { return [] }
        let name = String(rest[..<space])
        guard name.range(of: "^[a-z][a-z0-9:-]*$", options: .regularExpression) != nil,
              let command = items.first(where: { $0.kind == "terminal" && $0.names.contains(name) }) ?? items.first(where: { $0.kind == "skill" && $0.name == name }),
              var level = command.options?.array, !level.isEmpty else { return [] }
        var words = rest[rest.index(after: space)...].components(separatedBy: " ")
        let typed = words.removeLast()
        for w in words {
            guard let node = level.first(where: { $0["value"]?.string == w }),
                  let next = node["next"]?.array ?? node["then"]?.string.flatMap({ lists?[$0]?.array }) else { return [] }
            level = next
        }
        let prefix = "/" + name + " " + words.map { $0 + " " }.joined()
        func item(_ value: String, _ description: String?, _ open: Bool) -> CommandsReply.Item {
            CommandsReply.Item(name: String((prefix + value).dropFirst()), description: description, hint: nil, label: prefix + value, aliases: nil, options: nil,
                               kind: "option", fill: prefix + value + (open && !value.hasSuffix("=") ? " " : ""), then: open)
        }
        // "key=" typed: that setting's values.
        if let eq = typed.firstIndex(of: "="), let keyed = level.first(where: { $0["value"]?.string == String(typed[...eq]) }), let values = keyed["values"]?.array {
            return Array(values.compactMap(\.string).filter { $0.lowercased().hasPrefix(typed.lowercased()) && $0 != typed }.map { item($0, nil, false) }.prefix(80))
        }
        return Array(level.filter { o in
            let v = o["value"]?.string ?? ""
            return v.lowercased().hasPrefix(typed.lowercased()) && v != typed
        }.map { o in
            item(o["value"]?.string ?? "", o["description"]?.string, ["next", "then", "values"].contains { k in o[k] != nil && o[k]?.isNull == false })
        }.prefix(80))
    }

    /// The terminal command a draft names, by name or alias: a path or a skill is a message.
    func terminal(_ text: String) -> CommandsReply.Item? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = t.range(of: "^/[a-z][a-z0-9-]*(?=\\s|$)", options: .regularExpression) else { return nil }
        let name = String(t[r].dropFirst())
        return items.first { $0.kind == "terminal" && $0.names.contains(name) }
    }
    static func looksLike(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).range(of: "^/[a-z]", options: .regularExpression) != nil }
}
