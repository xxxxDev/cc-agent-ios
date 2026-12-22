import Foundation

/// The Claude models the menus offer (js/agent-models.js claudeModels): the ones Claude Code's own
/// menu lists, as the server reads them (preferences.claudeModels, in menu order). Only an admin can
/// read /preferences; anyone else, and a server that does not send the lists, gets the built-in ones.
/// Those stay at 5.5: a server without the lists refuses a newer model, and one with them still takes 5.5.
struct ClaudeModels: Equatable, Sendable {
    let admin: [String]
    let member: [String]

    static let builtIn = ClaudeModels(admin: ["claude-opus-5-5", "claude-fable-5-2", "claude-sonnet-5-5", "claude-haiku-5-5"],
                                      member: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"])

    private init(admin: [String], member: [String]) { self.admin = admin; self.member = member }

    /// takeClaudeModels: both lists as sent, or the built-in pair when either is not one.
    init(_ prefs: JSONValue?) {
        func list(_ v: JSONValue?) -> [String]? {
            guard let a = v?.array, !a.isEmpty else { return nil }
            let ids = a.compactMap(\.string).filter { $0.hasPrefix("claude-") }
            return ids.count == a.count ? ids : nil
        }
        if let a = list(prefs?["claudeModels"]?["admin"]), let m = list(prefs?["claudeModels"]?["member"]) { self.init(admin: a, member: m) }
        else { self = .builtIn }
    }

    /// The role's list; a Claude model already on the agent stays listed even when it is not in it.
    func list(admin isAdmin: Bool, current: String? = nil) -> [String] {
        let base = isAdmin ? admin : member
        guard let c = current, c.hasPrefix("claude-"), !base.contains(c) else { return base }
        return base + [c]
    }

    /// newestClaude: the Opus or Sonnet a new agent starts on.
    func newest(_ family: String) -> String {
        (admin + Self.builtIn.admin).first { $0.hasPrefix("claude-\(family)-") } ?? admin[0]
    }

    /// claudeLabel: claude-opus-5-6 is Opus 5.6, claude-haiku-4-5-20251001 Haiku 4.5; nil for any other id.
    static func label(_ id: String) -> String? {
        guard let m = id.wholeMatch(of: /claude-([a-z]+)-([0-9]{1,2}(?:-[0-9]{1,2})*)(?:-[0-9]{8})?/) else { return nil }
        return m.1.prefix(1).uppercased() + m.1.dropFirst() + " " + m.2.replacingOccurrences(of: "-", with: ".")
    }
}
