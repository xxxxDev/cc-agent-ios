import Foundation

/// The model and effort choices (js/agent-models.js): an admin gets Fable and the CLI's full
/// effort range, everyone else the production models and two efforts. Every agent starts with
/// native Claude Code; server/agentProfile.js enforces the same split.
enum ModelNames {
    static let labels: [String: String] = [
        "claude-sonnet-5": "Sonnet 5", "claude-opus-5": "Opus 5", "claude-fable-5-1": "Fable 5.1", "claude-fable-5-2": "Fable 5.2",
        "claude-opus-5-5": "Opus 5.5", "claude-sonnet-5-5": "Sonnet 5.5", "claude-haiku-5-5": "Haiku 5.5",
    ]
    static let efforts = ["low": "Low", "medium": "Medium", "high": "High", "xhigh": "X-High", "max": "Max"]
    private static let memberModels = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
    static func models(admin: Bool) -> [String] { (admin ? ["claude-fable-5-2"] : []) + memberModels }
    static func effortList(admin: Bool) -> [String] { admin ? ["low", "medium", "high", "xhigh", "max"] : ["medium", "high"] }
    /// agent-models.js modelLabel.
    static func label(_ m: String?) -> String { labels[m ?? ""] ?? (m ?? "") }
    static func effortLabel(_ e: String?) -> String { efforts[e ?? ""] ?? (e ?? "") }

    /// agent-models.js withCurrent: a setting already on the agent stays listed even when the
    /// current role could not choose it.
    private static func withCurrent(_ list: [String], _ current: String?) -> [String] {
        guard let c = current, !c.isEmpty, !list.contains(c) else { return list }
        return list + [c]
    }
    static func models(admin: Bool, current: String?) -> [String] {
        withCurrent(models(admin: admin), (current ?? "").hasPrefix("claude-") ? current : nil)
    }
    static func efforts(admin: Bool, current: String?) -> [String] { withCurrent(effortList(admin: admin), current) }
}

/// What a scoped agent may do, under its fields (AgentProfileFields.vue mcp-note).
enum AccessNotes {
    static var auto: String { L.t("這個 Agent 以 auto mode 執行：範圍外的檔案一律讀寫不到；讀取網頁只能連到「允許的網站」，其他網站由 CC Agent 擋下（Bash 照沙盒的網站清單、不擋解析到私有位址的名稱；網頁搜尋不受限；同一網站的 www. 轉址、檢查後改變解析位址、檢查逾時這幾種情況擋不到）；MCP 只有勾選的能用，claude.ai 的（用你的帳號）也一樣。本機的 MCP（例如 excel、word）要勾選才會載入，而且在範圍限制之外執行，選了它，這個 Agent 就能透過它讀寫範圍外的檔案。", "This agent runs in auto mode: files outside its scope stay out of reach; web fetches reach only the allowed websites and CC Agent blocks the rest (Bash follows the sandbox's site list and does not refuse a name that resolves to a private address; web search is not limited; a same-site www. redirect, a site changing its address after the check and a check that times out are not caught); it uses only the ticked MCP servers, claude.ai ones (your account) included. A local MCP server (excel, word) loads only when ticked and runs outside the scope: choosing it lets this agent read and write files outside it through that server.") }
    static var workspace: String { L.t("預設只有這個 Agent 自己的工作區。範圍外的動作會被擋下，並開一張報告單給管理員。", "By default an agent reaches only its own workspace. Anything outside its access is refused and reported to an admin.") }
}

extension String {
    /// A field's maxlength, counted as the PWA's inputs count it.
    func atMost(_ n: Int) -> String {
        guard utf16.count > n else { return self }
        var out = "", left = n
        for c in self { let w = String(c).utf16.count; if w > left { break }; out.append(c); left -= w }
        return out
    }
}
