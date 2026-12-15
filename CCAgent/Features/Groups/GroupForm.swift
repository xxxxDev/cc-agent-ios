import SwiftUI

/// GroupForm.vue: a group's name, notifications, members and lead, as a pushed card with
/// ✕, the title and 建立 / 保存; closing with changes asks first.
struct GroupFormSheet: View {
    @Environment(AppState.self) private var app
    let group: ChatGroup?
    var saved: (ChatGroup?) async -> Void

    @State private var name = ""
    @State private var picked: Set<String> = []
    @State private var lead: String?
    @State private var notify = true
    @State private var saving = false
    @State private var error: String?
    @State private var agents: [Agent] = []
    @State private var listGroups: [ListGroup] = []
    @State private var opened = ""
    @State private var askClose = false
    private var dismiss = PanelDismiss()

    private var state: String { [name, picked.sorted().joined(separator: ","), lead ?? "", String(notify)].joined(separator: "|") }
    private var dirty: Bool { !opened.isEmpty && state != opened }
    private var ready: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !picked.isEmpty && lead.map(picked.contains) == true }

    /// agentSections.js: by source, the agents in no list group first, then each group's.
    private var sections: [(label: String, agents: [Agent])] {
        var out: [(String, [Agent])] = []
        for src in AgentSource.order {
            let mine = agents.filter { AgentSource.of($0) == src }
            guard !mine.isEmpty else { continue }
            let own = listGroups.filter { ($0.source ?? "claude") == src }
            let known = Set(own.map(\.id))
            let loose = mine.filter { $0.listGroup == nil || !known.contains($0.listGroup!) }
            if !loose.isEmpty { out.append((AgentSource.name(src), loose)) }
            for g in own {
                let inside = mine.filter { $0.listGroup == g.id }
                if !inside.isEmpty { out.append((AgentSource.name(src) + " · " + (g.name ?? ""), inside)) }
            }
        }
        return out
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    blockTitle(L.t("群組名稱", "Group name"), top: 33.7)
                    TextField("", text: $name, prompt: inputPrompt(L.t("例如：release-team", "e.g. release-team")))
                        .font(.system(size: 17)).foregroundStyle(DP.text)
                        .onChange(of: name) { _, v in if v.count > 40 { name = String(v.prefix(40)) } }
                        .padding(.horizontal, 16).frame(height: 44)
                        .dpCard(DP.radiusCard)
                        .padding(.horizontal, DP.hInset)
                        .accessibilityIdentifier("groupForm.name")
                    HStack {
                        Text(L.t("群聊通知", "Group notifications")).font(.system(size: 17)).foregroundStyle(DP.text)
                        Spacer()
                        Toggle("", isOn: $notify).toggleStyle(DPToggleStyle())
                            .accessibilityLabel(L.t("群聊通知", "Group notifications"))
                    }
                    .padding(.horizontal, 16).frame(height: 44)
                    .dpCard(DP.radiusCard)
                    .padding(.horizontal, DP.hInset).padding(.top, 35)
                    blockFooter(L.t("成員討論出結果、在群裡 @你 時才會通知你。", "You are notified only when a member calls on you with @ in the group, once it has a result."))
                    blockTitle(L.t("成員（勾選要加入的 agent）", "Members (tick the agents to add)"))
                    ForEach(Array(sections.enumerated()), id: \.element.label) { i, s in
                        Text(s.label).font(.system(size: 12, weight: .semibold)).textCase(.uppercase).foregroundStyle(DP.text2)
                            .padding(.horizontal, 20).padding(.top, i == 0 ? 8.6 : 36).padding(.bottom, 36)
                        VStack(spacing: 10) {
                            ForEach(s.agents) { a in memberRow(a).dpCard(DP.radiusCard) }
                        }
                        .padding(.horizontal, DP.hInset)
                    }
                    blockFooter(L.t("訊息開頭 @ 誰就交給誰，@All 給所有成員，沒有 @ 就交給主負責；句子中間提到的人不會收到。成員之間互傳的訊息也會顯示在群裡。", "A message goes to the members it opens with @, to everyone with @All, or else to the lead; one named later in it is only mentioned. What members send one another shows in the group too."))
                    if let error { Text(error).foregroundStyle(Color(hex: 0xFF453A)).padding(.horizontal, 20).padding(.vertical, 12) }
                }
                .padding(.bottom, 30)
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(group == nil ? L.t("新增群組", "New group") : L.t("編輯群組", "Edit group"))
            .navigationBarTitleDisplayMode(.inline)
            .softTopEdge()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { if dirty { askClose = true } else { dismiss() } } label: { F7("xmark") }
                        .buttonStyle(NavFaceStyle())
                        .accessibilityLabel(L.t("關閉", "Close"))
                }.ownFace()
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await save() } } label: { Text(group == nil ? L.t("建立", "Create") : L.t("保存", "Save")).font(.system(size: 17)).fixedSize() }
                        .buttonStyle(NavFaceStyle(words: true))
                        .disabled(!ready || saving)
                        .accessibilityIdentifier("groupForm.save")
                }.ownFace()
            }
            .pushDismissDisabled(dirty) { askClose = true }  // a pull does not drop unsaved changes
            .alert(L.t("有未保存的修改，要放棄嗎？", "There are unsaved changes. Discard them?"), isPresented: $askClose) {
                Button(L.t("繼續編輯", "Keep editing"), role: .cancel) {}
                Button(L.t("放棄修改", "Discard"), role: .destructive) { dismiss() }
            }
        }
        .tint(DP.accent)
        .interactiveDismissDisabled(dirty)
        .presentationDragIndicator(.visible)
        .task { await start() }
    }

    private func blockTitle(_ t: String, top: CGFloat = 35) -> some View {
        Text(t).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .padding(.horizontal, DP.hInset).padding(.top, top).padding(.bottom, 10)
    }

    private func blockFooter(_ t: String) -> some View { SBlockFooter(text: t) }

    private func memberRow(_ a: Agent) -> some View {
        let on = picked.contains(a.id)
        return HStack(spacing: 12) {
            Button { toggle(a.id) } label: {
                ZStack {
                    if on { Circle().fill(DP.blue); Text("✓").font(.system(size: 13)).foregroundStyle(.white) }
                    else { Circle().strokeBorder(DP.text.opacity(0.35), lineWidth: 2) }
                }
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(a.name).accessibilityValue(on ? L.t("已勾選", "ticked") : "")
            AvatarView(path: a.avatar, size: 28, look: .bare(8))
            Text(a.name).font(.system(size: 17)).foregroundStyle(DP.text).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { toggle(a.id) }
            if lead == a.id {
                Text(L.t("主負責", "Lead")).font(.system(size: 12)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(DP.blue))
            } else if on {
                Button(L.t("設為主負責", "Make lead")) { lead = a.id }
                    .font(.system(size: 13)).foregroundStyle(DP.blue).buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func toggle(_ id: String) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
        if let l = lead, !picked.contains(l) { lead = nil }
        if lead == nil { lead = agents.map(\.id).first { picked.contains($0) } }
    }

    private func start() async {
        name = group?.name ?? ""
        picked = Set((group?.members ?? []).map(\.id))
        lead = group?.lead
        notify = group?.notify != false
        opened = state
        if let r: ConversationsReply = try? await app.client.get("conversations") { agents = (r.conversations ?? []).filter { $0.mode == "claude" } }
        if let p: AgentListPrefs = try? await app.client.get("agent-list") { listGroups = p.groups ?? [] }
    }

    private func save() async {
        saving = true; error = nil
        defer { saving = false }
        let body: JSONBody = ["name": name.trimmingCharacters(in: .whitespaces), "members": agents.map(\.id).filter(picked.contains), "lead": lead ?? "", "notify": notify]
        do {
            let g: ChatGroup = try await app.client.call(group == nil ? "POST" : "PATCH", group == nil ? "groups" : "groups/\(group!.id)", json: body)
            await saved(g)
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }
}
