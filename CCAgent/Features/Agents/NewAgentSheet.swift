import SwiftUI
import UniformTypeIdentifiers

/// What Agent Profile and New agent edit (AgentProfileFields.vue), as the server takes it.
struct ProfileDraft: Equatable {
    var title = ""
    var description = ""
    var memory = ""
    var model = ClaudeModels.builtIn.newest("opus")
    var effort = "medium"
    var full = false
    var scope = UserAgentAccessDraft(.object([:]))
    var resumeSessionId = ""
    var startLater = false

    /// What POST /conversations takes; every agent starts with native claude, so no launch command.
    func body() -> [String: Any] {
        var b: [String: Any] = ["title": title.trimmingCharacters(in: .whitespaces), "description": description, "memory": memory, "model": model, "effort": effort]
        var access = scope.access
        if full { access["full"] = true } else { access.removeValue(forKey: "full") }
        b["access"] = access
        return b
    }

    struct ImportError: Error { let text: String; init(_ zh: String, _ en: String) { text = L.t(zh, en) } }
    /// agentImport.js parseAgentJson: the outermost {…} of a session's own JSON; nothing is
    /// filled in when any of it is wrong. Returns what is to be said about it.
    mutating func absorb(_ text: String) throws -> String {
        guard let from = text.firstIndex(of: "{"), let to = text.lastIndex(of: "}"), from <= to else { throw ImportError("找不到 JSON 內容", "No JSON found") }
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: Data(text[from...to].utf8)) else { throw ImportError("JSON 格式不正確", "The JSON is not valid") }
        guard v.object != nil else { throw ImportError("JSON 必須是一個物件", "The JSON must be an object") }
        func given(_ k: String) -> JSONValue? { v[k].flatMap { $0.isNull ? nil : $0 } }
        var next = self, found = false
        for (k, value, max) in [("title", given("title") ?? given("name"), 80), ("description", given("description"), 4000), ("memory", given("memory"), 20000)] {
            guard let value else { continue }
            guard let s = value.string else { throw ImportError("\(k) 必須是文字", "\(k) must be text") }
            guard s.utf16.count <= max else { throw ImportError("\(k) 最多 \(max) 字", "\(k): at most \(max) characters") }
            found = true
            switch k { case "title": next.title = s.trimmingCharacters(in: .whitespacesAndNewlines); case "description": next.description = s; default: next.memory = s }
        }
        if let session = given("resumeSessionId") ?? given("sessionId"), session.string != "" {
            let s = (session.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard s.range(of: "^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$", options: .regularExpression) != nil else { throw ImportError("resumeSessionId 不是有效的 session ID", "resumeSessionId is not a valid session ID") }
            next.resumeSessionId = s; found = true
        }
        var skipped = false
        if let allow = given("allow") {
            guard let list = allow.array, list.allSatisfy({ $0.string != nil }) else { throw ImportError("allow 必須是資料夾清單", "allow must be a list of folders") }
            let folders = list.compactMap(\.string).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            // Left out while full access is on: the list is hidden then.
            if full { skipped = !folders.isEmpty } else { next.scope.allow = folders.enumerated().filter { i, f in folders.firstIndex(of: f) == i }.map(\.element).joined(separator: "\n") }
            found = true
        }
        guard found else { throw ImportError("JSON 裡沒有可以帶入的欄位", "The JSON has no fields to fill in") }
        self = next
        return skipped ? L.t("完整權限已開，資料夾清單沒有帶入。", "Full access is on, so the folder list was not filled in.") : ""
    }
}

/// The profile's fields as AgentProfileFields.vue lays them out for a new agent: every input
/// on a card of its own, 10 apart, model and effort as two selects side by side (measured
/// beside the home-screen PWA).
struct ProfileFieldsForm: View {
    @Environment(AppState.self) private var app
    @Binding var draft: ProfileDraft
    var admin: Bool
    /// preferences.claudeModels.
    var claude = ClaudeModels.builtIn
    /// This computer's MCP servers.
    var mcp: [JSONValue] = []
    /// False on a server that runs agents with full access only (Windows).
    var scopedAgents: Bool? = nil

    private var choices: [(name: String, label: String, kind: String)] {
        let listed = mcp.compactMap { o -> (name: String, label: String, kind: String)? in
            guard let n = o["name"]?.string else { return nil }
            return (n, o["label"]?.string ?? n, o["kind"]?.string ?? "")
        }
        return listed + draft.scope.mcp.filter { n in !listed.contains { $0.name == n } }.map { ($0, $0, "") }
    }
    private func limited(_ k: WritableKeyPath<ProfileDraft, String>, _ max: Int) -> Binding<String> {
        Binding(get: { draft[keyPath: k] }, set: { draft[keyPath: k] = $0.atMost(max) })
    }

    var body: some View {
        FormCard {
            ListInput(label: L.t("Agent 名稱", "Agent name")) {
                TextField("", text: limited(\.title, 80), prompt: inputPrompt(L.t("輸入 Agent 名稱", "Enter agent name"))).accessibilityIdentifier("profile.title")
            }
        }
        FormCard {
            ListInput(label: "Description") {
                TextArea(text: limited(\.description, 4000), placeholder: L.t("這個 Agent 的用途（選填）", "Describe what this agent is for (optional)"), maxRows: 6)
            }
        }
        FormCard {
            ListInput(label: "Memory") {
                TextArea(text: limited(\.memory, 20000), placeholder: L.t("針對這個 agent，你想要讓他長久記憶的內容（選填）", "What would you like this agent to remember long-term? (optional)"), maxRows: 10)
            }
        }
        let models = claude.list(admin: admin, current: draft.model)
        let efforts = ModelNames.efforts(admin: admin, current: draft.effort)
        HStack(spacing: 10) {
            SelectCard(label: L.t("模型", "Model"), value: ModelNames.label(draft.model)) { at in
                app.glassMenu = .choose(at: at, models.map { ($0, ModelNames.label($0)) }, selected: draft.model) { draft.model = $0 }
            }
            .accessibilityIdentifier("newagent.model")
            SelectCard(label: "Effort", value: ModelNames.effortLabel(draft.effort)) { at in
                app.glassMenu = .choose(at: at, efforts.map { ($0, ModelNames.effortLabel($0)) }, selected: draft.effort) { draft.effort = $0 }
            }
            .accessibilityIdentifier("newagent.effort")
        }
        .padding(.horizontal, FormCardSize.inset).padding(.top, FormCardSize.gap)
        if admin {
            // 完整權限 with its flag in small type after the title (agent-full); what it means
            // is the row's hint, as the PWA's title.
            FormCard {
                HStack(spacing: 8) {
                    (Text(L.t("完整權限", "Full access")).font(.system(size: 17)).foregroundColor(DP.text)
                     + Text("（--dangerously-skip-permissions）").font(.system(size: 12)).foregroundColor(DP.text.opacity(0.6)))
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Toggle("", isOn: $draft.full).toggleStyle(DPToggleStyle()).labelsHidden()
                        .disabled(scopedAgents == false && draft.full)
                        .accessibilityLabel(L.t("完整權限", "Full access"))
                        .accessibilityHint(L.t("完整權限：這個 Agent 不受範圍限制，讀寫得到這台電腦上你的帳號能碰到的一切，包括金鑰和所有人的對話。只替需要的 Agent 打開。", "Full access: this agent has no scope. It can read and write everything your account on this computer can, keys and every user's conversations included. Turn it on only for the agents that need it."))
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
            }
            if scopedAgents == false { SBlockFooter(text: L.t("這台伺服器（Windows）只支援完整權限。", "This server (Windows) supports full access only.")) }
            if !draft.full {
                AccessScopeFields(draft: $draft.scope, choices: choices)
                SBlockFooter(text: AccessNotes.auto)
                SBlockFooter(text: AccessNotes.workspace)
            }
        }
    }
}

/// An F7 list select on a card: the title at the left, the value and its ▾ at the right; 44 high.
struct SelectCard: View {
    let label: String
    let value: String
    let tap: (CGPoint) -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 17)).foregroundStyle(DP.text).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 4)
            Text(value).font(.system(size: 17)).foregroundStyle(DP.rowText).lineLimit(1)
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7)).foregroundStyle(DP.rowText)
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .dpCard()
        .onTapGesture(coordinateSpace: .global) { tap($0) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap(CGPoint(x: 200, y: 400)) }
    }
}

/// New agent (AgentOverlays.vue newOpen): ✕ on the left, ✓ on the right, the profile's
/// fields, resume an existing session, start later, and import a session's JSON.
struct NewAgentSheet: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    var created: (String) async -> Void
    @State private var draft = ProfileDraft()
    @State private var busy = false
    @State private var error: String?
    @State private var importOpen = false
    @State private var importText = ""
    @State private var importNote: String?
    @State private var pickJSON = false
    @State private var prefs: JSONValue?
    @State private var mcp: [JSONValue] = []
    @State private var imported = false
    /// What was typed, against what the sheet opened with. The model, the effort and 先不啟動 do not count.
    @State private var opened: (ProfileDraft, String)?
    @State private var askClose = false
    private var typed: ProfileDraft { var d = draft; d.model = ""; d.effort = ""; d.startLater = false; return d }
    private var dirty: Bool { opened.map { $0.0 != typed || $0.1 != importText } ?? false }

    private var isAdmin: Bool { app.user?.isAdmin == true }
    private var scopedAgents: Bool? { prefs?["scopedAgents"]?.bool }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    regularForm
                    if let error { Text(error).foregroundStyle(DP.red).padding(.horizontal, 20).padding(.top, 12) }
                }
                .padding(.bottom, 30)
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(L.t("新增 agent", "New agent"))
            .navigationBarTitleDisplayMode(.inline)
            .softTopEdge()
            // The PWA's sheet navbar: ✕ and checkmark_alt in round faces (AgentOverlays.vue).
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { if dirty { askClose = true } else { dismiss() } } label: { F7("xmark") }.buttonStyle(NavFaceStyle()).disabled(busy).accessibilityLabel(L.t("關閉", "Close"))
                }.ownFace()
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await create() } } label: { if busy { ProgressView() } else { F7("checkmark_alt") } }
                        .buttonStyle(NavFaceStyle())
                        .disabled(busy || draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel(L.t("建立 Agent", "Create agent"))
                        .accessibilityIdentifier("newagent.create")
                }.ownFace()
            }
            .fileImporter(isPresented: $pickJSON, allowedContentTypes: [.json, .plainText]) { r in
                if case .success(let u) = r {
                    let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    if size > 200_000 { imported = false; importNote = L.t("檔案太大", "The file is too large") }
                    else if let d = try? Data(contentsOf: u) { apply(String(decoding: d, as: UTF8.self)) }
                }
            }
            .discardGuard(dirty, ask: $askClose) { dismiss() }
            .onAppear { if opened == nil { opened = (typed, importText) } }
            .task { await loadDefaults() }
        }
        .tint(DP.accent)
        // The selects' menus, over this sheet.
        .overlay { if app.glassMenu != nil { GlassMenuLayer(menu: Bindable(app).glassMenu) } }
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var regularForm: some View {
        ProfileFieldsForm(draft: $draft, admin: isAdmin, claude: ClaudeModels(prefs), mcp: mcp, scopedAgents: scopedAgents)
        if isAdmin {
            FormCard {
                ListInput(label: L.t("接續既有 session", "Resume an existing session")) {
                    TextField("", text: $draft.resumeSessionId, prompt: inputPrompt(L.t("Claude session ID（選填）", "Claude session ID (optional)")))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
            .accessibilityHint(L.t("只有管理員能用。填入本機 Claude session 的 ID，這個 Agent 會接著那段對話繼續；那個 session 不要同時在別的地方執行。", "Admins only. Enter a local Claude session ID and this agent carries on that conversation; do not run that session anywhere else at the same time."))
        }
        FormCard {
            HStack {
                Text(L.t("建立後先不啟動", "Create without starting")).font(.system(size: 17)).foregroundStyle(DP.text)
                Spacer(minLength: 8)
                Toggle("", isOn: $draft.startLater).toggleStyle(DPToggleStyle()).labelsHidden()
                    .accessibilityLabel(L.t("建立後先不啟動", "Create without starting"))
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
        }
        if isAdmin { importCard }
    }

    /// 匯入 JSON, folded and last (an accordion row with its chevron down).
    private var importCard: some View {
        FormCard {
            Button { withAnimation { importOpen.toggle() } } label: {
                HStack {
                    Text(L.t("匯入 JSON", "Import JSON")).foregroundStyle(DP.text)
                    Spacer()
                    if imported { Text(L.t("已帶入", "Filled in")).foregroundStyle(DP.rowText) }
                    F7("chevron_down", size: 15).foregroundStyle(DP.text3).rotationEffect(.degrees(importOpen ? 180 : 0))
                }
                .font(.system(size: 17)).padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if importOpen {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("", text: $importText, prompt: inputPrompt(L.t("貼上 session 產出的 JSON，或選擇 .json 檔", "Paste the JSON a session produced, or choose a .json file")), axis: .vertical)
                        .lineLimit(3...8).font(.system(size: 16)).foregroundStyle(DP.text).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button(L.t("帶入欄位", "Fill in")) { apply(importText) }.buttonStyle(TonalButton()).disabled(importText.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button(L.t("選擇 .json 檔", "Choose a .json file")) { pickJSON = true }.buttonStyle(TonalButton())
                    }
                    if let importNote { Text(importNote).font(.system(size: 14)).foregroundStyle(DP.grey) }
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
        }
    }

    private func apply(_ text: String) {
        imported = false
        do {
            let note = try draft.absorb(text)
            importText = ""; importNote = note.isEmpty ? nil : note
            // Brought in: it folds away, 已帶入 left on the row.
            imported = true
            withAnimation { importOpen = false }
        } catch { importNote = (error as? ProfileDraft.ImportError)?.text ?? error.localizedDescription }
    }

    private func loadDefaults() async {
        guard isAdmin else {
            draft.model = ClaudeModels.builtIn.newest("sonnet"); draft.effort = "high"; draft.full = false
            opened = (typed, importText)
            return
        }
        if let p: JSONValue = try? await app.client.get("preferences") {
            prefs = p["preferences"] ?? p
            // The newest Opus the server lists, unless another model was picked meanwhile.
            if draft.model == ProfileDraft().model { draft.model = ClaudeModels(prefs).newest("opus") }
            // Arriving after the sheet opened it is not typed.
            let clean = !dirty
            // A server that runs agents with full access only (AgentOverlays.vue).
            if scopedAgents == false { draft.full = true }
            if clean { opened = (typed, importText) }
        }
        if let r: JSONValue = try? await app.client.get("agent-mcp-options") { mcp = r["options"]?.array ?? [] }
    }

    private func create() async {
        busy = true
        defer { busy = false }
        var body = draft.body()
        if !isAdmin { body.removeValue(forKey: "access") }
        let sid = draft.resumeSessionId.trimmingCharacters(in: .whitespaces)
        if isAdmin, !sid.isEmpty { body["resumeSessionId"] = sid }
        if draft.startLater { body["start"] = false }
        do {
            let c: JSONValue = try await app.client.call("POST", "conversations", json: JSONBody(body), as: JSONValue.self, timeout: 120)
            dismiss()
            await created(c["id"]?.string ?? c["agent"]?["id"]?.string ?? "")
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }
}

/// One inset card (f7 list inset strong): 25 in, 10 below the one before.
enum FormCardSize { static let inset: CGFloat = 25, gap: CGFloat = 10 }

/// F7's two-row textarea: its #a9a9a9 placeholder wraps, lines 1.4; grows to maxRows.
struct TextArea: View {
    @Binding var text: String
    let placeholder: String
    var maxRows = 6
    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty { Text(placeholder).foregroundStyle(Color(hex: 0xA9A9A9)).lineSpacing(5).allowsHitTesting(false).accessibilityHidden(true) }
            TextField("", text: $text, axis: .vertical).lineLimit(1...maxRows).lineSpacing(5).accessibilityLabel(placeholder)
        }
        .frame(minHeight: 42, alignment: .topLeading)
    }
}

/// An F7 input's placeholder (#a9a9a9).
func inputPrompt(_ t: String) -> Text { Text(t).foregroundStyle(Color(hex: 0xA9A9A9)) }

struct FormCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dpCard()
            .padding(.horizontal, FormCardSize.inset).padding(.top, FormCardSize.gap)
    }
}

/// F7's list input: a 12 label 16 high in the text colour over a 16 input with its #a9a9a9
/// placeholder; 64 high for a line, 80 for a two-row textarea.
struct ListInput<Field: View>: View {
    let label: String
    @ViewBuilder var field: Field
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 12)).foregroundStyle(DP.text).frame(height: 16)
            field.font(.system(size: 16)).foregroundStyle(DP.text)
                .frame(minHeight: 26, alignment: .leading)
                .padding(.top, 6)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
