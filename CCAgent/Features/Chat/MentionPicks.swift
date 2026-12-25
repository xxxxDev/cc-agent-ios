import Foundation

/// One name picked from the "@" menu, tied to the place of its "@" in the draft (mentionMenu.js):
/// at counts UTF-16 units, as the server's string offsets do. Everyone (a group's All) is id "all".
struct MentionPick: Hashable, Sendable {
    let id: String
    let title: String
    var at: Int
    var json: [String: Any] { ["id": id, "title": title, "at": at] }
}

/// mentionMenu.js: where picks stand while the draft is edited, and how a group reads the name a
/// message opens with (agentStore groupLeading).
enum MentionPicks {
    /// What may follow a whole name: the end, a space or a punctuation mark.
    private static let ends = try! NSRegularExpression(pattern: "^($|[\\s,，。.!！?？:：;；、)）])")
    static func endsName(_ rest: String) -> Bool {
        ends.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) != nil
    }

    /// A pick still stands while its place holds "@" and its name, as a whole name.
    static func holds(_ text: String, _ m: MentionPick) -> Bool {
        let s = text as NSString, name = "@" + m.title, n = (name as NSString).length
        guard m.at >= 0, m.at + n <= s.length else { return false }
        if m.at > 0, let c = Unicode.Scalar(s.character(at: m.at - 1)), !CharacterSet.whitespacesAndNewlines.contains(c) { return false }
        guard s.substring(with: NSRange(location: m.at, length: n)) == name else { return false }
        return endsName(s.substring(from: m.at + n))
    }

    /// The picks after an edit that replaced [at, at + gone) with `put` units: those before it
    /// stay, those after it move with the text, and one it cut into goes.
    static func moved(_ list: [MentionPick], at: Int, gone: Int, put: Int) -> [MentionPick] {
        list.compactMap { m in
            let end = m.at + 1 + (m.title as NSString).length
            if end <= at { return m }
            if m.at >= at + gone { var x = m; x.at = m.at - gone + put; return x }
            return nil
        }
    }

    /// Where an edit was, from the text before and after it. Typed or deleted where the text
    /// repeats ("@QA @QA", one of them deleted), it could have been in more than one place: the
    /// caret after the edit says which; not known, a pick whose place differs between them goes.
    static func remap(_ list: [MentionPick], was: String, now: String, caret: Int?) -> [MentionPick] {
        guard was != now, !list.isEmpty else { return list }
        let a = Array(was.utf16), b = Array(now.utf16), lo0 = min(a.count, b.count)
        var p = 0; while p < lo0 && a[p] == b[p] { p += 1 }
        var s = 0; while s < lo0 && a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
        if p + s < lo0 { return moved(list, at: p, gone: a.count - s - p, put: b.count - s - p) }
        let gone = max(0, a.count - b.count), put = max(0, b.count - a.count), lo = max(0, lo0 - s)
        if let c = caret {
            let at = c - put
            if at >= lo && at <= p { return moved(list, at: at, gone: gone, put: put) }
        }
        let first = moved(list, at: lo, gone: gone, put: put), last = moved(list, at: p, gone: gone, put: put)
        return first.filter { m in last.contains { $0.id == m.id && $0.at == m.at } }
    }

    /// The picks still standing, with their places in the text as sent (trimmed), in the order of
    /// their places.
    static func forSend(_ picks: [MentionPick], draft: String) -> [MentionPick] {
        let lead = (draft as NSString).length - (trimLeading(draft) as NSString).length
        return picks.filter { holds(draft, $0) }.map { var m = $0; m.at -= lead; return m }.sorted { $0.at < $1.at }
    }
    static func trimLeading(_ s: String) -> String { String(s.drop { $0.isWhitespace || $0.isNewline }) }

    /// What follows `name` when the text opens with it, unit for unit, as the server's startsWith
    /// reads it. "é" can be one unit or two: Swift's hasPrefix takes either for the other, and the
    /// length of one then does not cut the other.
    static func rest(_ text: String, after name: String) -> String? {
        guard text.utf16.starts(with: name.utf16) else { return nil }
        return (text as NSString).substring(from: name.utf16.count)
    }

    /// A group member a "@name /command" draft is for (GroupRoomPage.vue slashTarget): the member
    /// picked for the opening name while still in the group under that name; typed by hand, only
    /// when exactly one member's whole name opens the text and it could not be everyone (@All).
    static func commandMember(_ text: String, picks: [MentionPick], members: [(id: String, title: String)]) -> (id: String, prefix: String)? {
        guard text.hasPrefix("@") else { return nil }
        func command(_ id: String, _ title: String) -> (id: String, prefix: String)? {
            let prefix = "@" + title + " "
            return rest(text, after: prefix)?.hasPrefix("/") == true ? (id, prefix) : nil
        }
        if let first = picks.first(where: { $0.at == 0 && holds(text, $0) }) {
            guard first.id != "all", members.contains(where: { $0.id == first.id && $0.title == first.title }) else { return nil }
            return command(first.id, first.title)
        }
        let can = members.filter { m in !m.title.isEmpty && rest(text, after: "@" + m.title).map(endsName) == true }
        guard can.count == 1, can[0].title.lowercased() != "all" else { return nil }
        if text.lowercased().hasPrefix("@all"), endsName((text as NSString).substring(from: 4)) { return nil }
        return command(can[0].id, can[0].title)
    }
}
