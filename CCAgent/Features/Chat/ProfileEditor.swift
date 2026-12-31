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
    /// Which draft this is: taken anew or given up, what the earlier one's save still waits for is not its own.
    private var drafts = 0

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
        conflicts = []; error = nil; saving = false
        drafts += 1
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
    func save(_ app: AppState, _ model: ConversationModel, ask: Ask = .ask, onSaved: (() -> Void)? = nil) async -> JSONValue? {
        guard !saving, !draftId.isEmpty else { return nil }
        return await send(app, model, retried: false, ask: ask, onSaved: onSaved)
    }

    /// One press is one save, of what the draft was then: the request, the read after a refusal and
    /// the one more request. `saving` is on until the last of them, so that no other begins in between.
    private func send(_ app: AppState, _ model: ConversationModel, retried: Bool, ask: Ask, onSaved: (() -> Void)?) async -> JSONValue? {
        if model.operation != nil { saving = false; app.say(L.t("Agent 正在執行操作，請等它完成後再保存。", "The agent is in the middle of an operation; save once it is done.")); return nil }
        saving = true; error = nil
        let body = Self.changes(draft, base)
        // The answer counts on the server it was asked of, for the draft it was asked for.
        let seat = app.seat, id = draftId, mine = drafts
        var sent = draft
        let answer: Result<JSONValue, Error>
        do { answer = .success(try await model.viewReply(app) { try await seat.client.call("POST", "conversations/\(id)/profile", json: JSONBody(body), still: { app.holds(seat) && self.drafts == mine }) }) }
        catch { answer = .failure(error) }
        if mine == drafts, app.holds(seat), case .failure(let e as APIError) = answer, e.status == 409, e.message.lowercased().contains("profile changed") {
            await mergeStale(app, model, seat, sent, retried: retried, ask: ask, onSaved: onSaved)
            return nil
        }
        if mine == drafts { saving = false }
        guard app.holds(seat) else { return nil }
        // Given up meanwhile, but it had gone: that it is saved is said, and nothing more is done for it.
        guard mine == drafts else { if let r = try? answer.get() { after(app, model, r, ask: ask) }; return nil }
        let r: JSONValue
        do { r = try answer.get() } catch { self.error = errorText(error); return nil }
        draft["profileVersion"] = r["profileVersion"] ?? .null
        sent["profileVersion"] = r["profileVersion"] ?? .null
        base = sent; conflicts = []
        // Typed on while it was being saved: that is not saved yet, and the page stays. A question
        // would come up under it: what waits for a restart is said instead.
        if !dirty { onSaved?() }
        after(app, model, r, ask: dirty && ask == .ask ? .hint : ask)
        return r
    }

    /// Refused as out of date: the changes go onto the agent as it is now. `sent` is the draft at the
    /// press: with anything typed since, before the refusal or during the read, nothing more goes by
    /// itself, for only the next press says that this is to be saved.
    private func mergeStale(_ app: AppState, _ model: ConversationModel, _ seat: AppState.Seat, _ sent: [String: JSONValue], retried: Bool, ask: Ask, onSaved: (() -> Void)?) async {
        let which = drafts
        let read = try? await seat.client.get("conversations/\(draftId)", as: JSONValue.self)
        guard which == drafts else { return }
        guard let fresh = read, app.holds(seat) else { saving = false; return }
        let typed = Self.key(draft) != Self.key(sent)
        let mine = Self.changes(draft, base)
        let now = Self.draftOf(fresh)
        let was = base
        var merged = now
        var clash: [String] = []
        // What was put back since to how it was before counts too: that is what it is to be now.
        let since = Self.changes(draft, sent)
        for k in Set(mine.keys).union(since.keys) where k != "profileVersion" {
            merged[k] = draft[k]
            let mineK = draft[k]
            if Self.canonical(now[k]) != Self.canonical(was[k]) && Self.canonical(now[k]) != Self.canonical(mineK) { clash.append(k) }
        }
        base = now
        draft = merged
        conflicts = clash
        if clash.isEmpty && !retried && !typed { _ = await send(app, model, retried: true, ask: ask, onSaved: onSaved); return }
        saving = false
        if clash.isEmpty && !dirty { return }
        if clash.isEmpty { confirm = ConfirmRequest(title: "CC Agent", text: L.t("這個 Agent 的設定剛在別處改過，已合併最新的設定，請再按一次保存。", "This agent's settings just changed elsewhere again. The latest are merged in; press save once more.")) }
        else { confirm = ConfirmRequest(title: "CC Agent", text: conflictText) }
    }

    /// afterProfileSave: a warning, then a toast, or the restart question when something
    /// saved waits for one.
    func after(_ app: AppState, _ model: ConversationModel, _ r: JSONValue, ask: Ask) {
        if let w = r["warning"]?.string, !w.isEmpty { let said = ConfirmRequest(title: "CC Agent", text: w); if dirty { confirm = said } else { pageConfirm = said } }
        let needs = r["restartNeeds"]?["needs"]?.string ?? ""
        let what = (r["restartNeeds"]?["what"]?.array ?? []).compactMap(\.string)
        let waits = (needs == "idle" || needs == "busy") && !what.isEmpty
        if ask == .hint && waits { app.say(L.t("設定已保存", "Settings saved") + " " + L.t("還沒套用，按上方的「重啟」才會生效。", "Not applied yet: press Restart above.")); return }
        if needs == "next-start" && ask == .ask { app.say(L.t("已保存，下次啟動時套用。", "Saved. Applies when the agent next starts.")); return }
        if ask != .ask || !waits { app.say(L.t("設定已保存", "Settings saved")); return }
        app.say(L.t("設定已保存", "Settings saved"))
        let id = r["id"]?.string ?? draftId, seat = app.seat
        let changed = L.t("這次修改的{what}要重新啟動才會生效。", "The {what} changed here take effect after a restart.").replacingOccurrences(of: "{what}", with: what.map(Self.name).joined(separator: L.t("、", ", ")))
        let q = needs == "idle" ? L.t("現在重新啟動嗎？聊天內容不會不見。", "Start it again now? The chat is kept.") : L.t("agent 正在工作，要在它這次完成後自動重新啟動套用嗎？", "The agent is working. Start it again with them once it is done?")
        let request = ConfirmRequest(title: r["title"]?.string ?? "", text: changed + " " + q, choices: [
            ConfirmChoice(label: L.t("稍後", "Later"), cancel: true) {},
            ConfirmChoice(label: needs == "idle" ? L.t("重新啟動", "Restart") : L.t("好", "OK")) {
                Task { @MainActor in
                    guard app.holds(seat) else { return }
                    do {
                        let a = try await model.viewReply(app, belongs: { $0["id"]?.string == id }) { try await seat.client.call("POST", "conversations/\(id)/profile-apply", json: [:], still: app.still(seat)) }
                        let said = ["now": L.t("agent 已重新啟動並套用。", "The agent started again with it."), "after-reply": L.t("會在 agent 這次完成後自動重新啟動套用。", "The agent starts again with it once it is done."), "next-start": L.t("下次啟動時套用。", "Applies when it next starts.")]
                        if app.holds(seat) { app.say(said[a["profileApply"]?.string ?? ""] ?? L.t("設定已保存", "Settings saved")) }
                    } catch { if app.holds(seat) { self.pageConfirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) } }
                }
            },
        ])
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(650)); if self.confirm == nil, app.holds(seat) { self.pageConfirm = request } }
    }

    private func giveUp() { draft = base; conflicts = []; saving = false; drafts += 1 }

    /// 有未保存的修改，要放棄嗎？ true when they may go.
    func askDiscard(_ go: @escaping () -> Void) {
        guard dirty else { go(); return }
        confirm = ConfirmRequest(title: "", text: L.t("有未保存的修改，要放棄嗎？", "There are unsaved changes. Discard them?"), choices: [
            ConfirmChoice(label: L.t("繼續編輯", "Keep editing"), cancel: true) {},
            ConfirmChoice(label: L.t("放棄修改", "Discard"), destructive: true) { [self] in giveUp(); go() },
        ])
    }

    /// profileSave.js guardOperation: unsaved changes are saved first, dropped, or the
    /// operation does not run. `go` gets the save's answer (nil when nothing was saved). The answer
    /// is for the draft asked about, on the server it was asked on: with another of either nothing is
    /// saved, dropped or run, nor when that changes before the operation starts.
    func guardOperation(_ app: AppState, _ model: ConversationModel, _ kind: String, go: @escaping (JSONValue?) -> Void) {
        guard dirty else { go(nil); return }
        let seat = app.seat, mine = drafts
        let ask: Ask = ["compact", "import"].contains(kind) ? .ask : ["pause", "handoff"].contains(kind) ? .hint : ["start", "restart"].contains(kind) ? .none : .ask
        confirm = ConfirmRequest(title: "", text: L.t("有未保存的修改，要先保存嗎？", "There are unsaved changes. Save them first?"), choices: [
            ConfirmChoice(label: L.t("保存並繼續", "Save and continue")) { [self] in
                Task { @MainActor in
                    guard app.holds(seat), mine == drafts, let r = await save(app, model, ask: ask) else { return }
                    try? await Task.sleep(for: .milliseconds(350))
                    if app.holds(seat), mine == drafts { go(r) }
                }
            },
            ConfirmChoice(label: L.t("放棄修改", "Discard"), destructive: true) { [self] in
                guard app.holds(seat), mine == drafts else { return }
                giveUp()
                let left = drafts
                Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); if app.holds(seat), left == drafts { go(nil) } }
            },
            ConfirmChoice(label: L.t("取消", "Cancel"), cancel: true) {},
        ])
    }
}
