import SwiftUI

struct GroupMember: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var title: String?
    @Lenient var avatar: String?
    @Lenient var lead: Bool?
    @Lenient var connected: Bool?
    @Lenient var busy: Bool?
    @Lenient var phase: String?
}

struct ChatGroup: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var name: String?
    @Lenient var lead: String?
    @Lenient var notify: Bool?
    @Lenient var members: [GroupMember]?
    @Lenient var preview: String?
    @Lenient var updatedAt: String?
    @Lenient var messageTotal: Int?
    @Lenient var unread: Int?
}

struct GroupDetail: Decodable, Sendable {
    var group: ChatGroup
    var messages: [Message]
    var hasOlder: Bool
    var checklists: [Checklist]
    init(from decoder: Decoder) throws {
        group = try ChatGroup(from: decoder)
        let c = try decoder.container(keyedBy: K.self)
        messages = (try? c.decodeIfPresent([Message].self, forKey: .messages)) ?? []
        hasOlder = (try? c.decodeIfPresent(Bool.self, forKey: .hasOlder)) ?? false
        checklists = (try? c.decodeIfPresent([Checklist].self, forKey: .checklists)) ?? []
    }
    enum K: String, CodingKey { case messages, hasOlder, checklists }
}

struct GroupRoute: Hashable { let id: String }

/// The group list (GroupsPage.vue), from the Agents page's button or on a tab of its own: large title with Edit and +, a search pill, one card
/// per group with the lead's face and the member count, swipe for notify, edit and delete.
struct GroupsView: View {
    @Environment(AppState.self) private var app
    /// Shown inside the Agents page's stack (its 群組 button): a new group opens through it.
    var open: ((String) -> Void)? = nil
    /// On a computer, in the Agents page's place: a back button leads to it.
    var inAgents = false
    @State private var groups: [ChatGroup] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var search = ""
    @State private var editMode = false
    @State private var orderBusy = false
    @State private var openSwipe: String?
    @State private var form: GroupFormTarget?
    @State private var confirmDelete: ChatGroup?
    @State private var alert: String?
    @State private var path: [GroupRoute] = []
    struct Pages: Equatable { var path: [GroupRoute]; var detail: String? }

    struct Reply: Decodable { @Lenient var groups: [ChatGroup]? }

    /// A group by its name or any member's.
    private var shown: [ChatGroup] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return groups }
        return groups.filter { g in (g.name ?? "").lowercased().contains(q) || (g.members ?? []).contains { ($0.title ?? "").lowercased().contains(q) } }
    }

    var body: some View {
        // Embedded in the Agents stack, that stack shows a room (it opens one from a tag too).
        if open != nil { content } else {
            // The 群組 tab of a computer: a room beside the list when the window is wide enough.
            ListDetail(showDetail: app.listDetailActive && detail != nil) {
                NavigationStack(path: $path) { content.navigationDestination(for: GroupRoute.self) { r in GroupRoomView(groupId: r.id) } }.tint(DP.accent)
            } detail: {
                if let d = detail {
                    NavigationStack { GroupRoomView(groupId: d).environment(\.closeDetail) { detail = nil } }
                        .id(d).tint(DP.accent)
                }
            }
            .onChange(of: app.listDetailActive) { _, on in if !on, let d = detail { detail = nil; path.append(GroupRoute(id: d)) } }
            .keepsPages("groups", Binding { Pages(path: path, detail: detail) } set: { _ in }, empty: path.isEmpty && detail == nil) {
                path = $0.path
                if let d = $0.detail { if app.listDetailActive { detail = d } else { path.append(GroupRoute(id: d)) } }
            }
            // At the group list inside the Agents tab, one more tap is back to the agents (App.vue selectTab).
            .onChange(of: app.retap) { _, t in
                guard let t, inAgents ? t.tab == "chat" && app.groupsShowing : t.tab == "groups" else { return }
                if detail != nil { detail = nil } else if !path.isEmpty { path.removeLast() } else if inAgents { app.agentsOnGroups = false } else { app.toTop = t }
            }
            .onChange(of: app.openGroup, initial: true) { _, id in
                guard let id, app.groupsApart else { return }
                app.openGroup = nil
                go(id)
            }
        }
    }

    @State private var detail: String?
    private func go(_ id: String) {
        if let open { open(id) } else if app.listDetailActive { detail = id } else { path.append(GroupRoute(id: id)) }
    }

    private var pinsSearch: Bool { app.windowWidth < 768 || (app.listDetailActive && detail != nil) }
    private var content: some View {
            List {
                SearchPinned(on: pinsSearch, shown: loaded && error == nil && !groups.isEmpty, top: 28, bottom: 30) { searchRow } rows: {  // measured beside the home-screen PWA
                if !loaded && error == nil {
                    ProgressView().frame(maxWidth: .infinity).plainRow(top: 20)
                } else if let error {
                    Text(error).font(.system(size: 17)).foregroundStyle(DP.text2).plainRow(leading: 32, trailing: 32, top: 30)
                } else if groups.isEmpty {
                    Text(L.t("還沒有群組。按右上角的＋，挑幾個 agent 組成一個聊天室，指定一位主負責。", "No groups yet. Tap + to put a few agents in one room and choose a lead."))
                        .font(.system(size: 17)).lineSpacing(4).foregroundStyle(DP.text2).plainRow(leading: 32, trailing: 32, top: 30)
                } else if shown.isEmpty {
                    Text(L.t("沒有符合的群組", "No matching groups")).font(.system(size: 17)).foregroundStyle(DP.text2).plainRow(leading: 32, trailing: 32, top: 8)
                }
                ForEach(shown) { g in row(g).plainRow(top: 5, bottom: 5) }
                    .onMove { from, to in Task { await reorder(from: from, to: to) } }
                Color.clear.frame(height: 20).plainRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollsToTop("groups")
            .desktopColumn()
            .background(DP.page.ignoresSafeArea())
            .environment(\.editMode, .constant(editMode && search.isEmpty && !orderBusy ? .active : .inactive))
            .largeTitle(L.t("群組", "Groups"))
            .pinnedSearchBar(pinsSearch)
            .toolbar {
                if inAgents {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { app.agentsOnGroups = false } label: { F7("chevron_left") }.buttonStyle(NavFaceStyle())
                            .accessibilityLabel(L.t("返回 Agents", "Back to Agents"))
                            .accessibilityIdentifier("groups.back")
                    }.ownFace()
                }
                if groups.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(editMode ? "Done" : "Edit") { withAnimation { editMode.toggle(); openSwipe = nil; if editMode { search = "" } } }
                            .accessibilityLabel(L.t("編輯群組順序", "Edit group order"))
                            .accessibilityIdentifier("groups.edit")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { form = GroupFormTarget(group: nil) } label: { F7("plus") }.buttonStyle(NavFaceStyle())
                        .accessibilityLabel(L.t("新增群組", "New group"))
                        .accessibilityIdentifier("groups.new")
                }.ownFace()
            }
            .refreshable { await load() }
            .task(id: app.changeTick) { await load() }
            .pushSheet(item: $form) { t in
                GroupFormSheet(group: t.group) { g in
                    form = nil
                    await load()
                    if t.group == nil, let g { go(g.id) }
                }
            }
            .alert(L.t("刪除群組", "Delete group"), isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), presenting: confirmDelete) { g in
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await remove(g) } }
            } message: { g in
                Text(L.t("刪除群組「\(g.name ?? "")」和裡面的對話？成員 agent 自己的聊天室不受影響。", "Delete the group \u{201C}\(g.name ?? "")\u{201D} and its messages? The members\u{2019} own chats are kept."))
            }
            .alert(L.t("群組", "Group"), isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
                Button(L.t("好", "OK"), role: .cancel) {}
            } message: { Text(alert ?? "") }
    }

    private var searchRow: some View {
        HStack(spacing: 9) {
            F7("search", size: 22).foregroundStyle(DP.text)
            TextField("", text: $search, prompt: Text(L.t("搜尋群組或成員", "Search groups or members")).foregroundColor(DP.text2))
                .font(.system(size: DP.searchSize)).foregroundStyle(DP.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("groups.search")
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DP.text3) }
                    .buttonStyle(.borderless).accessibilityLabel(L.t("清除", "Clear"))
            }
        }
        .padding(.leading, 11).padding(.trailing, 12)
        .frame(height: 44)
        .nativeGlass(Capsule(), fallback: DP.searchFill, interactive: true)
    }

    @ViewBuilder private func row(_ g: ChatGroup) -> some View {
        let card = GroupCard(group: g, editMode: editMode)
        if editMode {
            card
        } else {
            SwipeRow(id: g.id, open: $openSwipe, buttons: [
                SwipeButton(icon: g.notify == false ? "bell_fill" : "bell_slash_fill", color: Color(hex: 0x5E5CE6),
                            label: (g.notify == false ? L.t("開啟通知", "Turn on notifications for") : L.t("關閉通知", "Turn off notifications for")) + " " + (g.name ?? "")) { Task { await toggleNotify(g) } },
                SwipeButton(icon: "pencil", color: Color(hex: 0x8E8E93), label: L.t("編輯", "Edit") + " " + (g.name ?? "")) { form = GroupFormTarget(group: g) },
                SwipeButton(icon: "trash_fill", color: DP.red, label: L.t("刪除", "Delete") + " " + (g.name ?? "")) { confirmDelete = g },
            ]) {
                Button {
                    if openSwipe != nil { withAnimation(.snappy) { openSwipe = nil } } else { go(g.id) }
                } label: {
                    card.overlay {
                        if app.listDetailActive && detail == g.id {
                            RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.selected).allowsHitTesting(false)
                        }
                    }
                }
                .buttonStyle(CardPress())
                .accessibilityIdentifier("group.row." + (g.name ?? ""))
            }
        }
    }

    private func load() async {
        do { let r: Reply = try await app.client.get("groups"); groups = r.groups ?? []; error = nil }
        catch let e as APIError where e.isSignedOut { app.sessionEnded() }
        catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        loaded = true
    }

    private func reorder(from: IndexSet, to: Int) async {
        guard !orderBusy else { return }
        var list = groups
        list.move(fromOffsets: from, toOffset: to)
        groups = list
        orderBusy = true
        defer { orderBusy = false }
        do { let r: Reply = try await app.client.call("POST", "groups/reorder", json: ["ids": list.map(\.id)]); if let g = r.groups { groups = g } }
        catch { alert = (error as? APIError)?.message ?? error.localizedDescription; await load() }
    }

    private func toggleNotify(_ g: ChatGroup) async {
        do { let _: JSONValue = try await app.client.call("PATCH", "groups/\(g.id)", json: ["notify": g.notify == false]); await load() }
        catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func remove(_ g: ChatGroup) async {
        do { let _: JSONValue = try await app.client.call("DELETE", "groups/\(g.id)"); await load() }
        catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }
}

struct GroupFormTarget: Identifiable { let id = UUID(); let group: ChatGroup? }

/// One group's card (GroupsPage.vue list item): the lead's face with the member count at
/// its corner, the name with a muted bell, the time, "N 位成員 · 主負責 X" and the last words.
struct GroupCard: View {
    let group: ChatGroup
    var editMode = false
    @Environment(AppState.self) private var app

    private var members: [GroupMember] { group.members ?? [] }
    private var lead: GroupMember? { members.first { $0.id == group.lead } ?? members.first }
    private var leadName: String { members.first { $0.id == group.lead }?.title ?? "" }

    var body: some View {
        HStack(spacing: 16) {
            if app.agentAvatars {
                AvatarView(path: lead?.avatar, size: 45, look: .tile(0.76))
                    .overlay(alignment: .bottomTrailing) {
                        Text("\(members.count)")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                            .background(Capsule().fill(Color(hex: 0x3A3A3C)))
                            .overlay(Capsule().stroke(DP.cardSolid, lineWidth: 2))
                            .offset(x: 6, y: 5)
                            .accessibilityLabel("\(members.count) " + L.t("位成員", "members"))
                    }
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(group.name ?? "").font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
                        if group.notify == false {
                            F7("bell_slash_fill", size: 14).foregroundStyle(DP.text).opacity(0.55)
                                .accessibilityLabel(L.t("通知已關", "Notifications off"))
                        }
                    }
                    Spacer(minLength: 8)
                    Text(ISO.listTime(group.updatedAt)).font(.system(size: 17)).foregroundStyle(DP.text2).lineLimit(1)
                }
                .frame(minHeight: 23.8)
                Text("\(members.count) " + L.t("位成員", "members") + " · " + L.t("主負責", "Lead") + " " + leadName)
                    .font(.system(size: 15)).foregroundStyle(DP.text).lineLimit(1)
                    .frame(minHeight: 21, alignment: .leading)
                Text((group.preview ?? "").isEmpty ? L.t("尚無對話", "No messages yet") : group.preview!)
                    .font(.system(size: 15)).lineSpacing(3).foregroundStyle(DP.rowText)
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            .padding(.trailing, editMode ? 0 : 28)
        }
        // The chevron on the name's line, as in the PWA.
        .overlay(alignment: .topTrailing) {
            if !editMode { ListChevron().frame(height: 23.8) }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.card)
            .padding(.trailing, editMode ? -36 : 0))
        .contentShape(RoundedRectangle(cornerRadius: DP.radiusCard))
        .accessibilityElement(children: .combine)
    }
}
