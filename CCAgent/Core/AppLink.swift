import Foundation

/// ccagent:// addresses, after the PWA's own (agentUrl.js, navigation.js):
/// ccagent://agents/<id>, ccagent://groups/<id>, a tab (ccagent://schedules and so on), and
/// the ?conversation= and ?group= forms. They only move to a page; nothing else is taken.
enum AppLink: Equatable {
    case agent(String), group(String), tab(String)

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "ccagent", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func id(_ s: String?) -> String? {
            guard let s = s?.lowercased(), s.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil else { return nil }
            return s
        }
        let host = (c.host ?? "").lowercased(), rest = c.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { id(c.queryItems?.first { $0.name == name }?.value) }
        if let g = query("group") { self = .group(g); return }
        if let a = query("conversation") { self = .agent(a); return }
        switch host {
        case "agents", "agent":
            if rest.isEmpty { self = .tab("chat") } else if rest.count == 1, let a = id(rest[0]) { self = .agent(a) } else { return nil }
        case "groups", "group":
            guard rest.count == 1, let g = id(rest[0]) else { return nil }
            self = .group(g)
        case "schedules", "terminal", "settings", "admin":
            guard rest.isEmpty else { return nil }
            self = .tab(host)
        default: return nil
        }
    }
}
