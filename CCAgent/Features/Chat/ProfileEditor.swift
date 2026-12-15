import SwiftUI

/// Agent Profile's draft (agentOperation.js profileDraftOf, profileChanges, followSetting and
/// profileSave.js): taken when Agent Profile opens, changed by its rows, sent in
/// one save with only what changed, then one question if something waits for a restart.
@MainActor @Observable
final class ProfileEditor {
    var draft: [String: JSONValue] = [:]
    var base: [String: JSONValue] = [:]
    var draftId = ""
    var saving = false
    var conflicts: [String] = []
    var error: String?
    /// The Admin tab's settings the rows follow (/preferences).
    var prefs: JSONValue?
    /// Dialogs while a sheet is open, and after it went (the restart question).
    var confirm: ConfirmRequest?
    var prompt: PromptRequest?
    var pageConfirm: ConfirmRequest?

    enum Ask { case ask, none, hint }

    var dirty: Bool { !base.isEmpty && Self.key(draft) != Self.key(base) }

    subscript(_ k: String) -> JSONValue? {
        get { draft[k] }
        set { draft[k] = newValue }
    }

    func loadPrefs(_ app: AppState) async {
        if prefs == nil, let p = try? await app.client.get("preferences", as: JSONValue.self) { prefs = p }
    }

    /// Taken when a sheet opens; kept when it is the same agent with changes still unsaved.
    func take(_ raw: JSONValue, force: Bool = false) {
        let id = raw["id"]?.string ?? ""
        if !force && id == draftId && dirty { return }
        conflicts = []; error = nil
        draft = Self.draftOf(raw)
        base = draft
        draftId = id
    }

    // MARK: agentOperation.js

    static func draftOf(_ d: JSONValue) -> [String: JSONValue] {
        var o: [String: JSONValue] = [
            "title": d["title"] ?? .string(""), "description": .string(d["description"]?.string ?? ""), "memory": .string(d["memory"]?.string ?? ""),
            "model": d["model"] ?? .null, "effort": d["effort"] ?? .null,
            "access": d["access"].flatMap { $0.object != nil ? $0 : nil } ?? .object(["allow": .array([]), "exclude": .array([]), "domains": .array([])]),
            "profileVersion": d["profileVersion"] ?? .null,
        ]
        if d["subagentsApply"]?.bool == true { o["subagents"] = d["subagents"].flatMap { $0.object != nil ? $0 : nil } ?? .null }
        if d["autoCompactApply"]?.bool == true { o["autoCompact"] = d["autoCompactOwn"]?.bool == true ? (d["autoCompact"] ?? .null) : .string("follow") }
        o["threshold"] = d["thresholdOwn"]?.bool == true ? (d["threshold"] ?? .null) : .null
        o["wrapUp"] = .bool(d["wrapUp"]?.bool != false)
        return o
    }

    static func canonical(_ v: JSONValue?) -> String {
        guard let v else { return "" }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return (try? e.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func key(_ p: [String: JSONValue]) -> String {
        var b = p; b.removeValue(forKey: "profileVersion")
        return canonical(.object(b))
    }

    static func changes(_ draft: [String: JSONValue], _ base: [String: JSONValue]) -> [String: Any] {
        let next = draft, was = base
        var body: [String: Any] = ["profileVersion": draft["profileVersion"]?.any ?? NSNull()]
        for (k, v) in next where k != "profileVersion" && canonical(v) != canonical(was[k]) { body[k] = v.any }
        return body
    }

    // MARK: profileSave.js

    static let fieldNames: [String: (String, String)] = [
        "title": ("Agent 名稱", "Agent name"), "description": ("Description", "Description"), "memory": ("Memory", "Memory"), "model": ("模型", "Model"), "effort": ("Effort", "Effort"),
        "access": ("可存取範圍", "Access"), "subagents": ("子代理模型與 Effort", "Subagent model and effort"),
        "autoCompact": ("自動壓縮時機", "Auto-compact timing"), "threshold": ("Compact 後自動接續", "Continue after compaction"), "wrapUp": ("自動收尾檢查", "Wrap-up check"),
    ]
    static func name(_ k: String) -> String { fieldNames[k].map { L.t($0.0, $0.1) } ?? k }
    var conflictText: String {
        L.t("{fields} 在別處改過了，請確認後再保存。", "{fields} changed elsewhere too. Check and save again.").replacingOccurrences(of: "{fields}", with: conflicts.map(Self.name).joined(separator: L.t("、", ", ")))
    }

    /// One request with everything changed; refused as out of date, the agent is read again
    /// and the changes go onto it (mergeProfile), saved again once when nothing conflicts.
    @discardableResult
    func save(_ app: AppState, _ model: ConversationModel, ask: Ask = .ask, retried: Bool = false, onSaved: (() -> Void)? = nil) async -> JSONValue? {
        guard !saving, !draftId.isEmpty else { return nil }
        if model.operation != nil { app.say(L.t("Agent 正在執行操作，請等它完成後再保存。", "The agent is in the middle of an operation; save once it is done.")); return nil }
        saving = true; error = nil
        let body = Self.changes(draft, base)
        let r: JSONValue
        do { r = try await app.client.call("POST", "conversations/\(draftId)/profile", json: JSONBody(body)) }
        catch let e as APIError where e.status == 409 && e.message.lowercased().contains("profile changed") {
            saving = false
            await mergeStale(app, model, retried: retried, ask: ask, onSaved: onSaved)
            return nil
        } catch { saving = false; self.error = errorText(error); return nil }
        saving = false
        model.applyAgentReply(app, r)
        draft["profileVersion"] = r["profileVersion"] ?? .null
        base = draft; conflicts = []
        onSaved?()
        after(app, model, r, ask: ask)
        return r
    }

    private func mergeStale(_ app: AppState, _ model: ConversationModel, retried: Bool, ask: Ask, onSaved: (() -> Void)?) async {
        guard let fresh = try? await app.client.get("conversations/\(draftId)", as: JSONValue.self) else { return }
        let mine = Self.changes(draft, base)
        let now = Self.draftOf(fresh)
        let was = base
        var merged = now
        var clash: [String] = []
        for k in mine.keys where k != "profileVersion" {
            merged[k] = draft[k]
            let mineK = draft[k]
            if Self.canonical(now[k]) != Self.canonical(was[k]) && Self.canonical(now[k]) != Self.canonical(mineK) { clash.append(k) }
        }
        base = now
        draft = merged
        conflicts = clash
        if clash.isEmpty && !retried { await save(app, model, ask: ask, retried: true, onSaved: onSaved); return }
        if clash.isEmpty { confirm = ConfirmRequest(title: "CC Agent", text: L.t("這個 Agent 的設定剛在別處改過，已合併最新的設定，請再按一次保存。", "This agent's settings just changed elsewhere again. The latest are merged in; press save once more.")) }
        else { confirm = ConfirmRequest(title: "CC Agent", text: conflictText) }
    }

    /// afterProfileSave: a warning, then a toast, or the restart question when something
    /// saved waits for one.
    func after(_ app: AppState, _ model: ConversationModel, _ r: JSONValue, ask: Ask) {
        if let w = r["warning"]?.string, !w.isEmpty { pageConfirm = ConfirmRequest(title: "CC Agent", text: w) }
        let needs = r["restartNeeds"]?["needs"]?.string ?? ""
        let what = (r["restartNeeds"]?["what"]?.array ?? []).compactMap(\.string)
        let waits = (needs == "idle" || needs == "busy") && !what.isEmpty
        if ask == .hint && waits { app.say(L.t("設定已保存", "Settings saved") + " " + L.t("還沒套用，按上方的「重啟」才會生效。", "Not applied yet: press Restart above.")); return }
        if needs == "next-start" && ask == .ask { app.say(L.t("已保存，下次啟動時套用。", "Saved. Applies when the agent next starts.")); return }
        if ask != .ask || !waits { app.say(L.t("設定已保存", "Settings saved")); return }
        app.say(L.t("設定已保存", "Settings saved"))
        let id = r["id"]?.string ?? draftId
        let changed = L.t("這次修改的{what}要重新啟動才會生效。", "The {what} changed here take effect after a restart.").replacingOccurrences(of: "{what}", with: what.map(Self.name).joined(separator: L.t("、", ", ")))
        let q = needs == "idle" ? L.t("現在重新啟動嗎？聊天內容不會不見。", "Start it again now? The chat is kept.") : L.t("agent 正在工作，要在它這次完成後自動重新啟動套用嗎？", "The agent is working. Start it again with them once it is done?")
        let request = ConfirmRequest(title: r["title"]?.string ?? "", text: changed + " " + q, choices: [
            ConfirmChoice(label: L.t("稍後", "Later"), cancel: true) {},
            ConfirmChoice(label: needs == "idle" ? L.t("重新啟動", "Restart") : L.t("好", "OK")) {
                Task { @MainActor in
                    do {
                        let a = try await app.client.call("POST", "conversations/\(id)/profile-apply", json: [:])
                        if a["id"]?.string == id { model.applyAgentReply(app, a) }
                        let said = ["now": L.t("agent 已重新啟動並套用。", "The agent started again with it."), "after-reply": L.t("會在 agent 這次完成後自動重新啟動套用。", "The agent starts again with it once it is done."), "next-start": L.t("下次啟動時套用。", "Applies when it next starts.")]
                        app.say(said[a["profileApply"]?.string ?? ""] ?? L.t("設定已保存", "Settings saved"))
                    } catch { self.pageConfirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
                }
            },
        ])
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(650)); if self.confirm == nil { self.pageConfirm = request } }
    }

    /// 有未保存的修改，要放棄嗎？ true when they may go.
    func askDiscard(_ go: @escaping () -> Void) {
        guard dirty else { go(); return }
        confirm = ConfirmRequest(title: "", text: L.t("有未保存的修改，要放棄嗎？", "There are unsaved changes. Discard them?"), choices: [
            ConfirmChoice(label: L.t("繼續編輯", "Keep editing"), cancel: true) {},
            ConfirmChoice(label: L.t("放棄修改", "Discard"), destructive: true) { [self] in draft = base; conflicts = []; go() },
        ])
    }

    /// profileSave.js guardOperation: unsaved changes are saved first, dropped, or the
    /// operation does not run. `go` gets the save's answer (nil when nothing was saved).
    func guardOperation(_ app: AppState, _ model: ConversationModel, _ kind: String, go: @escaping (JSONValue?) -> Void) {
        guard dirty else { go(nil); return }
        let ask: Ask = ["compact", "import"].contains(kind) ? .ask : ["pause", "handoff"].contains(kind) ? .hint : ["start", "restart"].contains(kind) ? .none : .ask
        confirm = ConfirmRequest(title: "", text: L.t("有未保存的修改，要先保存嗎？", "There are unsaved changes. Save them first?"), choices: [
            ConfirmChoice(label: L.t("保存並繼續", "Save and continue")) { [self] in
                Task { @MainActor in if let r = await save(app, model, ask: ask) { try? await Task.sleep(for: .milliseconds(350)); go(r) } }
            },
            ConfirmChoice(label: L.t("放棄修改", "Discard"), destructive: true) { [self] in draft = base; Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); go(nil) } },
            ConfirmChoice(label: L.t("取消", "Cancel"), cancel: true) {},
        ])
    }
}
