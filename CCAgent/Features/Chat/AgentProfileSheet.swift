import SwiftUI
import PhotosUI

/// Agent Profile on a phone (AgentProfilePanel.vue with AgentProfileFields.vue in the info
/// popup): ✕, the title and 保存; the operations as icon buttons, the picture, the folded name,
/// description and memory, model and effort, the compact rows, the scope,
/// the peer link, the reports and 工程診斷資訊. Rows change the draft; 保存 sends it.
struct AgentProfileSheet: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    let model: ConversationModel
    @Bindable var editor: ProfileEditor
    /// Opened from the usage view at 自動壓縮時機: that choice opens by itself.
    var autoCompactFirst = false
    var openReports: (String, String) -> Void

    @State private var openFold: Set<String> = []
    @State private var scope = UserAgentAccessDraft(.object([:]))
    @State private var mcpOptions: [JSONValue] = []
    @State private var peer: PeerDraft?
    @State private var peers: [JSONValue] = []
    @State private var subagentSheet = false
    @State private var photo: PhotosPickerItem?
    @State private var diagOpen = false
    @State private var copied = false
    /// The server a diagnostic report was sent to, and the one a report is on its way to: the
    /// button says so only while that server's view is the one showing.
    @State private var reported: APIClient?
    @State private var reporting: APIClient?
    @State private var dialogs = AdminPageDialogs()

    private var raw: JSONValue { model.detail?.raw ?? .object([:]) }
    private var isAdmin: Bool { app.user?.isAdmin == true }
    private var full: Bool { editor["access"]?["full"]?.bool == true }

    var body: some View {
        PanelStack {
            ScrollView {
                VStack(spacing: 10) {
                    actionButtons
                    if isAdmin {
                        if app.agentAvatars { pictureRow }
                        adminFields
                    } else {
                        memberFields
                    }
                    if isAdmin {
                        if raw["sessionModel"]?.string == nil {
                            footer(L.t("既有 session 沿用原設定，儲存模型設定後套用。", "This existing session uses its original settings until you save the model settings."))
                        }
                    } else {
                        footer(L.t("Agent 設定由管理員調整；如需變更，請聯絡 CC Agent 管理員。", "An admin sets up this agent; to change it, contact your CC Agent admin."))
                    }
                    if isAdmin, peer != nil { peerCard }
                    if isAdmin {
                        SRow(icon: "lock_shield", title: L.t("這個 Agent 的報告單", "This agent's scope reports"), chevron: true) { _ in
                            editor.askDiscard { dismiss(); openReports(raw["id"]?.string ?? "", raw["title"]?.string ?? "") }
                        }
                        .accessibilityIdentifier("profile.reports")
                    }
                    diagnostics
                    if !editor.conflicts.isEmpty { Text(editor.conflictText).font(.system(size: 15)).foregroundStyle(DP.orange).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 5) }
                    if let e = editor.error { Text(e).font(.system(size: 15)).foregroundStyle(DP.red).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 5) }
                }
                .padding(.horizontal, 25)
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(DP.page.ignoresSafeArea())
            .sheetBar("Agent Profile") {
                Button { editor.askDiscard { dismiss() } } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close"))
            } trailing: {
                if isAdmin {
                    Button { Task { await editor.save(app, model) { dismiss() } } } label: { F7("floppy_disk") }
                        .disabled(!editor.dirty || editor.saving || (editor["title"]?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel(L.t("保存", "Save"))
                        .accessibilityIdentifier("profile.save")
                }
            }
            .confirmDialog($editor.confirm)
            .promptDialog($editor.prompt)
            .confirmDialog($dialogs.confirm)
            .promptDialog($dialogs.prompt)
            .problemDialog(model)
            .overlay { if app.glassMenu != nil { GlassMenuLayer(menu: Bindable(app).glassMenu) } }
            .overlay(alignment: .bottom) { if let t = app.toast { ToastView(text: t).padding(.bottom, 30).allowsHitTesting(false) } }
            .sheet(isPresented: $subagentSheet) {
                let v = editor["subagents"]
                SubagentSheet(title: (raw["title"]?.string ?? "") + " " + L.t("的子代理模型與 Effort", "subagent model and effort"),
                              text: L.t("只套用在這個 agent。選「跟隨管理設定」就照管理頁的設定。改了要等 agent 重新啟動才生效。", "For this agent only. Follow the Admin setting to use the admin page's. Applies when the agent next starts."),
                              value: (v?.isNull == false ? v : nil) ?? raw["subagentDefault"] ?? .object([:]), models: ClaudeModels(editor.prefs).admin,
                              follows: v?.isNull != false, okText: L.t("好", "OK")) { next in
                    editor["subagents"] = next.map(JSONValue.from) ?? .null
                }
            }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
        .pushDismissDisabled(editor.dirty) { editor.askDiscard { dismiss() } }
        // The other machine's list comes in by itself, and an untouched draft follows the agent.
        .onChange(of: app.changeTick) { _, _ in
            guard isAdmin, raw["peerLink"] != nil else { return }
            Task { if let r: JSONValue = try? await app.client.get("peer-link") { peers = r["peers"]?.array ?? [] } }
        }
        .onChange(of: raw["peerLink"]) { was, now in
            if let p = peer, p.same(PeerDraft(was)) { peer = PeerDraft(now) }
        }
        .task {
            await editor.loadPrefs(app)
            editor.take(raw)
            scope = scopeOf(editor["access"])
            peer = PeerDraft(raw["peerLink"])
            if isAdmin {
                if let r: JSONValue = try? await app.client.get("agent-mcp-options") { mcpOptions = r["options"]?.array ?? [] }
                if raw["peerLink"] != nil, let r: JSONValue = try? await app.client.get("peer-link") { peers = r["peers"]?.array ?? [] }
            }
            if autoCompactFirst {
                try? await Task.sleep(for: .milliseconds(450))
                chooseAutoCompact(CGPoint(x: 300, y: 420))
            }
        }
        .onChange(of: scope) { _, s in
            if scopeOf(editor["access"]).shape != s.shape {
                var a = JSONValue.from(s.access).object ?? [:]
                if full { a["full"] = .bool(true) } else { a.removeValue(forKey: "full") }
                editor["access"] = .object(a)
            }
        }
        .onChange(of: editor["model"]?.string) { _, _ in fitEngine() }
        .onChange(of: editor.prefs == nil) { _, _ in fitEngine() }
        .onChange(of: photo) { _, item in if let item { Task { await upload(item) } } }
    }

    // The page's cards stand 25 in; a footer's text 20 in, as the PWA's block footer.
    private func footer(_ t: String) -> some View { SBlockFooter(text: t).padding(.horizontal, -25).padding(.top, -2) }

    // MARK: operations (profile-actions)

    private struct ActionButton: Identifiable { let key: String; let short: String; let icon: String; let label: String; let off: Bool; var id: String { key } }

    private var buttons: [ActionButton] {
        let ph = raw["phase"]?.string ?? ""
        let connected = raw["connected"]?.bool == true
        let stopped = ["stopped", "error"].contains(ph)
        let canStart = stopped || (!connected && !["starting", "busy", "handing-off"].contains(ph))
        let canRestart = !["stopped", "error", "starting", "handing-off"].contains(ph)
        var b = [ActionButton(key: "start", short: L.t("啟動", "Start"), icon: "play_circle", label: L.t("啟動", "Start"), off: !canStart),
                 ActionButton(key: "restart", short: L.t("重啟", "Restart"), icon: "arrow_clockwise_circle", label: L.t("重啟", "Restart"), off: !canRestart),
                 ActionButton(key: "pause", short: L.t("暫停", "Pause"), icon: "pause_circle", label: L.t("暫停執行", "Pause"), off: stopped)]
        b.append(ActionButton(key: "handoff", short: L.t("接續", "Continue"), icon: "arrow_2_circlepath", label: L.t("接續到新 session", "Continue in a new session"), off: ph == "busy"))
        if raw["mode"]?.string == "claude" {
            b.append(ActionButton(key: "import", short: L.t("讀取", "Load"), icon: "arrow_down_doc", label: L.t("讀取 session 既有對話", "Load earlier turns from the session"), off: false))
            b.append(ActionButton(key: "compact", short: L.t("壓縮", "Compact"), icon: "arrow_down_right_arrow_up_left", label: L.t("執行一次 compact", "Compact now"), off: ph != "ready"))
        }
        // A demo agent (no Claude behind it) can act a compact out, as in the PWA.
        if raw["mode"]?.string == "demo" {
            b.append(ActionButton(key: "simulate", short: L.t("模擬", "Simulate"), icon: "arrow_2_circlepath", label: L.t("模擬一次 compact", "Simulate compaction"), off: false))
        }
        return b
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            ForEach(buttons) { b in
                Button { editor.guardOperation(app, model, b.key) { saved in run(b.key, saved) } } label: {
                    VStack(spacing: 3) {
                        F7(b.icon, size: 22)
                        Text(b.short).font(.system(size: 12)).lineLimit(1)
                    }
                    .foregroundStyle(DP.text)
                    .frame(maxWidth: 72).frame(height: 54)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.24)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!b.off).opacity(b.off ? 0.3 : 1)
                .accessibilityAddTraits(b.off ? .isStaticText : [])
                .accessibilityLabel(b.label)
                .accessibilityIdentifier("profile.action." + b.key)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, -6)
        .padding(.top, 12).padding(.bottom, 6)
    }

    private func run(_ key: String, _ saved: JSONValue?) {
        let seat = app.seat
        switch key {
        case "start": Task { await model.operate(app, "start") }
        case "restart":
            editor.confirm = ConfirmRequest(title: L.t("重啟", "Restart"), text: L.t("重啟會中斷執行中的回覆，並接回同一個 session。聊天紀錄仍會保留。", "Restarting stops a reply in progress and resumes the same session. The chat is kept."), action: L.t("好", "OK"), ok: {
                Task { await model.operate(app, "restart") }
            }, cancel: {
                // A saved change that waits for a restart is still asked about.
                if let saved, app.holds(seat) { editor.after(app, model, saved, ask: .ask) }
            })
        case "pause":
            editor.confirm = ConfirmRequest(title: L.t("暫停執行", "Pause"), text: L.t("暫停會中斷執行中的回覆。聊天紀錄仍會保留。", "Pausing interrupts the current reply. Chat history will be kept."), action: L.t("好", "OK")) {
                Task { await model.stop(app) }
            }
        case "handoff":
            let s = raw["handoffSetting"]
            let recent = s?["recent"]?.int ?? 12, maxN = s?["max"]?.int ?? 50
            if s?["ask"]?.bool == false {
                editor.confirm = ConfirmRequest(title: L.t("接續對話", "Continue conversation"), text: L.t("保存記憶並帶上最近的訊息，接續到新的 Claude session？", "Save memory and carry the recent messages, then continue in a new Claude session?") + "（" + AdminView.handoffCount(recent) + "）", action: L.t("好", "OK")) {
                    Task { await model.operate(app, "rotate", body: ["recent": recent]) }
                }
            } else {
                editor.prompt = PromptRequest(title: L.t("接續對話", "Continue conversation"), text: L.t("保存記憶並接續到新的 Claude session。要帶上最近幾則訊息？", "Save memory and continue in a new Claude session. How many recent messages to carry?") + "（0～\(maxN)）", value: String(recent), keyboard: .numberPad) { v in
                    let t = v.trimmingCharacters(in: .whitespaces)
                    if let n = Int(t), t.allSatisfy(\.isNumber), n <= maxN { Task { await model.operate(app, "rotate", body: ["recent": n]) } }
                    else { dialogs.alert(L.t("請輸入 0 到 ", "Enter a number from 0 to ") + String(maxN), title: L.t("接續對話", "Continue conversation")) }
                }
            }
        case "import": Task { await model.importHistory(app) }
        case "compact": Task { await model.operate(app, "compact") }
        case "simulate": Task { await model.operate(app, "simulate-compact") }
        default: break
        }
    }

    // MARK: picture

    private var pictureRow: some View {
        HStack(spacing: 8) {
            AvatarView(path: raw["avatar"]?.string, size: 36, look: .bare(36 * 0.38))
            Spacer(minLength: 0)
            if raw["avatar"]?.string?.isEmpty == false {
                Button { resetAvatar() } label: { pill("arrow_counterclockwise", L.t("還原", "Reset")) }
                    .buttonStyle(.plain).accessibilityLabel(L.t("還原預設圖像", "Use the default picture"))
            }
            PhotosPicker(selection: $photo, matching: .images) { ProfilePill(icon: "photo", label: L.t("上傳", "Upload")) }
                .buttonStyle(.plain).accessibilityLabel(L.t("上傳圖像", "Upload a picture"))
                .accessibilityIdentifier("profile.avatar.upload")
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
        .dpCard()
    }

    private func pill(_ icon: String, _ label: String) -> ProfilePill { ProfilePill(icon: icon, label: label) }
}

/// .profile-pill: 28 pt, the icon at 17 and the label at 13 on a grey capsule.
struct ProfilePill: View {
    let icon: String
    let label: String
    var body: some View {
        HStack(spacing: 5) { F7(icon, size: 17); Text(label).font(.system(size: 13)) }
            .foregroundStyle(DP.text)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.24)))
    }
}

extension AgentProfileSheet {
    /// agentOperation.js squarePicture: a centred square, at most 256 px, as PNG.
    private func upload(_ item: PhotosPickerItem) async {
        photo = nil
        let seat = app.seat, id = raw["id"]?.string ?? ""
        let data = try? await item.loadTransferable(type: Data.self)
        // Reading it can take a while (a photo in iCloud): the server it was picked for is left, and it goes nowhere.
        guard app.holds(seat) else { return }
        guard let data, let img = UIImage(data: data), !id.isEmpty else {
            dialogs.alert(L.t("無法讀取這張圖片", "This picture could not be read")); return
        }
        let px = img.size.applying(.init(scaleX: img.scale, y: img.scale))
        let side = min(px.width, px.height), size = min(256, side)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: fmt).pngData { _ in
            let k = size / side
            img.draw(in: CGRect(x: -(px.width - side) / 2 * k, y: -(px.height - side) / 2 * k, width: px.width * k, height: px.height * k))
        }
        do {
            _ = try await model.viewReply(app) {
                let (d, _) = try await seat.client.send(seat.client.makeRequest("POST", "conversations/\(id)/avatar", body: png, contentType: "application/octet-stream"), still: app.still(seat))
                return (try? JSONDecoder().decode(JSONValue.self, from: d)) ?? .null
            }
            if app.holds(seat) { app.say(L.t("Agent 圖像已更新", "Agent picture updated")) }
        } catch { if app.holds(seat) { dialogs.alert(errorText(error)) } }
    }

    private func resetAvatar() {
        guard let id = raw["id"]?.string else { return }
        let seat = app.seat
        editor.confirm = ConfirmRequest(title: L.t("還原預設圖像", "Use the default picture"), text: L.t("改回預設的 Agent 圖示？", "Go back to the default agent picture?"), action: L.t("好", "OK")) {
            Task {
                guard app.holds(seat) else { return }
                do { _ = try await model.viewReply(app) { try await seat.client.call("DELETE", "conversations/\(id)/avatar", still: app.still(seat)) } }
                catch { if app.holds(seat) { dialogs.alert(errorText(error)) } }
            }
        }
    }

    // MARK: the fields

    private func text(_ k: String, max: Int) -> Binding<String> {
        Binding(get: { editor[k]?.string ?? "" }, set: { editor[k] = .string($0.atMost(max)) })
    }
    private func lengthLabel(_ s: String?) -> String {
        let n = (s ?? "").count
        return n > 0 ? n.formatted() + " " + L.t("字", n == 1 ? "character" : "characters") : L.t("未填", "empty")
    }

    @ViewBuilder private var adminFields: some View {
        FoldCard(title: L.t("Agent 名稱", "Agent name"), after: editor["title"]?.string ?? "", quiet: true, axId: "profile.fold.name", open: foldBinding("name")) {
            TextField(L.t("輸入 Agent 名稱", "Enter agent name"), text: text("title", max: 80)).font(.system(size: 17)).foregroundStyle(DP.text)
                .accessibilityIdentifier("profile.title")
        }
        FoldCard(title: "Description", after: lengthLabel(editor["description"]?.string), open: foldBinding("description")) {
            TextField(L.t("這個 Agent 的用途（選填）", "Describe what this agent is for (optional)"), text: text("description", max: 4000), axis: .vertical).lineLimit(6...14).font(.system(size: 17))
        }
        FoldCard(title: "Memory", after: lengthLabel(editor["memory"]?.string), open: foldBinding("memory")) {
            TextField(L.t("針對這個 agent，你想要讓他長久記憶的內容（選填）", "What would you like this agent to remember long-term? (optional)"), text: text("memory", max: 20000), axis: .vertical).lineLimit(8...18).font(.system(size: 17))
        }
        modelEffort
        compactRows
        fullRow
        if !full {
            AccessScopeFields(draft: $scope, choices: mcpChoices)
                .padding(.horizontal, -25).padding(.top, -10)
            footer(AccessNotes.auto)
            footer(AccessNotes.workspace)
        }
    }

    /// A member reads what the admin set (AgentProfileFields readonly).
    @ViewBuilder private var memberFields: some View {
        SRow(title: L.t("Agent 名稱", "Agent name"), after: raw["title"]?.string ?? "")
        SRow(title: L.t("模型與 Effort", "Model and effort"), after: ModelNames.label(raw["model"]?.string) + " · " + ModelNames.effortLabel(raw["effort"]?.string))
        if let d = raw["description"]?.string, !d.isEmpty {
            FoldCard(title: "Description", after: lengthLabel(d), open: foldBinding("description")) { Text(d).font(.system(size: 17)).foregroundStyle(DP.text).textSelection(.enabled) }
        }
        if let m = raw["memory"]?.string, !m.isEmpty {
            FoldCard(title: "Memory", after: lengthLabel(m), open: foldBinding("memory")) { Text(m).font(.system(size: 17)).foregroundStyle(DP.text).textSelection(.enabled) }
        }
        let n = (raw["access"]?["allow"]?.array?.count ?? 0) + (raw["access"]?["readOnly"]?.array?.count ?? 0), all = raw["access"]?["full"]?.bool == true
        SRow(title: L.t("可存取範圍", "Access"), after: all ? L.t("完整權限", "Full access") : n > 0 ? L.t("工作區＋\(n) 個資料夾", "Workspace + \(n) folders") : L.t("只有工作區", "Workspace only"))
        if !all { footer(AccessNotes.workspace) }
    }

    private func foldBinding(_ k: String) -> Binding<Bool> {
        Binding(get: { openFold.contains(k) }, set: { if $0 { openFold.insert(k) } else { openFold.remove(k) } })
    }
    /// Model and Effort, one card each, half the width each (AgentProfileFields.vue model-effort).
    @ViewBuilder private var modelEffort: some View {
        let m = editor["model"]?.string ?? "", e = editor["effort"]?.string ?? ""
        let models = ClaudeModels(editor.prefs).list(admin: isAdmin, current: m)
        let efforts = ModelNames.efforts(admin: isAdmin, current: e)
        HStack(spacing: 10) {
            selectCard(L.t("模型", "Model"), ModelNames.label(m)) { at in
                app.glassMenu = .choose(at: at, models.map { ($0, ModelNames.label($0)) }, selected: m) { v in pickEngine("model", v) }
            }
            .accessibilityIdentifier("profile.model")
            selectCard("Effort", ModelNames.effortLabel(e)) { at in
                app.glassMenu = .choose(at: at, efforts.map { ($0, ModelNames.effortLabel($0)) }, selected: e) { v in pickEngine("effort", v) }
            }
            .accessibilityIdentifier("profile.effort")
        }
    }

    /// A saved model that is not a Claude model is offered the newest Opus instead (AgentProfileFields.vue).
    private func fitEngine() {
        guard isAdmin, editor.prefs != nil, !editor.draft.isEmpty else { return }
        let m = editor["model"]?.string ?? ""
        let claude = ClaudeModels(editor.prefs)
        let list = claude.list(admin: true, current: m)
        if !list.contains(m) { editor["model"] = .string(list.contains(claude.newest("opus")) ? claude.newest("opus") : list.first ?? m) }
    }

    private func pickEngine(_ k: String, _ v: String) {
        if editor[k]?.string != v {
            app.say(L.t("變更模型或 effort 會重新連線並保留原本對話；請先等待回覆完成。", "Changing model or effort reconnects the agent and preserves the conversation. Wait for its current reply to finish."))
        }
        editor[k] = .string(v)
    }

    private func selectCard(_ label: String, _ value: String, tap: @escaping (CGPoint) -> Void) -> some View {
        SelectCard(label: label, value: value, tap: tap)
    }

    // MARK: compact rows (agent-compact)

    private var compactPolicyFollow: String {
        let n = editor.prefs?["compactThreshold"]?.int ?? 5
        return L.t("跟隨管理設定", "Follow the Admin setting") + "（" + AdminView.compactPolicy(n) + "）"
    }

    @ViewBuilder private var compactRows: some View {
        let d = raw
        if d["subagentsApply"]?.bool == true, editor.draft.keys.contains("subagents") {
            let v = editor["subagents"]
            let saved = ProfileEditor.canonical(v ?? .null) == ProfileEditor.canonical(d["subagents"] ?? .null)
            let label = (v?.isNull == false ? AdminView.subagentLabel(v!) : L.t("跟隨管理設定", "Follow the Admin setting") + "（" + AdminView.subagentLabel(d["subagentDefault"] ?? .object([:])) + "）")
                + (d["subagentPending"]?.bool == true && saved ? L.t("（重新啟動後套用）", " (applies after a restart)") : "")
            SRow(title: L.t("子代理模型與 Effort", "Subagent model and effort"), footer: saved ? pendingHint(d["subagentPending"], d["subagentWaiting"]) : nil, after: label, oneLine: true, tap: { _ in subagentSheet = true }) { EmptyView() }
                .accessibilityIdentifier("profile.subagents")
        }
        if d["autoCompactApply"]?.bool == true, editor.draft.keys.contains("autoCompact") {
            let v = editor["autoCompact"]
            let saved = ProfileEditor.canonical(v ?? .null) == ProfileEditor.canonical(d["autoCompactOwn"]?.bool == true ? (d["autoCompact"] ?? .null) : .string("follow"))
            let label = (v?.string == "follow" ? UsageLevel.autoCompactFollow(d["autoCompactDefault"]?.double) : UsageLevel.autoCompact(v?.double))
                + (d["autoCompactPending"]?.bool == true && saved ? L.t("（重新啟動後套用）", " (applies after a restart)") : "")
            SRow(title: L.t("自動壓縮時機", "Auto-compact timing"), footer: saved ? pendingHint(d["autoCompactPending"], d["autoCompactWaiting"]) : nil, after: label, tap: { chooseAutoCompact($0) })
                .accessibilityIdentifier("profile.autoCompact")
        }
        let t = editor["threshold"]
        SRow(title: L.t("Compact 後自動接續", "Continue after compaction"), after: t?.int.map { AdminView.compactPolicy($0) } ?? compactPolicyFollow) { at in
            let items = [("follow", compactPolicyFollow)] + (1...10).map { (String($0), AdminView.compactCount($0)) } + [("0", AdminView.compactPolicy(0))]
            app.glassMenu = .choose(at: at, items, selected: t?.int.map(String.init) ?? "follow") { v in editor["threshold"] = v == "follow" ? .null : .number(Double(v) ?? 5) }
        }
        .accessibilityIdentifier("profile.threshold")
        SToggleRow(title: L.t("自動收尾檢查", "Automatic wrap-up check"), footer: editor.prefs?["wrapUp"]?["enabled"]?.bool == false ? L.t("管理頁的總開關目前是關的，不會送出。", "The switch in Admin is off, so nothing is sent.") : nil,
                   isOn: editor["wrapUp"]?.bool != false) { editor["wrapUp"] = .bool($0) }
    }

    private func pendingHint(_ pending: JSONValue?, _ waiting: JSONValue?) -> String? {
        guard pending?.bool == true else { return nil }
        return waiting?.bool == true ? L.t("等 agent 閒下來會自動重新啟動；要立即套用，請按上方的「重啟」。", "It starts again by itself once the agent is idle; to apply it now, press Restart above.") : L.t("還沒套用，按上方的「重啟」才會生效。", "Not applied yet: press Restart above.")
    }

    private func chooseAutoCompact(_ at: CGPoint) {
        let presets = (editor.prefs?["autoCompactPresets"]?.array ?? []).compactMap(\.double)
        let list = presets.isEmpty ? [200000, 300000, 400000, 500000, 700000] : presets
        let items = [("follow", UsageLevel.autoCompactFollow(raw["autoCompactDefault"]?.double)), ("default", UsageLevel.autoCompact(nil))] + list.map { (String(Int($0)), UsageLevel.autoCompact($0)) }
        let v = editor["autoCompact"]
        let sel = v?.string == "follow" ? "follow" : v?.double.map { String(Int($0)) } ?? "default"
        app.glassMenu = .choose(at: at, items, selected: sel) { p in editor["autoCompact"] = p == "follow" ? .string("follow") : p == "default" ? .null : .number(Double(p) ?? 0) }
    }

    // MARK: access

    /// 完整權限 with its flag in small type after the title (agent-full).
    private var fullRow: some View {
        HStack(spacing: 8) {
            (Text(L.t("完整權限", "Full access")).font(.system(size: 17)).foregroundColor(DP.text)
             + Text("（--dangerously-skip-permissions）").font(.system(size: 12)).foregroundColor(DP.text.opacity(0.6)))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { full }, set: { setFull($0) })).toggleStyle(DPToggleStyle()).labelsHidden()
                .accessibilityLabel(L.t("完整權限", "Full access"))
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
        .dpCard()
        .accessibilityIdentifier("profile.full")
    }

    private var mcpChoices: [(name: String, label: String, kind: String)] {
        let listed = mcpOptions.compactMap { o -> (name: String, label: String, kind: String)? in
            guard let n = o["name"]?.string else { return nil }
            return (n, o["label"]?.string ?? n, o["kind"]?.string ?? "")
        }
        return listed + scope.mcp.filter { n in !listed.contains { $0.name == n } }.map { ($0, $0, "") }
    }

    private func scopeOf(_ access: JSONValue?) -> UserAgentAccessDraft {
        UserAgentAccessDraft(.object(["id": raw["id"] ?? .null, "title": raw["title"] ?? .null, "access": access ?? .object([:])]))
    }

    /// Off removes the key, as the server stores it (AgentProfileFields setFull).
    private func setFull(_ on: Bool) {
        var a = editor["access"]?.object ?? ["allow": .array([]), "exclude": .array([]), "domains": .array([])]
        if on { a["full"] = .bool(true) } else { a.removeValue(forKey: "full") }
        editor["access"] = .object(a)
        scope = scopeOf(.object(a))
    }

    // MARK: peer link (agent-peer-link)

    struct PeerDraft: Equatable {
        struct Tick: Equatable, Hashable { let pairId: String; let agentId: String }
        var on: Bool
        var allow: [Tick]
        var autoReply: Bool
        init?(_ v: JSONValue?) {
            guard let v, v.object != nil else { return nil }
            on = v["on"]?.bool == true
            allow = (v["allow"]?.array ?? []).map { Tick(pairId: $0["pairId"]?.string ?? "", agentId: $0["agentId"]?.string ?? "") }
            autoReply = v["autoReply"]?.bool == true
        }
        func same(_ o: PeerDraft?) -> Bool { guard let o else { return false }; return on == o.on && autoReply == o.autoReply && Set(allow) == Set(o.allow) }
    }

    private struct PeerChoice: Identifiable { let pairId: String; let agentId: String; let machine: String; let title: String; let owner: String; var id: String { pairId + "/" + agentId } }

    private var peerChoices: [PeerChoice] {
        var list: [PeerChoice] = []
        for p in peers { for a in p["directory"]?.array ?? [] {
            list.append(PeerChoice(pairId: p["pairId"]?.string ?? "", agentId: a["agentId"]?.string ?? "", machine: p["name"]?.string ?? "", title: a["title"]?.string ?? "", owner: a["owner"]?.string ?? ""))
        } }
        for x in peer?.allow ?? [] where !list.contains(where: { $0.pairId == x.pairId && $0.agentId == x.agentId }) {
            let name = peers.first { $0["pairId"]?.string == x.pairId }?["name"]?.string ?? String(x.pairId.prefix(8))
            list.append(PeerChoice(pairId: x.pairId, agentId: x.agentId, machine: name, title: "", owner: ""))
        }
        return list
    }

    private var peerEligible: Bool { raw["peerLink"]?["eligible"]?.bool != false }
    private var peerWhy: String {
        let why = raw["peerLink"]?["why"]?.string ?? ""
        let names = ["scoped": ("受限的 agent 不能開通", "A scoped agent cannot be opened"), "watch-open": ("開放給外部聊天的 agent 不能開通", "An agent open to outside chats cannot be opened"),
                     "owner-not-admin": ("擁有者不是在職的管理員，不能開通", "Its owner is not an active admin"), "archived": ("已刪除的 agent 不能開通", "A deleted agent cannot be opened"), "not-claude": ("只有 Claude agent 能開通", "Only a Claude agent can be opened")]
        return names[why].map { L.t($0.0, $0.1) } ?? why
    }

    @ViewBuilder private var peerCard: some View {
        if let p = peer {
            SRow(icon: "link", title: L.t("跨機傳訊", "Peer messages"), footer: peerEligible ? L.t("和已配對電腦上勾選的 agent 互傳訊息。", "Exchange messages with the ticked agents on paired computers.") : peerWhy) {
                Toggle("", isOn: Binding(get: { p.on }, set: { peer?.on = $0 })).toggleStyle(DPToggleStyle()).labelsHidden()
                    .disabled(!peerEligible && !p.on).accessibilityLabel(L.t("跨機傳訊", "Peer messages"))
            }
            .opacity(!peerEligible && !p.on ? 0.55 : 1)
            if p.on || !p.allow.isEmpty {
                if peerChoices.isEmpty {
                    SRow(title: L.t("可以往來的 agent", "Agents it may exchange with"), footer: L.t("還沒有已配對的電腦，或對方還沒開放任何 agent。請到管理頁的「跨機連線」設定。", "No paired computer yet, or the other side has not opened any agent. Set it up under Admin, Peer link."))
                }
                ForEach(peerChoices) { x in
                    let on = p.allow.contains { $0.pairId == x.pairId && $0.agentId == x.agentId }
                    CheckRow(title: x.machine + " · " + (x.title.isEmpty ? L.t("不在對方名單", "No longer listed") : x.title), footer: [x.owner, String(x.agentId.prefix(8))].filter { !$0.isEmpty }.joined(separator: " · "), on: on) {
                        var d = p
                        d.allow.removeAll { $0.pairId == x.pairId && $0.agentId == x.agentId }
                        if !on { d.allow.append(.init(pairId: x.pairId, agentId: x.agentId)) }
                        peer = d
                    }
                }
                SToggleRow(title: L.t("自動送回回覆", "Send replies back automatically"), footer: L.t("打開後，回覆會直接送回對方，不會先讓你看過。", "When on, replies go straight back without you seeing them first."), isOn: p.autoReply) { peer?.autoReply = $0 }
            }
            if !p.same(PeerDraft(raw["peerLink"])) {
                SRow(icon: "checkmark_circle", title: L.t("保存跨機傳訊設定", "Save peer message settings")) { _ in savePeer() }
                    .accessibilityIdentifier("profile.peer.save")
            }
        }
    }

    /// Widening asks for the admin's password again; narrowing does not.
    private func savePeer() {
        guard let id = raw["id"]?.string, let p = peer else { return }
        let body: [String: Any] = ["on": p.on, "allow": p.allow.map { ["pairId": $0.pairId, "agentId": $0.agentId] }, "autoReply": p.autoReply]
        let seat = app.seat
        Task {
            await dialogs.withAdminAgain(app, L.t("跨機傳訊", "Peer messages"), { again in
                // Left, before asking or by the time of the answer: neither the password nor an outcome is a matter of the server now in use.
                guard app.holds(seat) else { throw CancellationError() }
                do {
                    let d = try await model.viewReply(app) { try await seat.client.call("POST", "conversations/\(id)/peer-link", json: JSONBody(body.merging(again) { $1 }), still: app.still(seat)) }
                    guard app.holds(seat) else { throw CancellationError() }
                    return d
                } catch { throw app.holds(seat) ? error : CancellationError() }
            }, done: { d in
                peer = PeerDraft(d["peerLink"] ?? raw["peerLink"])
                app.say(L.t("設定已保存", "Settings saved"))
            })
        }
    }

    // MARK: 工程診斷資訊 (AgentDiagnostics.vue)

    private var diagnosticText: String { DiagnosticsText.text(raw) }

    private var diagnostics: some View {
        FoldCard(title: L.t("工程診斷資訊", "Engineering diagnostics"), after: "", open: $diagOpen) {
            VStack(alignment: .leading, spacing: 10) {
                let recording = Recording.shared
                diagButton(recording.active ? L.t("停止錄製", "Stop recording") + " " + recording.clock : L.t("錄製診斷", "Record diagnostics")) {
                    if recording.active { recording.stop(); return }
                    guard let id = raw["id"]?.string else { return }
                    // The sheet closes, as the PWA's; with changes not saved it asks first.
                    editor.askDiscard { recording.start(app, agentId: id); dismiss() }
                }
                diagButton(copied ? L.t("已複製", "Copied") : L.t("複製診斷資訊", "Copy diagnostics")) {
                    UIPasteboard.general.string = diagnosticText; copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
                // What is asked, sent and said belongs to the server whose view shows when the
                // button is pressed: confirmed after another server's view took its place, nothing
                // is sent; answered after it, nothing is said, and a report of the new view is
                // not held up by it.
                let shown = model.shownFrom
                diagButton(shown != nil && reported === shown ? L.t("已回報", "Reported") : L.t("回報診斷", "Report diagnostics")) {
                    guard let shown, reporting !== shown else { return }
                    dialogs.confirm = ConfirmRequest(title: L.t("回報診斷", "Report diagnostics"), text: L.t("把下方的診斷資訊送給管理員？", "Send the diagnostics below to the admins?"), action: L.t("好", "OK")) {
                        guard model.shownFrom === shown, app.serves(shown), reporting !== shown else { return }
                        reporting = shown
                        Task {
                            let sent = await model.sendDiagnostics(app, text: diagnosticText, asked: shown)
                            if reporting === shown { reporting = nil }
                            guard model.shownFrom === shown, app.serves(shown) else { return }
                            if sent { reported = shown; app.say(L.t("已回報給管理員", "Sent to the admins")); return }
                            let said = model.error ?? L.t("回報失敗", "Reporting failed")
                            // The question's own box is still going away (as dialogs.alert waits); the window is looked at once more after it.
                            try? await Task.sleep(for: .milliseconds(350))
                            guard model.shownFrom === shown, app.serves(shown) else { return }
                            dialogs.show(ConfirmRequest(title: "CC Agent", text: said))
                        }
                    }
                }
                .opacity(shown != nil && reporting === shown ? 0.5 : 1)
                Text(diagnosticText).font(.system(size: 12, design: .monospaced)).foregroundStyle(DP.text2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("profile.diagnostics")
    }

    private func diagButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 15, weight: .semibold)).foregroundStyle(DP.text)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Capsule().fill(Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.24)))
        }
        .buttonStyle(.plain)
    }
}

/// An accordion row in its own card (f7 accordion-item in fs-settings-list): the title, the
/// value, the arrow (none on a quiet row until it opens), and what it holds under it.
struct FoldCard<Content: View>: View {
    var title: String
    var after: String
    var quiet = false
    var axId: String? = nil
    @Binding var open: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 17)).foregroundStyle(DP.text).lineLimit(1)
                    Spacer(minLength: 12)
                    if !after.isEmpty { Text(after).font(.system(size: 17)).foregroundStyle(DP.rowText).lineLimit(1) }
                    if !quiet || open { F7(open ? "chevron_up" : "chevron_down", size: 14).foregroundStyle(DP.text3) }
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(after)
            .accessibilityIdentifier(axId ?? title)
            .accessibilityHint(open ? L.t("收起", "Fold") : L.t("展開", "Unfold"))
            if open {
                content
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dpCard()
    }
}

/// A checkbox list item in its own card: the round check, the title and its footer.
struct CheckRow: View {
    var title: String
    var footer: String = ""
    var on: Bool
    var disabled = false
    var toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 0) {
                ZStack {
                    Circle().strokeBorder(on ? Color.clear : DP.text3, lineWidth: 1.5)
                    if on { Circle().fill(DP.accent); F7("checkmark_alt", size: 14).foregroundStyle(DP.onAccent) }
                }
                .frame(width: 22, height: 22).padding(.trailing, 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17)).foregroundStyle(DP.text).lineLimit(1)
                    if !footer.isEmpty { Text(footer).font(.system(size: 12)).foregroundStyle(DP.text3).lineLimit(2) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .dpCard()
        }
        .buttonStyle(.plain)
        .disabled(disabled).opacity(disabled ? 0.5 : 1)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
