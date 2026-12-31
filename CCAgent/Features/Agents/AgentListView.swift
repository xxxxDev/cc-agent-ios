import SwiftUI

struct ChatRoute: Hashable { let id: String; var messageId: String? = nil }
enum AgentsRoute: Hashable { case deleted, groups }
/// A page on the Agents stack, by kind, so a change of layout can take the group pages out of it.
enum AgentsPage: Hashable { case chat(ChatRoute), group(String), deleted, groups }

/// The Agents tab, as ChatListPage.vue: large title with Edit, deleted agents and new
/// agent; a search pill with the source button; one list of cards in pins, sources and
/// groups; Edit mode with ticks, bulk actions, groups and dragging.
struct AgentListView: View {
    @Environment(AppState.self) private var app
    @State private var model = AgentListModel()
    @State private var found = MessageSearch()
    @State private var path: [AgentsPage] = []
    @Environment(\.tabOnScreen) private var tabOnScreen
    @FocusState private var searching: Bool
    @State private var openSwipe: String?
    @State private var toast: String?
    @State private var showNew = false
    // Dialogs
    @State private var confirmStop: Agent?
    @State private var confirmDelete: Agent?
    @State private var renaming: Agent?
    @State private var renameText = ""
    @State private var editingGroup: String?
    @State private var deletingGroup: ListGroup?
    @State private var newGroupSource: String?
    @State private var groupText = ""
    @State private var bulk: String?
    /// The chat open beside the list on a wide window (listDetail.js).
    @State private var detail: ChatRoute?
    @State private var showSplit = false
    @State private var stuck = StuckRow()

    struct Pages: Equatable { var path: [AgentsPage]; var detail: ChatRoute?; var behind: Behind? }
    /// The group pages taken out on a computer from under what was opened from them, put back
    /// in place on a phone's layout.
    /// `top`: nothing was over them, so on a computer they show in the Agents page's place and
    /// come back only if the same room is still what the group list shows.
    struct Behind: Equatable { var at: Int; var pages: [AgentsPage]; var top: Bool }
    @State private var behind: Behind?
    private func pushGroups() { path.append(.groups) }
    private func pushRoom(_ id: String) { path.append(.group(id)) }

    /// The pages of the tab as it was before the window's layout changed, as this layout has them.
    /// On a computer the group list and a room on it are the group list's own (GroupsView, in
    /// the Agents page's place); what was opened from the room stays here, over the agents.
    private func goOn(_ was: Pages) {
        path = was.path
        behind = nil  // worked out again from what was kept, never left from before
        if app.wide, app.groupsInAgents, let i = path.firstIndex(where: { if case .groups = $0 { true } else if case .group = $0 { true } else { false } }) {
            var room: String?, end = i + 1
            if case .group(let id) = path[i] { room = id }
            else if end < path.count, case .group(let id) = path[end] { room = id; end += 1 }
            let rest = Array(path[end...])
            behind = rest.isEmpty && i == 0 ? nil : Behind(at: i, pages: Array(path[i..<end]), top: rest.isEmpty)
            path = Array(path[..<i]) + rest
            app.kept["groups"] = GroupsView.Pages(path: room.map { [GroupRoute(id: $0)] } ?? [], detail: nil)
            app.agentsOnGroups = rest.isEmpty
        }
        if !app.wide, let b = was.behind, path.count >= b.at {
            if !b.top { path.insert(contentsOf: b.pages, at: b.at) }
            else if app.groupsInAgents, app.agentsOnGroups, let g = app.kept["groups"] as? GroupsView.Pages,
                    (g.detail ?? g.path.last?.id) == b.pages.compactMap({ if case .group(let id) = $0 { id } else { nil } }).last {
                path.insert(contentsOf: b.pages, at: b.at)
                app.agentsOnGroups = false
                app.kept["groups"] = nil
            }
        }
        if let d = was.detail { if app.listDetailActive { detail = d } else { path.append(.chat(d)) } }
        if !app.wide, app.groupsInAgents, app.agentsOnGroups {
            app.agentsOnGroups = false
            let g = app.kept.removeValue(forKey: "groups") as? GroupsView.Pages
            pushGroups()
            if let id = g?.detail ?? g?.path.last?.id { pushRoom(id) }
        }
    }

    private var isAdmin: Bool { app.user?.isAdmin == true }

    /// A chat opens beside the list when the window is wide enough, otherwise on top of it.
    private func open(_ r: ChatRoute) {
        model.opened(app, r.id)
        if app.listDetailActive { detail = r } else { path.append(.chat(r)) }
    }

    var body: some View {
        ListDetail(showDetail: app.listDetailActive && detail != nil) {
            listStack
        } detail: {
            if let d = detail {
                NavigationStack {
                    ConversationView(agentId: d.id, jumpTo: d.messageId)
                        .environment(\.closeDetail) { detail = nil }
                }
                .id(d)
                .tint(DP.accent)
            }
        }
        .background { findKey }
        .onChange(of: app.retap) { _, t in if t?.tab == "chat", !app.groupsShowing { if detail != nil { detail = nil } else if !path.isEmpty { path.removeLast() } else { app.toTop = t } } }
        // Deleted while open beside the list: it closes.
        .onChange(of: model.agents.map(\.id)) { _, ids in
            if let d = detail, model.loaded, !ids.contains(d.id) { detail = nil }
        }
        .fullScreenCover(isPresented: $showSplit) {
            SplitView { id in
                showSplit = false
                if let id { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open(ChatRoute(id: id)) } }
            }
            .environment(app)
            // Esc on a keyboard closed the whole split, its unsaved Agent Profiles with it.
            .interactiveDismissDisabled()
        }
        .keepsPages("chat", Binding { Pages(path: path, detail: detail, behind: behind) } set: { _ in }, empty: path.isEmpty && detail == nil) { goOn($0) }
        // Gone back below them, or the group list opened again: they are not under anything.
        .onChange(of: path.count) { _, n in if let b = behind, n < b.at { behind = nil } }
        // Narrowed below the width: what was beside the list goes on top of it.
        .onChange(of: app.listDetailActive) { _, on in
            if !on, let d = detail { detail = nil; path.append(.chat(d)) }
        }
    }

    /// Edit mode with the drag handles (canSort, without its busy moments).
    private var handlePad: CGFloat { model.editMode && model.search.isEmpty && model.shownSource != "recent" ? 15 : 0 }

    private var pinsSearch: Bool { app.windowWidth < 768 || (app.listDetailActive && detail != nil) }

    private var listStack: some View {
        NavigationStack(path: $path) {
            List {
                SearchPinned(on: pinsSearch, top: 27.3, bottom: 11.4, trailing: 20 - handlePad) { searchRow } rows: {
                // With the server out of reach the note above the page says so; neither the
                // network error nor the empty-list line shows.
                if let e = model.error, !app.connectionTrouble {
                    // ChatListPage.vue <f7-block role="alert">: plain text, 20 in as measured (no red).
                    Text(e).font(.system(size: 17)).foregroundStyle(DP.text).frame(maxWidth: .infinity, alignment: .leading).plainRow(leading: 20, trailing: 20, top: 0, bottom: 14)
                }
                if model.editMode { selectAllRow.sticksUnderSearch(stuck).plainRow(leading: 30, trailing: 30 - handlePad, top: 22, bottom: 4) }
                ForEach(model.rows) { row in
                    rowView(row).moveDisabled(!movable(row))
                        .opacity(model.fenced(row) ? 0.4 : 1).animation(.easeOut(duration: 0.2), value: model.held)
                        .modifier(DropShake(on: model.refused == row.id))
                }
                .onMove { from, to in Task { await model.move(app, from: from, to: to) } }
                if model.loaded && model.filtered.isEmpty && !app.connectionTrouble {
                    Text(!model.search.isEmpty ? L.t("沒有符合的 Agent", "No matching agents") : isAdmin ? L.t("從一個新的想法開始。", "Start with a new idea.") : L.t("還沒有 Agent。Agent 由管理員建立，請聯絡 CC Agent 管理員。", "No agents yet. Agents are created by an admin; please contact your CC Agent admin."))
                        .font(.system(size: 17)).foregroundStyle(DP.text2).plainRow(top: 8)
                }
                if !model.editMode && !model.search.trimmingCharacters(in: .whitespaces).isEmpty { messageHits }
                Color.clear.frame(height: 20).plainRow()
                }
            }
            .listStyle(.plain)
            .stuckRow(stuck, on: model.editMode && pinsSearch, leading: 30, trailing: 30 - handlePad) { selectAllRow }
            // Rows as tall as they draw: the List's 44 minimum made the section headers taller than the PWA's.
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden)
            .scrollsToTop("chat")
            .background { if model.canSort { HandleWatch(rows: { model.rows }, held: { model.held = $0 }) } }
            .desktopColumn()
            .background(DP.page.ignoresSafeArea())
            .environment(\.editMode, .constant(model.canSort ? .active : .inactive))
            // The list's drag handle keeps to the cell's edge: the list stands 15 short of the
            // screen while it shows, so the handle falls inside the card as the PWA's.
            .padding(.trailing, handlePad)
            .background(DP.page.ignoresSafeArea())
            .largeTitle("Agents")
            .pinnedSearchBar(pinsSearch)
            .toolbar { toolbar }
            .refreshable { await model.load(app) }
            .navigationDestination(for: AgentsPage.self) { p in
                switch p {
                case .chat(let r): ConversationView(agentId: r.id, jumpTo: r.messageId)
                case .group(let id): GroupRoomView(groupId: id)
                case .deleted: DeletedAgentsView { await model.load(app) }
                case .groups: GroupsView { pushRoom($0) }
                }
            }
            .onChange(of: app.openChat, initial: true) { _, id in
                guard let id else { return }
                app.openChat = nil
                open(ChatRoute(id: id))
            }
            .onChange(of: app.openGroup, initial: true) { _, id in
                guard let id, !app.groupsApart else { return }
                app.openGroup = nil
                pushRoom(id)
            }
            .task(id: app.changeTick) { await model.load(app) }
            .onChange(of: model.search) { _, q in runSearch(q) }
            .pushSheet(isPresented: $showNew) {
                NewAgentSheet { id in
                    await model.load(app)
                    open(ChatRoute(id: id))
                }
            }
            .overlay(alignment: .bottom) { if let toast { ToastView(text: toast) } }
            .apply { attachDialogs($0) }
        }
        .tint(DP.accent)
    }

    // MARK: navbar

    // The PWA's navbar buttons (skin.css .navbar a.link): each its own solid face, 16 apart
    // (measured beside the home-screen PWA), no shared glass.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 16) {
                Button {
                    withAnimation { model.editMode.toggle(); model.chosen = []; openSwipe = nil }
                } label: { Text(model.editMode ? "Done" : "Edit").font(.system(size: 17)).fixedSize().navFace(words: true) }
                .disabled(model.orderBusy)
                .accessibilityLabel(L.t("編輯 Agent 清單", "Edit agents"))
                .accessibilityIdentifier("list.edit")
                if model.editMode && isAdmin {
                    Button { bulk = "stop" } label: { F7("pause_circle").navFace() }
                        .disabled(model.bulkBusy).accessibilityLabel(model.chosen.isEmpty ? L.t("全部暫停", "Pause all") : L.t("暫停選取的 Agent", "Pause selected agents"))
                    Button { bulk = "start" } label: { F7("play_circle").navFace() }
                        .disabled(model.bulkBusy).accessibilityLabel(model.chosen.isEmpty ? L.t("全部啟動", "Start all") : L.t("啟動選取的 Agent", "Start selected agents"))
                    Button { bulk = "restart" } label: { F7("arrow_clockwise_circle").navFace() }
                        .disabled(model.bulkBusy).accessibilityLabel(model.chosen.isEmpty ? L.t("全部重啟", "Restart all") : L.t("重啟選取的 Agent", "Restart selected agents"))
                    if !model.chosenList.isEmpty {
                        Text(L.t("已選", "Selected") + " \(model.chosenList.count)").font(.system(size: 12)).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 10).fill(DP.text.opacity(0.14)))
                            .padding(.leading, -12)
                    }
                }
            }
            .buttonStyle(.plain).foregroundStyle(DP.text)
        }
        .ownFace()
        // Edit hides them where the bar is narrow (max-width 599).
        if (!model.editMode || app.windowWidth >= 600) && isAdmin {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 16) {
                    // A computer: the split view (ChatListPage.vue split link, admin, 1024 and up).
                    if app.wide {
                        Button { showSplit = true } label: { F7("square_grid_2x2").navFace() }
                            .help(L.t("分割畫面", "Split view"))
                            .accessibilityLabel(L.t("分割畫面", "Split view")).accessibilityIdentifier("agents.split")
                    }
                    Button { path.append(.deleted) } label: { F7("trash").navFace() }
                        .accessibilityLabel(L.t("已刪除的 Agent", "Deleted agents"))
                    Button { showNew = true } label: { F7("plus").navFace() }
                        .accessibilityLabel(L.t("新增 agent", "New agent"))
                        .accessibilityIdentifier("agents.new")
                }
                .buttonStyle(.plain).foregroundStyle(DP.text)
            }
            .ownFace()
        }
    }

    // MARK: search row

    @ViewBuilder private var findKey: some View {
        // ⌘F on the list: its search box (a chat open beside it has its own).
        if tabOnScreen, path.isEmpty, detail == nil, !showSplit {
            Button("") { searching = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
    }

    private var searchRow: some View {
        HStack(spacing: 16) {
            HStack(spacing: 9) {
                F7("search", size: 22).foregroundStyle(DP.text)
                TextField("", text: $model.search, prompt: Text(L.t("搜尋 Agent 或聊天記錄", "Search agents or chats")).foregroundColor(DP.text2))
                    .focused($searching)
                    .font(.system(size: DP.searchSize)).foregroundStyle(DP.text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("agents.search")
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DP.text3) }
                        .buttonStyle(.borderless).accessibilityLabel(L.t("清除", "Clear"))
                }
            }
            .padding(.leading, 11).padding(.trailing, 12)
            .frame(height: 44)
            .nativeGlass(Capsule(), fallback: DP.searchFill, interactive: true)
            // The source's logo itself, a circle (ChatListPage.vue .agent-source).
            GlassMenuButton(items: { model.sources.map { s in GlassMenuItem(source: s, chosen: s == model.shownSource, label: AgentSource.name(s)) { model.source = s } } }, lift: 21) {
                Group {
                    // All and Recent are no brand: their sign on the group button's own ground.
                    if model.shownSource == "all" || model.shownSource == "recent" {
                        SourceSign(recent: model.shownSource == "recent").frame(width: 44, height: 44).foregroundStyle(DP.text)
                            .nativeGlass(Circle(), fallback: DP.searchFill, interactive: true)
                    } else { SourceIcon(id: model.shownSource, size: 44, circle: true) }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.orderBusy)
            .accessibilityLabel(L.t("Agent 來源", "Agent source") + "：" + AgentSource.name(model.shownSource))
            .accessibilityIdentifier("agents.source")
            // Group chats, while they have no tab of their own (agentsSide.js).
            if app.groupsInAgents {
                Button { if app.wide { app.agentsOnGroups = true } else { pushGroups() } } label: {
                    F7("person_3_fill", size: 21).foregroundStyle(DP.text)
                        .frame(width: 44, height: 44)
                        .nativeGlass(Circle(), fallback: DP.searchFill, interactive: true)
                }
                .buttonStyle(.plain)
                .help(L.t("群聊", "Group chats"))
                .accessibilityLabel(L.t("群聊", "Group chats"))
                .accessibilityIdentifier("agents.groups")
            }
        }
    }

    // MARK: Edit mode's row of choices

    private var selectAllRow: some View {
        SelectAllRow(model: model, newGroup: startNewGroup)
    }

    // MARK: rows

    private func movable(_ row: ListRow) -> Bool {
        guard model.canSort else { return false }
        switch row {
        case .agent(_, _, let pinned, _, _): return !pinned && model.prefs.autoSort != true
        case .group: return true
        default: return false
        }
    }

    @ViewBuilder private func rowView(_ row: ListRow) -> some View {
        switch row {
        case .pins:
            HStack(spacing: 6) {
                F7("pin_fill", size: 14)
                Text(L.t("已釘選", "Pinned"))
            }
            .dpSectionLabel()
            // Header gaps measured beside the home-screen PWA.
            .plainRow(leading: model.editMode ? 46 : 36, top: 25, bottom: 11)
        case .source(let s):
            HStack(spacing: 8) {
                SourceIcon(id: s, size: 20)
                Text(AgentSource.name(s))
            }
            .dpSectionLabel()
            .plainRow(leading: model.editMode ? 46 : 36, top: 26.5, bottom: 9.7)
        case .group(let g, let members, let folded):
            if model.editMode {
                groupRow(g, members: members, folded: folded)
                    .boxRow(top: true, bottom: false, insets: EdgeInsets(top: 10, leading: 46, bottom: 13, trailing: 36 - handlePad), short: handlePad, above: 0)
            } else {
                groupRow(g, members: members, folded: folded)
                    .plainRow(leading: model.shownSource == "all" ? 54 : 38, trailing: 36 - handlePad, top: 22.6, bottom: 3.4)
            }
        case .slot:
            Text(L.t("把 Agent 拖到這裡", "Drag an agent here"))
                .font(.system(size: 13)).foregroundStyle(DP.text2)
                .frame(maxWidth: .infinity, minHeight: 64)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(DP.text.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .boxRow(top: false, bottom: true, insets: EdgeInsets(top: 5, leading: 30, bottom: 10, trailing: 30 - handlePad), short: handlePad, below: 0)
        case .gap:
            Color.clear.frame(height: 22).plainRow()
        case .tail:
            Color.clear.frame(height: 5).plainRow()
        case .agent(let a, let group, let pinned, _, let last) where model.editMode && group != nil:
            agentRow(a, pinned: pinned)
                .boxRow(top: false, bottom: last, insets: EdgeInsets(top: 5, leading: 30, bottom: last ? 10 : 5, trailing: handlePad > 0 ? 7 : 37), short: handlePad, below: 0)
        case .agent(let a, _, let pinned, let inSource, _):
            // In Edit mode every card stands 32 in and ends 35 short of the edge, pinned or not,
            // the drag handle inside it (ChatListPage sortable, measured).
            agentRow(a, pinned: pinned)
                .plainRow(leading: model.editMode ? 30 : inSource ? 38 : 20, trailing: !model.editMode ? 20 : handlePad > 0 ? (pinned ? 14 : 7) : 37, top: 5, bottom: 5)
        }
    }

    @ViewBuilder private func groupRow(_ g: ListGroup, members: [Agent], folded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: model.editMode ? 4 : 8) {
                if model.editMode {
                    let ids = Set(members.map(\.id))
                    let all = !ids.isEmpty && ids.isSubset(of: model.chosen)
                    if !members.isEmpty {
                        Button { if all { model.chosen.subtract(ids) } else { model.chosen.formUnion(ids) } } label: {
                            F7(all ? "checkmark_circle_fill" : "circle", size: 17).foregroundStyle(all ? DP.green : DP.text2).frame(width: 28)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L.t("選取", "Select") + " " + (g.name ?? ""))
                    } else { Color.clear.frame(width: 28, height: 1) }  // the tick's place kept (agent-select-spacer)
                    if editingGroup == g.id {
                        GroupNameField(name: g.name ?? "") { n in
                            if editingGroup == g.id { editingGroup = nil }
                            if let n, n != g.name { Task { await model.renameGroup(app, g.id, n) } }
                        }
                    } else {
                        Button { editingGroup = g.id } label: {
                            Text(g.name ?? "").lineLimit(1).foregroundStyle(DP.text)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityHint(L.t("點一下改名", "Tap to rename"))
                        Spacer()
                    }
                    Button { deletingGroup = g } label: { F7("minus_circle_fill", size: 17).foregroundStyle(DP.red) }
                        .buttonStyle(.borderless).accessibilityLabel(L.t("刪除群組", "Delete group") + " " + (g.name ?? ""))
                } else {
                    Button { withAnimation(.snappy) { model.toggleCollapse(g.id) } } label: {
                        HStack(spacing: 8) {
                            Text(g.name ?? "").lineLimit(1).foregroundStyle(DP.text)
                            if folded { Text("\(members.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(DP.text2) }
                            Spacer()
                            F7("chevron_down", size: 14).foregroundStyle(DP.text2)
                                .rotationEffect(.degrees(folded ? -90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel((folded ? L.t("展開群組", "Expand group") : L.t("收合群組", "Collapse group")) + " " + (g.name ?? ""))
                }
            }
            .font(.system(size: 16, weight: .semibold))
            .frame(minHeight: 28)
            if folded {
                FlowLayout(spacing: 6) {
                    ForEach(members) { a in
                        Button { open(ChatRoute(id: a.id)) } label: {
                            HStack(spacing: 5) {
                                if a.thinking || a.activity { ProgressView().controlSize(.mini).tint(a.activity ? Color(hex: 0xFF9500) : DP.green) }
                                else { Circle().fill(a.activity ? Color(hex: 0xFF9500) : a.connected == true ? DP.green : Color(hex: 0x8E8E93)).frame(width: 7, height: 7) }
                                Text(a.name).lineLimit(1)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(a.thinking ? DP.green : DP.text2)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(Capsule().fill(a.thinking ? DP.green.opacity(0.14) : DP.text.opacity(0.12)))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    @ViewBuilder private func agentRow(_ a: Agent, pinned: Bool) -> some View {
        let card = AgentCard(agent: a, pinned: pinned, editMode: model.editMode, sortable: model.canSort, chosen: model.chosen.contains(a.id), isAdmin: isAdmin,
                             busy: model.busyIds.contains(a.id),
                             onChoose: { model.toggleChosen(a.id) },
                             onRename: { renameText = a.title ?? ""; renaming = a },
                             onDelete: { confirmDelete = a })
        if model.editMode {
            card.contentShape(Rectangle()).onTapGesture { model.toggleChosen(a.id) }
        } else {
            SwipeRow(id: a.id, open: $openSwipe, buttons: swipeButtons(a)) {
                Button {
                    // A long press opened the menu: letting go is not a tap.
                    if app.glassMenu != nil { return }
                    if openSwipe != nil { withAnimation(.snappy) { openSwipe = nil } } else { open(ChatRoute(id: a.id)) }
                } label: {
                    card.overlay {
                        if app.listDetailActive && detail?.id == a.id {
                            RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.selected).allowsHitTesting(false)
                        }
                    }
                }
                .buttonStyle(CardPress())
                .accessibilityIdentifier("agent.row." + a.name)
            }
            .gesture(LongPressAt { at in openSwipe = nil; app.glassMenu = GlassMenuState(at: at, items: menuItems(a)) })
            .gesture(RightClickAt { at in openSwipe = nil; app.glassMenu = GlassMenuState(at: at, items: menuItems(a)) })
            .accessibilityActions {
                ForEach(menuItems(a)) { it in Button(it.label, action: it.action) }
            }
        }
    }

    /// ChatListPage.vue rowMenu: pin, and for an admin rename and delete.
    private func menuItems(_ a: Agent) -> [GlassMenuItem] {
        var m = [GlassMenuItem(icon: model.isPinned(a.id) ? "pin.slash" : "pin", label: model.isPinned(a.id) ? L.t("取消釘選", "Unpin") : L.t("釘選", "Pin")) { Task { await model.togglePin(app, a) } }]
        if isAdmin {
            m.append(GlassMenuItem(icon: "pencil", label: L.t("重新命名", "Rename")) { renameText = a.title ?? ""; renaming = a })
            m.append(GlassMenuItem(icon: "trash", label: L.t("刪除", "Delete"), danger: true) { confirmDelete = a })
        }
        return m
    }

    private func swipeButtons(_ a: Agent) -> [SwipeButton] {
        var b: [SwipeButton] = []
        if a.isStopped {
            b.append(SwipeButton(icon: "play_fill", color: DP.green, label: L.t("啟動", "Start") + " " + a.name) { Task { await model.act(app, a, "start") } })
        } else {
            b.append(SwipeButton(icon: "pause_fill", color: Color(hex: 0xFF9F0A), label: L.t("暫停", "Pause") + " " + a.name) {
                if a.phase == "busy" { confirmStop = a } else { Task { await model.act(app, a, "stop") } }
            })
        }
        if isAdmin { b.append(SwipeButton(icon: "trash_fill", color: DP.red, label: L.t("刪除", "Delete") + " " + a.name) { confirmDelete = a }) }
        return b
    }

    // MARK: message hits (MessageSearchResults.vue)

    private var messageHits: some View {
        MessageHits(search: found, query: model.search, everywhere: true, when: { ISO.short($0) }) { h in
            open(ChatRoute(id: h.conversationId ?? "", messageId: h.messageId))
        }
    }

    private func runSearch(_ q: String) {
        let client = app.client
        found.run(q) { try await client.call("POST", "conversations/search", json: ["q": $0], as: SearchReply.self) }
    }

    private func startNewGroup() {
        groupText = ""
        // Every group is Claude Code's, the only source (agent-chat.js addGroup).
        newGroupSource = "native"
    }

    private func showToast(_ t: String) {
        guard !t.isEmpty else { return }
        withAnimation { toast = t }
        Task { try? await Task.sleep(for: .seconds(2.2)); withAnimation { toast = nil } }
    }

    // MARK: dialogs

    func attachDialogs<C: View>(_ content: C) -> some View {
        let names = model.chosenList.map(\.name).joined(separator: "、")
        return content
            .alert(L.t("暫停執行", "Pause") + "「" + (confirmStop?.name ?? "") + "」", isPresented: isSet($confirmStop), presenting: confirmStop) { a in
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await model.act(app, a, "stop") } }
            } message: { _ in Text(L.t("暫停會中斷執行中的回覆。聊天紀錄仍會保留。", "Pausing interrupts the current reply. Chat history will be kept.")) }
            .alert(L.t("刪除 Agent", "Delete agent"), isPresented: isSet($confirmDelete), presenting: confirmDelete) { a in
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await model.act(app, a, "archive") } }
            } message: { _ in
                if let d = model.retentionDays, d > 0 {
                    Text(L.t("停止此對話的 Claude 並從清單移除？紀錄會在本機保留 \(d) 天後永久刪除，期間可在「已刪除的 Agent」復原。", "Stop this agent and remove it from the list? Its records are kept here for \(d) days, then purged; until then it can be restored from Deleted agents."))
                } else {
                    Text(L.t("停止此對話的 Claude 並從清單移除？紀錄會留在本機，可在「已刪除的 Agent」復原。", "Stop this agent and remove it from the list? Its records stay here and it can be restored from Deleted agents."))
                }
            }
            .alert(L.t("重新命名", "Rename"), isPresented: isSet($renaming), presenting: renaming) { a in
                TextField(L.t("輸入 Agent 名稱", "Enter agent name"), text: $renameText)
                Button(L.t("好", "OK")) {
                    let t = renameText.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { Task { await model.act(app, a, "rename", body: ["title": t]) } }
                }
                Button(L.t("取消", "Cancel"), role: .cancel) {}
            }
            .alert(L.t("新增群組", "New group"), isPresented: isSet($newGroupSource), presenting: newGroupSource) { s in
                TextField(L.t("群組名稱", "Group name"), text: $groupText)
                Button(L.t("新增", "Add")) {
                    let n = groupText.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { Task { await model.addGroup(app, name: n, source: s) } }
                }
                Button(L.t("取消", "Cancel"), role: .cancel) {}
            }
            .alert(L.t("刪除群組", "Delete group") + "「" + (deletingGroup?.name ?? "") + "」", isPresented: isSet($deletingGroup), presenting: deletingGroup) { g in
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await model.deleteGroup(app, g.id) } }
            } message: { _ in Text(L.t("裡面的 Agent 會回到最上面，不會被刪除。", "Its Agents go back to the top; none are deleted.")) }
            .alert(L.t("沒有全部完成", "Not all done"), isPresented: Binding(get: { model.bulkFailed != nil }, set: { if !$0 { model.bulkFailed = nil } })) {
                Button(L.t("好", "OK"), role: .cancel) {}
            } message: { Text(model.bulkFailed ?? "") }
            .alert(bulkTitle, isPresented: isSet($bulk), presenting: bulk) { k in
                Button(L.t("好", "OK")) { Task { showToast(await model.every(app, k)) } }
                Button(L.t("取消", "Cancel"), role: .cancel) {}
            } message: { k in
                Text((names.isEmpty ? "" : names + "\n") + (k == "start" ? (names.isEmpty ? L.t("重新連線所有 Agent？", "Reconnect every agent?") : "") : names.isEmpty ? (k == "stop" ? L.t("暫停所有 Agent？執行中的回覆會中斷，聊天紀錄保留。", "Pause every agent? A reply in progress is interrupted; the conversations are kept.") : L.t("重啟清單上的所有 Agent？執行中的回覆會中斷，聊天紀錄保留。", "Restart every agent on this list? A reply in progress stops; the chat is kept.")) : L.t("執行中的回覆會中斷，聊天紀錄保留。", "Replies in progress stop; chat history is kept.")))
            }
    }

    private var bulkTitle: String {
        let some = !model.chosen.isEmpty
        switch bulk {
        case "stop": return some ? L.t("暫停選取的 Agent", "Pause selected agents") : L.t("全部暫停", "Pause all")
        case "start": return some ? L.t("啟動選取的 Agent", "Start selected agents") : L.t("全部啟動", "Start all")
        default: return some ? L.t("重啟選取的 Agent", "Restart selected agents") : L.t("全部重啟", "Restart all")
        }
    }

    private func isSet<T>(_ b: Binding<T?>) -> Binding<Bool> { Binding(get: { b.wrappedValue != nil }, set: { if !$0 { b.wrappedValue = nil } }) }
}

/// One agent's card (ChatListPage.vue rows): avatar with its light, name, two lines
/// of the last message, the unread badge and chevron; Edit mode adds tick and delete.
struct AgentCard: View {
    let agent: Agent
    var pinned = false
    var editMode = false
    /// The list shows drag handles (not while searching, in 最近, or sorting by itself).
    var sortable = false
    var chosen = false
    var isAdmin = false
    var busy = false
    var onChoose: () -> Void = {}
    var onRename: () -> Void = {}
    var onDelete: () -> Void = {}
    @Environment(\.inListColumn) private var column
    @Environment(AppState.self) private var app

    var body: some View {
        HStack(spacing: 0) {
            if editMode {
                Button(action: onChoose) {
                    F7(chosen ? "checkmark_circle_fill" : "circle", size: 17)
                        .foregroundStyle(chosen ? DP.green : DP.text2)
                }
                .buttonStyle(.borderless)
                .frame(width: 28).padding(.leading, 5).padding(.trailing, 4)
                .accessibilityLabel(L.t("選取", "Select") + " " + agent.name)
                .accessibilityValue(chosen ? L.t("已選", "Selected") : "")
            }
            if app.agentAvatars {
                AgentAvatar(agent: agent, size: 45)
                    .padding(.trailing, 16)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    // Without the picture the light stands before the name, in 20 (.name-line).
                    if !app.agentAvatars { NameLight(agent: agent).padding(.trailing, -4) }
                    if editMode && isAdmin {
                        Button(action: onRename) { Text(agent.name).lineLimit(1).foregroundStyle(DP.text) }.buttonStyle(.borderless)
                    } else {
                        Text(agent.name).lineLimit(1)
                    }
                    if pinned && !editMode {
                        F7("pin_fill", size: 12).foregroundStyle(DP.text2).accessibilityElement().accessibilityLabel(L.t("已釘選", "Pinned"))
                    }
                }
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text)
                .frame(minHeight: 23.8)
                // The name runs 6 further than the preview, up to the chevron (or the badge).
                .padding(.trailing, !editMode && (busy || (agent.unread ?? 0) > 0) ? 21 : (!editMode ? -9.6 : isAdmin ? -12 : 0))
                // f7 media list: 15 px text on a 21 px line, two lines.
                PreviewText(text: preview, color: waiting != nil ? Color(hex: 0xFF9F0A) : DP.rowText, lines: column ? 1 : 2)
                    // Under the name, not under its light.
                    .padding(.leading, app.agentAvatars ? 0 : 20)
                    .accessibilityElement().accessibilityLabel(preview)
            }
            // The text takes the row up to 28 short of the card's padding (a Spacer here took a
            // share of the width and wrapped the preview two characters early).
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, editMode ? (isAdmin ? 42 : 8) : trailingRoom)
            if editMode && isAdmin {
                Button(action: onDelete) { F7("minus_circle_fill", size: 17).foregroundStyle(DP.red) }
                    .buttonStyle(.borderless).accessibilityLabel(L.t("刪除", "Delete") + " " + agent.name)
            }
        }
        // The badge and the chevron sit on the name's line (f7 media list).
        .overlay(alignment: .topTrailing) {
            if !editMode {
                Group {
                    if busy { ProgressView().controlSize(.small) }
                    else if let u = agent.unread, u > 0 {
                        Text(u > 99 ? "99+" : "\(u)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 4).frame(minWidth: 20, minHeight: 20)
                            .background(Capsule().fill(DP.red))
                            .accessibilityLabel(L.t("\(u) 則未讀", "\(u) unread"))
                    }
                }
                .padding(.top, 2).padding(.trailing, column ? 0 : 21)
            }
        }
        .overlay(alignment: .topTrailing) {
            // In the list column the rows are compact, with no chevron (listDetail.css). On the
            // name's line, as the home-screen PWA draws it (measured).
            if !editMode && !column {
                ListChevron().frame(height: 23.8)
            }
        }
        .padding(.leading, editMode ? 10 : 16).padding(.trailing, editMode ? 8 : 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // In edit mode the PWA's card runs under the drag handle (ChatListPage sortable):
        // the list's own handle sits outside the row, so the card reaches under it.
        .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.card)
            .padding(.trailing, sortable && !pinned ? -36 : 0))
        .contentShape(RoundedRectangle(cornerRadius: DP.radiusCard))
        .accessibilityElement(children: .combine)
    }

    /// The PWA keeps 28 pt clear of the chevron; a badge only shares the short name line.
    private let trailingRoom: CGFloat = 28

    private var waiting: String? {
        guard isAdmin, let p = agent.terminalPrompt else { return nil }
        let what = (p.title ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "☐☒✔ ")).trimmingCharacters(in: .whitespaces)
        let alt = what.isEmpty ? (p.body?.split(separator: "\n").first.map(String.init) ?? p.options?.first?.label ?? "") : what
        return alt.isEmpty ? L.t("終端機在等你選擇", "The terminal is waiting for your choice") : L.t("終端機在等你選擇：", "The terminal is waiting for your choice: ") + alt
    }
    private var preview: String {
        if let w = waiting { return w }
        if let p = agent.preview, !p.isEmpty { return p }
        return L.t("尚無對話", "No messages yet")
    }
}

/// The agent's picture or symbol on a glass tile, with its light at the corner.
struct AgentAvatar: View {
    let agent: Agent
    var size: CGFloat = 45
    var light = true
    var body: some View {
        AvatarView(path: agent.avatar, size: size)
            .overlay(alignment: .bottomTrailing) {
                if light { PresenceLight(agent: agent).offset(x: 6, y: 6) }
            }
    }
}

/// ChatListPage.vue:323-341: a 14 pt dot with a ring in the page colour, or a 20 pt spinner
/// (green while answering, orange while starting, compacting or handing over).
struct PresenceLight: View {
    let agent: Agent
    var body: some View {
        Group {
            if agent.thinking || agent.activity {
                ProgressView().controlSize(.mini).tint(agent.activity ? DP.accentBlue : DP.green)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(DP.page))
            } else {
                Circle().fill(agent.connected == true ? DP.green : Color(hex: 0x8E8E93))
                    .frame(width: 14, height: 14)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(DP.page))
            }
        }
        .accessibilityLabel(agent.presenceLabel)
    }
}

/// The light before an agent's name in a list without pictures (.presence-dot.beside-name): the
/// conversation's own 9 pt dot, or a 12 pt spinner; 20 wide either way, so the names line up.
struct NameLight: View {
    let agent: Agent
    var body: some View {
        Group {
            if agent.thinking || agent.activity {
                ProgressView().controlSize(.mini).tint(agent.activity ? DP.accentBlue : DP.green)
                    .scaleEffect(0.8).frame(width: 12, height: 12)
            } else {
                Circle().fill(agent.connected == true ? DP.green : Color(hex: 0x8E8E93))
                    .frame(width: 9, height: 9).padding(.leading, 2)
            }
        }
        .frame(width: 20, alignment: .leading)
        .accessibilityElement().accessibilityLabel(agent.presenceLabel)
    }
}

/// The state dot in the chat's title (chatPage.css:74-78): 9 pt, grey, green or orange.
struct StateDot: View {
    let state: AgentState
    var body: some View {
        Circle().fill(color).frame(width: 9, height: 9).accessibilityLabel(state.label)
    }
    var color: Color {
        switch state {
        case .online, .thinking, .background: return DP.green
        case .starting, .compacting, .rotating: return DP.accentBlue
        case .waiting: return Color(hex: 0xFF9500)
        case .error: return DP.red
        default: return Color(hex: 0x8E8E93)
        }
    }
}

/// All's four squares, or Recent's clock (ChatListPage.vue .agent-source-sign, on 48).
private struct SourceSign: View {
    let recent: Bool
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 48, y: size.height / 48)
            if recent {
                var p = Path(ellipseIn: CGRect(x: 13, y: 13, width: 22, height: 22))
                p.move(to: CGPoint(x: 24, y: 17.5)); p.addLine(to: CGPoint(x: 24, y: 24)); p.addLine(to: CGPoint(x: 28.5, y: 27))
                c.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            } else {
                for (x, y) in [(13.0, 13.0), (26.0, 13.0), (13.0, 26.0), (26.0, 26.0)] {
                    c.fill(Path(roundedRect: CGRect(x: x, y: y, width: 9, height: 9), cornerRadius: 2), with: .foreground)
                }
            }
        }
    }
}

struct SourceIcon: View {
    let id: String
    var size: CGFloat = 20
    var circle = false
    /// The corner's share of its size.
    var share: CGFloat = 0.3
    var body: some View {
        if let n = AgentSource.icon(id) {
            let r = RoundedRectangle(cornerRadius: circle ? size / 2 : size * share, style: circle ? .circular : .continuous)
            Image(n).resizable().scaledToFit().frame(width: size, height: size)
                .clipShape(r)
                // Claude Code's black logo has a faint edge (skin.css), which follows its corners.
                .overlay { if id == "native" { r.strokeBorder(.white.opacity(0.3), lineWidth: 1) } }
        } else {
            F7("ellipsis_circle", size: size).foregroundStyle(DP.text)
        }
    }
}

/// Edit mode's row (ChatListPage.vue .select-all-row), as tight as its width asks.
private struct SelectAllRow: View {
    @Environment(AppState.self) private var app
    let model: AgentListModel
    let newGroup: () -> Void
    @State private var width: CGFloat = 360

    var body: some View {
        let crowded = !model.filtered.isEmpty
        ViewThatFits(in: .horizontal) {
            HStack(spacing: gap) { if crowded { left }; Spacer(minLength: 0); right }
            // On the smallest phones what does not fit takes a second line.
            VStack(alignment: .leading, spacing: gap) { HStack(spacing: gap) { left }; HStack(spacing: gap) { right } }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 14)).foregroundStyle(DP.text2)
        .padding(.leading, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 16 } action: { width = $0 }
    }
    private var gap: CGFloat { !model.filtered.isEmpty && width <= 400 ? 3 : 6 }
    /// Wide enough for every name beside its icon.
    private var named: Bool { width > (model.filtered.isEmpty ? 240 : 520) }
    private var selectLabel: String {
        if width <= 312 { return "" }
        if width <= 400 { return L.t("全選", "") }
        return model.allChosen ? L.t("取消全選", "Select none") : L.t("全選", "Select all")
    }

    @ViewBuilder private var left: some View {
        Button { model.toggleAll() } label: {
            HStack(spacing: gap) {
                F7(model.allChosen ? "checkmark_circle_fill" : "circle", size: 17)
                    .foregroundStyle(model.allChosen ? DP.green : DP.text2)
                    .frame(width: 28).padding(.trailing, 4)
                if !selectLabel.isEmpty { Text(selectLabel).lineLimit(1).fixedSize() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(model.allChosen ? L.t("取消全選", "Select none") : L.t("全選", "Select all"))
        presenceChip(true)
        presenceChip(false)
    }
    @ViewBuilder private var right: some View {
        if model.search.isEmpty && model.shownSource != "recent" {
            RoundTonal(icon: "folder_badge_plus", label: L.t("新增群組", "New group"), named: named) { newGroup() }
        }
        if !model.filtered.isEmpty {
            RoundTonal(icon: model.chosenPinned ? "pin_fill" : "pin", label: model.chosenPinned ? L.t("取消釘選", "Unpin") : L.t("釘選", "Pin"), named: named) {
                Task { await model.togglePins(app) }
            }
            .disabled(model.chosen.isEmpty)
        }
        RoundTonal(icon: "checkmark", label: L.t("全部已讀", "Mark all read"), named: named) { Task { await model.markAllRead(app) } }
            .disabled(model.unreadTotal == 0)
    }

    private func presenceChip(_ online: Bool) -> some View {
        let on = model.chosenByPresence(online), tight = width <= 400, small = width <= 296
        return Button { model.chooseByPresence(online) } label: {
            HStack(spacing: small ? 4 : 5) {
                Circle().fill(online ? DP.green : Color(hex: 0x8E8E93)).frame(width: 7, height: 7)
                Text(online ? L.t("在線", "Online") : L.t("未上線", "Offline")).font(.system(size: small ? 12 : 13)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, small ? 5 : tight ? 7 : 10).padding(.vertical, 4)
            .background(Capsule().fill(on ? DP.green.opacity(0.18) : Color(hex: 0x787880, alpha: 0.16)))
            .overlay(Capsule().stroke(on ? DP.green : .clear, lineWidth: 1))
            .foregroundStyle(on ? DP.text : DP.text2)
        }
        .buttonStyle(.borderless)
        .padding(.leading, tight ? 0 : 4)
    }
}

/// A small round tonal button with an icon (f7 small round tonal), its name beside it where there is room.
struct RoundTonal: View {
    let icon: String
    let label: String
    var named = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                F7(icon, size: 17)
                if named { Text(label).font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize() }
            }
                .padding(.horizontal, named ? 12 : 0)
                .frame(minWidth: 32, minHeight: 30, maxHeight: 30)
                .nativeGlass(Capsule(), fallback: DP.text.opacity(0.12), interactive: true)
                .foregroundStyle(DP.text.opacity(enabled ? 1 : 0.35))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

/// A card that dims a little while pressed.
struct CardPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct ToastView: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 15)).foregroundStyle(DP.onAccent)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Capsule().fill(DP.accent.opacity(0.9)))
            .padding(.bottom, 24)
            .transition(.opacity)
    }
}

/// Tags that wrap onto new lines; one wider than the line takes the line and wraps inside.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    /// Lines end at the right edge.
    var trailing = false
    private func lines(_ w: CGFloat, _ subviews: Subviews) -> [(items: [(Int, CGSize)], width: CGFloat, height: CGFloat)] {
        var out: [(items: [(Int, CGSize)], width: CGFloat, height: CGFloat)] = []
        for (i, s) in subviews.enumerated() {
            var z = s.sizeThatFits(.unspecified)
            if z.width > w { z = s.sizeThatFits(ProposedViewSize(width: w, height: nil)) }
            if let l = out.last, l.width + spacing + z.width <= w + 0.01 {
                out[out.count - 1] = (l.items + [(i, z)], l.width + spacing + z.width, max(l.height, z.height))
            } else { out.append(([(i, z)], z.width, z.height)) }
        }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let l = lines(proposal.width ?? .infinity, subviews)
        return CGSize(width: min(l.map(\.width).max() ?? 0, proposal.width ?? .infinity), height: l.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, l.count - 1)))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for l in lines(b.width, subviews) {
            var x = trailing ? b.maxX - l.width : b.minX
            for (i, z) in l.items {
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(z))
                x += z.width + spacing
            }
            y += l.height + spacing
        }
    }
}

extension View {
    /// A List row with no background or separator and the PWA's side margins.
    func plainRow(leading: CGFloat = 20, trailing: CGFloat = 20, top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Avatars come as "/api/conversations/<id>/avatar?v=<n>", read with the session cookie.
struct AvatarView: View {
    /// How the PWA draws a picture in each place.
    enum Look: Equatable {
        /// In a tile (radius 38%, card fill, inset glass ring): a photo fills it; an icon (the
        /// default symbol, or a picture see-through at its corners) sits at this share of it.
        case tile(CGFloat = 0.82)
        /// No tile: a photo rounded by this much, an icon whole (bubbles, pickers).
        case bare(CGFloat)
        /// No tile: whatever it is, filling the square and rounded by this much.
        case cover(CGFloat)
    }
    @Environment(AppState.self) private var app
    let path: String?
    var size: CGFloat = 40
    var look: Look = .tile()
    @State private var image: UIImage?

    private var url: URL? { path.flatMap { $0.isEmpty ? nil : URL(string: $0, relativeTo: app.config.baseURL) } }
    private var shown: UIImage? { image ?? (url == nil ? UIImage(named: "AgentSymbol") : nil) }

    var body: some View {
        ZStack {
            if let i = shown {
                let icon = url == nil || ImageCache.isIcon(i)
                switch look {
                case .tile(let share):
                    if icon { tile; picture(i, fit: true).frame(width: size * share, height: size * share); ring }
                    else { picture(i, fit: false).frame(width: size, height: size).clipShape(shape(size * 0.38)) }
                case .bare(let r):
                    if icon { picture(i, fit: true).frame(width: size, height: size) }
                    else { picture(i, fit: false).frame(width: size, height: size).clipShape(shape(r)) }
                case .cover(let r):
                    picture(i, fit: false).frame(width: size, height: size).clipShape(shape(r))
                }
            } else if case .tile = look { tile; ring }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await ImageCache.load(url, app)
            // As the list without it: the symbol, when a picture cannot be read.
            if image == nil, !Task.isCancelled { image = UIImage(named: "AgentSymbol") }
        }
    }

    private func shape(_ r: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: r, style: .continuous) }
    private var tile: some View { shape(size * 0.38).fill(DP.card) }
    private var ring: some View { GlassRing(shape: shape(size * 0.38)) }
    @ViewBuilder private func picture(_ i: UIImage, fit: Bool) -> some View {
        if fit { Image(uiImage: i).resizable().scaledToFit() } else { Image(uiImage: i).resizable().scaledToFill() }
    }
}

/// An image fetched through the app's client (cookie, no Origin needed), cached in memory.
struct AuthImage<P: View>: View {
    @Environment(AppState.self) private var app
    let url: URL
    /// Asked for when the first gives no picture; then `failed`.
    var fallback: URL? = nil
    var failed: () -> Void = {}
    @ViewBuilder var placeholder: () -> P
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { placeholder() }
        }
        .task(id: url) {
            if let i = await ImageCache.load(url, app) { image = i; return }
            if !Task.isCancelled, let fallback, let i = await ImageCache.load(fallback, app) { image = i; return }
            if !Task.isCancelled { failed() }
        }
    }
}

enum ImageCache {
    nonisolated(unsafe) static let shared = NSCache<NSURL, UIImage>()
    nonisolated(unsafe) private static let icons = NSCache<UIImage, NSNumber>()

    @MainActor static func load(_ url: URL, _ app: AppState) async -> UIImage? {
        if let c = shared.object(forKey: url as NSURL) { return c }
        // Another computer's icon comes inside the answer itself (peerLink.js).
        if url.scheme == "data" {
            guard let comma = url.absoluteString.firstIndex(of: ","), url.absoluteString[..<comma].hasSuffix(";base64"),
                  let d = Data(base64Encoded: String(url.absoluteString[url.absoluteString.index(after: comma)...])), let i = UIImage(data: d) else { return nil }
            shared.setObject(i, forKey: url as NSURL)
            return i
        }
        var r = URLRequest(url: url)
        r.setValue(app.client.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (d, _) = try? await app.client.send(r, retries: 0), let i = await SVGPicture.image(d) else { return nil }
        shared.setObject(i, forKey: url as NSURL)
        return i
    }

    /// avatarShape.js: see-through at all four corners, so an icon rather than a photo.
    @MainActor static func isIcon(_ image: UIImage) -> Bool {
        if let n = icons.object(forKey: image) { return n.boolValue }
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        var icon = false
        if let cg = image.cgImage, let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            ctx.flush()
            icon = [(0, 0), (n - 1, 0), (0, n - 1), (n - 1, n - 1)].allSatisfy { px[($0.1 * n + $0.0) * 4 + 3] < 16 }
        }
        icons.setObject(NSNumber(value: icon), forKey: image)
        return icon
    }
}

/// A group's name edited in its place (agent-group-name-input): Enter or leaving it saves, Esc does not.
private struct GroupNameField: View {
    let name: String
    /// Nil: cancelled, or nothing written.
    let done: (String?) -> Void
    @State private var text = ""
    @State private var ended = false
    @FocusState private var on: Bool

    var body: some View {
        TextField("", text: $text)
            .foregroundStyle(DP.text).submitLabel(.done).focused($on)
            .padding(.vertical, 2)
            .overlay(alignment: .bottom) { Rectangle().fill(DP.accent).frame(height: 1) }
            .accessibilityLabel(L.t("群組名稱", "Group name"))
            .accessibilityIdentifier("group.nameField")
            .onAppear { text = name; on = true }
            .onChange(of: text) { _, t in if t.count > 40 { text = String(t.prefix(40)) } }
            .onSubmit { end(true) }
            .onKeyPress(.escape) { end(false); return .handled }
            .onChange(of: on) { was, now in if was && !now { end(true) } }
            // Done tapped, or the row scrolled away.
            .onDisappear { end(true) }
    }
    private func end(_ keep: Bool) {
        guard !ended else { return }
        ended = true
        let t = text.trimmingCharacters(in: .whitespaces)
        done(keep && !t.isEmpty ? t : nil)
    }
}

/// A row whose drop did not take shakes once (ChatListPage.vue drop-refused).
private struct DropShake: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        let k: CGFloat = on ? 6 : 0
        return content.keyframeAnimator(initialValue: CGFloat(0), trigger: on) { v, x in v.offset(x: x) } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(-k, duration: 0.08)
                LinearKeyframe(k, duration: 0.08)
                LinearKeyframe(-k, duration: 0.08)
                LinearKeyframe(k, duration: 0.08)
                LinearKeyframe(0, duration: 0.08)
            }
        }
    }
}

/// Which row's drag handle is under the finger (the List itself does not say): watched beside
/// the list's own gestures, never in their way.
private struct HandleWatch: UIViewRepresentable {
    let rows: () -> [ListRow]
    let held: (String?) -> Void
    func makeCoordinator() -> Hub { Hub(self) }
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: UIView, context: Context) {
        context.coordinator.parent = self
        DispatchQueue.main.async { context.coordinator.find(from: v) }
    }
    static func dismantleUIView(_ v: UIView, coordinator: Hub) { coordinator.stop() }

    final class Hub: NSObject, UIGestureRecognizerDelegate {
        var parent: HandleWatch
        private weak var list: UICollectionView?
        private var press: UIGestureRecognizer?
        init(_ p: HandleWatch) { parent = p }
        func find(from v: UIView) {
            guard list == nil, v.window != nil else { return }
            var up: UIView? = v
            while let u = up, list == nil { list = Self.inside(u); up = u.superview }
            guard let list else { return }
            let g = TouchWatch()
            g.began = { [weak self] t in self?.parent.held(self?.row(t.location(in: self?.list))) }
            g.over = { [weak self] cut in
                guard let self else { return }
                // The list takes the touch over when the row lifts: held until that drag ends.
                if cut { self.follow(0) } else { self.parent.held(nil) }
            }
            g.cancelsTouchesInView = false; g.delaysTouchesEnded = false
            g.delegate = self
            list.addGestureRecognizer(g)
            press = g
        }
        private func follow(_ n: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                if let list = self.list, list.hasActiveDrag || list.hasUncommittedUpdates || n < 3 { self.follow(n + 1) } else { self.parent.held(nil) }
            }
        }
        func stop() { if let press { list?.removeGestureRecognizer(press) }; press = nil; list = nil; parent.held(nil) }
        private static func inside(_ v: UIView) -> UICollectionView? {
            if let c = v as? UICollectionView { return c }
            for s in v.subviews { if let c = inside(s) { return c } }
            return nil
        }
        /// The row's place from the end: the rows are followed by the list's closing space only.
        private func row(_ p: CGPoint) -> String? {
            guard let list, p.x > list.bounds.width - 64, let i = list.indexPathForItem(at: p) else { return nil }
            let rows = parent.rows()
            let at = i.item - (list.numberOfItems(inSection: i.section) - 1 - rows.count)
            return rows.indices.contains(at) ? rows[at].id : nil
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    }
}

/// Only says when the finger comes down and goes up; it takes part in no gesture, and none stops it.
private final class TouchWatch: UIGestureRecognizer {
    var began: (UITouch) -> Void = { _ in }
    var over: (Bool) -> Void = { _ in }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { if let t = touches.first { began(t) } }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { over(false); state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { over(true); state = .failed }
    override func canBePrevented(by g: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ g: UIGestureRecognizer) -> Bool { false }
}
