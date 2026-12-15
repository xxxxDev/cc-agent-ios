import SwiftUI

/// One machine of the Terminal tab (server/hostRoutes.js view): this computer, one saved here,
/// or one from ~/.ssh/config, with the terminals open on it.
struct TerminalHostItem: Codable, Hashable, Identifiable, Sendable {
    let id: String
    @Lenient var kind: String?
    @Lenient var name: String?
    @Lenient var host: String?
    @Lenient var user: String?
    @Lenient var port: Int?
    @Lenient var identityFile: String?
    @Lenient var from: String?
    @Lenient var tabs: [ShellTab]?
    var title: String { name ?? id }
    var isLocal: Bool { kind == "local" }
    var busy: Bool { (tabs ?? []).contains { $0.busy == true } }
    /// The row's short line (TerminalHostsPage.vue subtitle).
    var subtitle: String {
        if isLocal { return (user ?? "") + " · " + L.t("本機", "Local") }
        let who = (user.map { $0.isEmpty ? "" : $0 + "@" } ?? "") + ((host ?? "").isEmpty ? title : host!) + (port.map { $0 != 22 ? ":\($0)" : "" } ?? "")
        return who + ((identityFile ?? "").isEmpty ? "" : " · " + L.t("指定金鑰", "own key"))
    }
    /// The overview's address (HostPanel.vue).
    var address: String {
        if isLocal { return L.t("CC Agent 所在的電腦，不用登入", "The computer CC Agent runs on, no sign-in") }
        return (user.map { $0.isEmpty ? "" : $0 + "@" } ?? "") + ((host ?? "").isEmpty ? title : host!) + (port.map { $0 != 22 ? ":\($0)" : "" } ?? "")
    }
}

struct HostLayout: Codable, Hashable, Sendable {
    struct Group: Codable, Hashable, Sendable { var id: String?; var name: String; var hosts: [String] }
    var order: [String] = []
    var groups: [Group] = []
    var body: [String: Any] {
        ["order": order, "groups": groups.map { g -> [String: Any] in var d: [String: Any] = ["name": g.name, "hosts": g.hosts]; if let id = g.id { d["id"] = id }; return d }]
    }
}

struct HostsReply: Decodable {
    @Lenient var hosts: [TerminalHostItem]?
    @Lenient var layout: HostLayout?
    @Lenient var hidden: Int?
}

struct HostRoute: Hashable { let id: String; var mode: String }

/// hostText.js hostMessage, for the machines' own messages too.
func hostMessage(_ m: String) -> String {
    if let en = hostEnglish[m] { return L.t(m, en) }
    if let i = m.firstIndex(of: "："), let en = hostEnglish[String(m[...i])] { return L.t(String(m[...i]), en) + m[m.index(after: i)...] }
    return SftpText.host(m)
}
/// server/hostTerminal.js's messages, in agent-i18n.js's English.
private let hostEnglish: [String: String] = [
    "找不到這台主機": "Machine not found",
    "找不到這個終端機": "This terminal is gone",
    "名稱要 1 到 60 個字": "The name must be 1 to 60 characters",
    "主機位址不正確": "The address is not valid",
    "使用者名稱不正確": "The user name is not valid",
    "連接埠要是 1 到 65535": "The port must be 1 to 65535",
    "金鑰檔要寫完整路徑": "Give the key file's full path",
    "主機太多了": "Too many machines",
    "清單不正確": "The list is not valid",
    "清單太長": "The list is too long",
    "分類太多了": "Too many categories",
    "分類名稱要 1 到 40 個字": "A category name must be 1 to 40 characters",
    "終端機分頁已在管理頁關閉": "Terminal tabs are switched off on the Admin page",
    "Windows 不支援終端機頁": "The Terminal tab is not available on Windows",
    "Windows 不支援終端機分頁": "Terminal tabs are not available on Windows",
    "缺少路徑": "A path is missing",
    "路徑不正確": "The path is not valid",
    "名稱不正確": "The name is not valid",
]

/// The Terminal tab (TerminalHostsPage.vue): Edit, the large title and +, the search, then this
/// computer and the machines, in categories of the admin's own; each a card with its light, its
/// open terminals and the two ways in, swiped to edit or delete. Edit orders them and the
/// categories; a machine opens over the list (TerminalHostPage.vue).
struct TerminalHostsView: View {
    @Environment(AppState.self) private var app
    @State private var hosts: [TerminalHostItem] = []
    @State private var layout = HostLayout()
    @State private var hidden = 0
    @State private var status: [String: String] = [:]
    @State private var loaded = false
    @State private var error: String?
    @State private var query = ""
    @State private var editMode = false
    @State private var savingLayout = false
    @State private var openSwipe: String?
    @State private var folded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "cc-agent.hosts.folded") ?? [])
    @State private var form: HostFormTarget?
    @State private var confirm: ConfirmRequest?
    @State private var prompt: PromptRequest?
    @State private var path = NavigationPath()

    private enum Row: Identifiable, Hashable {
        case host(TerminalHostItem, group: String?, last: Bool)
        case group(id: String, name: String, count: Int, collapsed: Bool, members: [TerminalHostItem])
        case slot(group: String)
        var id: String {
            switch self {
            case .host(let h, _, _): return "host:" + h.id
            case .group(let id, _, _, _, _): return "group:" + id
            case .slot(let g): return "slot:" + g
            }
        }
    }

    private func match(_ h: TerminalHostItem) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || [h.name, h.host, h.user].contains { ($0 ?? "").lowercased().contains(q) }
    }

    /// The rows as shown: machines outside any category first, in the account's order, then each
    /// category with its machines; an empty one shows a place to drop onto while editing.
    private var rows: [Row] {
        let byId = Dictionary(hosts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let inGroup = Set(layout.groups.flatMap(\.hosts))
        let rank = Dictionary(layout.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let free = hosts.enumerated().filter { !inGroup.contains($0.element.id) }
            .sorted { (rank[$0.element.id] ?? 1_000_000 + $0.offset) < (rank[$1.element.id] ?? 1_000_000 + $1.offset) }.map(\.element)
        var out: [Row] = free.filter(match).map { .host($0, group: nil, last: false) }
        for (gi, g) in layout.groups.enumerated() {
            let gid = g.id ?? "g\(gi)"
            let members = g.hosts.compactMap { byId[$0] }.filter(match)
            if !query.isEmpty && members.isEmpty { continue }
            let collapsed = !editMode && query.isEmpty && folded.contains(gid)
            out.append(.group(id: gid, name: g.name, count: members.count, collapsed: collapsed, members: members))
            if collapsed { continue }
            for (i, h) in members.enumerated() { out.append(.host(h, group: gid, last: i == members.count - 1)) }
            if members.isEmpty && editMode { out.append(.slot(group: gid)) }
        }
        return out
    }

    /// The machine open beside the list on a wide window (TerminalHostPage.vue in the right column).
    @State private var detail: HostRoute?
    private struct Pages: Equatable { var path: NavigationPath; var detail: HostRoute? }

    var body: some View {
        ListDetail(showDetail: app.listDetailActive && detail != nil) {
            listStack
        } detail: {
            if let d = detail {
                NavigationStack { TerminalHostPage(route: d).environment(\.closeDetail) { detail = nil } }
                    .id(d).tint(DP.accent)
            }
        }
        .onChange(of: app.listDetailActive) { _, on in if !on, let d = detail { detail = nil; path.append(d) } }
        .keepsPages("terminal", Binding { Pages(path: path, detail: detail) } set: { _ in }, empty: path.isEmpty && detail == nil) {
            path = $0.path
            if let d = $0.detail { if app.listDetailActive { detail = d } else { path.append(d) } }
        }
    }

    @State private var stuck = StuckRow()
    private var pinsSearch: Bool { app.windowWidth < 768 || (app.listDetailActive && detail != nil) }

    private var listStack: some View {
        NavigationStack(path: $path) {
            List {
                SearchPinned(on: pinsSearch, shown: loaded && !hosts.isEmpty, top: 28, bottom: 30) { searchRow } rows: {  // measured beside the home-screen PWA
                if editMode { editButtons.sticksUnderSearch(stuck).plainRow(leading: 30, trailing: 30, top: 0, bottom: 6) }
                if !loaded && error == nil { ProgressView().frame(maxWidth: .infinity).plainRow(top: 20) }
                else if let error { Text(error).font(.system(size: 17)).foregroundStyle(DP.red).plainRow(leading: 32, trailing: 32, top: 30) }
                ForEach(rows) { r in rowView(r) }
                    .onMove(perform: canSort ? { from, to in move(from: from, to: to) } : nil)
                if loaded && !query.isEmpty && rows.isEmpty {
                    Text(L.t("沒有符合的主機", "No matching machines")).font(.system(size: 13)).foregroundStyle(DP.grey).plainRow(leading: 32, trailing: 32, top: 8)
                }
                Color.clear.frame(height: 20).plainRow()
                }
            }
            .listStyle(.plain)
            .stuckRow(stuck, on: editMode && pinsSearch && loaded && !hosts.isEmpty, leading: 30, trailing: 30) { editButtons }
            .scrollContentBackground(.hidden)
            .scrollsToTop("terminal")
            .desktopColumn()
            .background(DP.page.ignoresSafeArea())
            // The List's own edit controls stay off: a row is dragged by a long press, and the
            // card draws its own ≡ after its buttons as the PWA's does.
            .environment(\.editMode, .constant(.inactive))
            .largeTitle(L.t("終端機", "Terminal"))
            .pinnedSearchBar(pinsSearch)
            .toolbar {
                if hosts.count > 1 || editMode || hidden > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(editMode ? "Done" : "Edit") { withAnimation { editMode.toggle(); openSwipe = nil; if editMode { query = "" } } }
                            .accessibilityLabel(L.t("編輯主機清單", "Edit the machine list"))
                            .accessibilityIdentifier("hosts.edit")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { form = HostFormTarget(host: nil) } label: { F7("plus") }.buttonStyle(NavFaceStyle())
                        .accessibilityLabel(L.t("新增主機", "Add machine"))
                        .accessibilityIdentifier("hosts.new")
                }.ownFace()
            }
            .navigationDestination(for: HostRoute.self) { r in TerminalHostPage(route: r) }
            .refreshable { await load() }
            .task { await load() }
            .task { await keepCurrent() }
            .pushSheet(item: $form) { t in HostFormSheet(host: t.host) { made in
                await load()
                // A machine from ~/.ssh/config gets CC Agent's own id when changed: what is open follows it.
                if let old = t.host?.id, old.hasPrefix("c-"), detail?.id == old, let id = made { detail = HostRoute(id: id, mode: "") }
            } }
            .confirmDialog($confirm)
            .promptDialog($prompt)
        }
        .onChange(of: app.retap) { _, t in if t?.tab == "terminal" { if detail != nil { detail = nil } else if !path.isEmpty { path.removeLast() } else { app.toTop = t } } }
        .tint(DP.accent)
    }

    // MARK: rows

    private var searchRow: some View {
        HStack(spacing: 9) {
            F7("search", size: 22).foregroundStyle(DP.text)
            TextField("", text: $query, prompt: Text(L.t("搜尋主機", "Search machines")).foregroundColor(DP.text2))
                .font(.system(size: DP.searchSize)).foregroundStyle(DP.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("hosts.search")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DP.text3) }
                    .buttonStyle(.borderless).accessibilityLabel(L.t("清除", "Clear"))
            }
        }
        .padding(.leading, 11).padding(.trailing, 12)
        .frame(height: 44)
        .nativeGlass(Capsule(), fallback: DP.searchFill, interactive: true)
    }

    /// .hosts-edit-row: small round tonal buttons at the right.
    private var editButtons: some View {
        HStack(spacing: 6) {
            Spacer()
            if hidden > 0 {
                tonal("eye", SftpText.fmt("找回刪掉的 {n} 台", "Bring back {n} deleted", ["n": "\(hidden)"])) { Task { await restoreHidden() } }
            }
            tonal("folder_badge_plus", L.t("新增分類", "New category")) { addGroup() }
                .disabled(!query.isEmpty)
        }
    }

    private func tonal(_ icon: String, _ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) { F7(icon, size: 17); Text(text).font(.system(size: 14, weight: .semibold)) }
                .foregroundStyle(DP.text)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Capsule().fill(DP.text.opacity(0.12)))
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private func rowView(_ r: Row) -> some View {
        switch r {
        case .group(let id, let name, let count, let collapsed, let members):
            if editMode {
                groupTitle(id: id, name: name, count: count, collapsed: collapsed, members: members)
                    .boxRow(top: true, bottom: count == 0 && query.isEmpty ? false : count == 0, insets: EdgeInsets(top: 32, leading: 36, bottom: 8, trailing: 36))
                    .moveDisabled(!canSort)
            } else {
                groupTitle(id: id, name: name, count: count, collapsed: collapsed, members: members)
                    .plainRow(leading: 36, trailing: 36, top: 22, bottom: 4)
                    .moveDisabled(true)
            }
        case .slot:
            Text(L.t("把主機拖到這裡", "Drag machines here")).font(.system(size: 14)).foregroundStyle(DP.text2)
                .frame(maxWidth: .infinity, minHeight: 64)
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DP.text.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .boxRow(top: false, bottom: true, insets: EdgeInsets(top: 5, leading: 30, bottom: 15, trailing: 30))
                .moveDisabled(true)
        case .host(let h, let group, let last):
            if editMode && group != nil {
                hostRow(h)
                    .boxRow(top: false, bottom: last, insets: EdgeInsets(top: 5, leading: 30, bottom: last ? 15 : 5, trailing: 30))
                    .moveDisabled(!canSort)
            } else {
                hostRow(h)
                    .plainRow(leading: editMode ? 30 : 20, trailing: editMode ? 30 : 20, top: 5, bottom: 5)
                    .moveDisabled(!canSort)
            }
        }
    }

    private func groupTitle(id: String, name: String, count: Int, collapsed: Bool, members: [TerminalHostItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if editMode {
                    Text(name).lineLimit(1)
                        .onTapGesture { prompt = PromptRequest(title: L.t("分類名稱", "Category name"), value: name) { v in rename(id, v) } }
                        .accessibilityAddTraits(.isButton)
                    Spacer()
                    Button { deleteGroup(id) } label: { F7("minus_circle_fill", size: 22).foregroundStyle(DP.red) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L.t("刪除分類", "Delete category") + " " + name)
                } else {
                    Button { toggleFold(id) } label: {
                        HStack(spacing: 8) {
                            Text(name).lineLimit(1)
                            if collapsed { Text("\(count)").font(.system(size: 13, weight: .semibold)).foregroundStyle(DP.text2) }
                            Spacer()
                            F7("chevron_down", size: 14).foregroundStyle(DP.text2).rotationEffect(.degrees(collapsed ? -90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityValue(collapsed ? L.t("已收合", "folded") : L.t("已展開", "open"))
                }
            }
            .font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .frame(minHeight: 28)
            if collapsed {
                FlowTags(items: members) { m in
                    Button { open(m, "") } label: {
                        HStack(spacing: 5) {
                            if m.busy { ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10) }
                            else { Circle().fill(status[m.id] == "online" || m.isLocal ? DP.green : DP.grey).frame(width: 7, height: 7) }
                            Text(m.title).lineLimit(1)
                        }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(DP.text2)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Capsule().fill(DP.text2.opacity(0.12)))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    /// A right click's menu on a computer (TerminalHostsPage.vue menuItems).
    private func menu(_ h: TerminalHostItem, _ at: CGPoint) {
        guard !editMode else { return }
        openSwipe = nil
        let ssh = GlassMenuItem(icon: "terminal", label: h.isLocal ? L.t("開啟終端機", "Open the terminal") : L.t("SSH 連線", "Connect with SSH")) { open(h, "ssh") }
        let sftp = GlassMenuItem(icon: "folder", label: h.isLocal ? L.t("瀏覽檔案", "Browse files") : L.t("SFTP 檔案", "SFTP files")) { open(h, "sftp") }
        app.glassMenu = GlassMenuState(at: at, items: h.isLocal ? [ssh, sftp] : [ssh, sftp,
            GlassMenuItem(icon: "pencil", label: L.t("編輯", "Edit")) { form = HostFormTarget(host: h) },
            h.from != nil ? GlassMenuItem(icon: "arrow.uturn.left", label: L.t("還原成 ~/.ssh/config 的設定", "Reset to the ~/.ssh/config settings")) { remove(h) }
                : GlassMenuItem(icon: "trash", label: L.t("刪除", "Delete"), danger: true) { remove(h) }])
    }

    @ViewBuilder private func hostRow(_ h: TerminalHostItem) -> some View {
        hostCard(h).gesture(RightClickAt { menu(h, $0) })
    }
    @ViewBuilder private func hostCard(_ h: TerminalHostItem) -> some View {
        let card = HostCard(host: h, status: status[h.id], editMode: editMode,
                            edit: { form = HostFormTarget(host: h) }, remove: { remove(h) },
                            ssh: { open(h, "ssh") }, sftp: { open(h, "sftp") })
            .overlay {
                if app.listDetailActive && detail?.id == h.id {
                    RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.selected).allowsHitTesting(false)
                }
            }
        if editMode || h.isLocal {
            if editMode { card } else {
                Button { open(h, "") } label: { card }.buttonStyle(CardPress())
                    .accessibilityIdentifier("host.row." + h.id)
            }
        } else {
            SwipeRow(id: h.id, open: $openSwipe, buttons: [
                SwipeButton(icon: "pencil", color: Color(hex: 0x8E8E93), label: L.t("編輯", "Edit") + " " + h.title) { form = HostFormTarget(host: h) },
                h.from != nil
                    ? SwipeButton(icon: "arrow_uturn_left", color: Color(hex: 0x8E8E93), label: L.t("還原", "Reset") + " " + h.title) { remove(h) }
                    : SwipeButton(icon: "trash_fill", color: DP.red, label: L.t("刪除", "Delete") + " " + h.title) { remove(h) },
            ]) {
                Button {
                    if openSwipe != nil { withAnimation(.snappy) { openSwipe = nil } } else { open(h, "") }
                } label: { card }
                .buttonStyle(CardPress())
                .accessibilityIdentifier("host.row." + h.id)
            }
        }
    }

    // MARK: actions

    private func open(_ h: TerminalHostItem, _ mode: String) {
        if app.listDetailActive { detail = HostRoute(id: h.id, mode: mode); return }
        path = NavigationPath()
        path.append(HostRoute(id: h.id, mode: mode))
    }

    private func toggleFold(_ id: String) {
        if folded.contains(id) { folded.remove(id) } else { folded.insert(id) }
        UserDefaults.standard.set(Array(folded), forKey: "cc-agent.hosts.folded")
    }

    private func load() async {
        do {
            let r: HostsReply = try await app.client.get("hosts")
            hosts = r.hosts ?? []; layout = r.layout ?? HostLayout(); hidden = r.hidden ?? 0; error = nil; loaded = true
        } catch let e as APIError where e.isSignedOut { app.sessionEnded(); return }
        catch { self.error = hostMessage(errorText(error)); return }
        await look()
    }

    /// Which machines this computer is connected to now (green), read here only.
    private func look() async {
        if let r = try? await app.client.get("hosts/status", as: JSONValue.self), case .object(let o)? = r["status"] {
            status = o.compactMapValues(\.string)
        }
    }

    /// Kept current every 8 s while the list is in front and not being edited.
    private func keepCurrent() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(8))
            guard path.isEmpty, !editMode, loaded else { continue }
            if let r: HostsReply = try? await app.client.get("hosts") { hosts = r.hosts ?? []; layout = r.layout ?? HostLayout(); hidden = r.hidden ?? 0 }
            await look()
        }
    }

    private func saveLayout(_ next: HostLayout) async {
        let before = layout
        layout = next
        savingLayout = true
        defer { savingLayout = false }
        do { layout = try await app.client.call("PUT", "hosts-layout", json: JSONBody(next.body)) }
        catch { layout = before; confirm = ConfirmRequest(title: L.t("終端機", "Terminal"), text: hostMessage(errorText(error))) }
    }

    /// All of it on screen (TerminalHostsPage.vue sortable): a search shows a part only, and what
    /// it leaves out would lose its category and place.
    private var canSort: Bool { editMode && query.isEmpty && !savingLayout }

    /// A machine dropped somewhere: read from the top, before the first category it is outside
    /// any, after one it is in that one.
    private func move(from: IndexSet, to: Int) {
        guard canSort, let f = from.first, rows.indices.contains(f) else { return }
        // A category goes with its machines, to before the next category under where it was dropped.
        if case .group(let id, _, _, _, _) = rows[f] {
            var next = layout
            func gid(_ i: Int) -> String { layout.groups[i].id ?? "g\(i)" }
            let ids = layout.groups.indices.map(gid)
            guard let at = ids.firstIndex(of: id) else { return }
            let below = rows[min(to, rows.count)...].compactMap { r -> String? in if case .group(let g, _, _, _, _) = r { return g }; return nil }
            let target = below.first.flatMap { ids.firstIndex(of: $0) } ?? ids.count
            next.groups.move(fromOffsets: IndexSet(integer: at), toOffset: target)
            if next.groups.map(\.hosts) != layout.groups.map(\.hosts) || next.groups.map(\.name) != layout.groups.map(\.name) { Task { await saveLayout(next) } }
            return
        }
        var list = rows
        list.move(fromOffsets: from, toOffset: to)
        var order: [String] = []
        var groups = layout.groups.enumerated().map { HostLayout.Group(id: $1.id ?? "g\($0)", name: $1.name, hosts: []) }
        var current: Int?
        for r in list {
            switch r {
            case .group(let id, _, _, _, _): current = groups.firstIndex { $0.id == id }
            case .host(let h, _, _): if let c = current { groups[c].hosts.append(h.id) } else { order.append(h.id) }
            case .slot: break
            }
        }
        Task { await saveLayout(HostLayout(order: order, groups: groups)) }
    }

    private func addGroup() {
        prompt = PromptRequest(title: L.t("新增分類", "New category"), text: L.t("分類名稱", "Category name")) { v in
            let name = String(v.trimmingCharacters(in: .whitespaces).prefix(40))
            guard !name.isEmpty else { return }
            let order = layout.order.isEmpty ? rows.compactMap { if case .host(let h, nil, _) = $0 { return h.id } else { return nil } } : layout.order
            Task { await saveLayout(HostLayout(order: order, groups: [HostLayout.Group(id: nil, name: name, hosts: [])] + layout.groups)) }
        }
    }

    private func rename(_ id: String, _ value: String) {
        let name = String(value.trimmingCharacters(in: .whitespaces).prefix(40))
        guard !name.isEmpty, layout.groups.enumerated().first(where: { ($1.id ?? "g\($0)") == id })?.element.name != name else { return }
        var next = layout
        next.groups = next.groups.enumerated().map { i, g in (g.id ?? "g\(i)") == id ? HostLayout.Group(id: g.id, name: name, hosts: g.hosts) : g }
        Task { await saveLayout(next) }
    }

    private func deleteGroup(_ id: String) {
        guard let i = layout.groups.enumerated().first(where: { ($0.element.id ?? "g\($0.offset)") == id })?.offset else { return }
        let g = layout.groups[i]
        let go = { Task { await saveLayout(HostLayout(order: layout.order + g.hosts, groups: layout.groups.enumerated().filter { $0.offset != i }.map(\.element))) } }
        if g.hosts.isEmpty { _ = go(); return }
        confirm = ConfirmRequest(title: L.t("刪除分類", "Delete category"), text: SftpText.fmt("刪除分類「{name}」？裡面的主機會移回清單，不會刪掉。", "Delete the category \u{201C}{name}\u{201D}? Its machines go back to the list; none is deleted.", ["name": g.name]), action: L.t("好", "OK")) { _ = go() }
    }

    private func restoreHidden() async {
        do { _ = try await app.client.call("DELETE", "hosts-layout/hidden") }
        catch { confirm = ConfirmRequest(title: L.t("終端機", "Terminal"), text: hostMessage(errorText(error))); return }
        await load()
    }

    private func remove(_ h: TerminalHostItem) {
        let text = h.kind == "config"
            ? SftpText.fmt("從清單刪掉「{name}」？~/.ssh/config 不會被改，之後可以在 Edit 找回。開著的終端機也會關掉。", "Take \u{201C}{name}\u{201D} off the list? ~/.ssh/config is not changed, and Edit brings it back. Its open terminals close.", ["name": h.title])
            : h.from != nil
                ? SftpText.fmt("「{name}」回到 ~/.ssh/config 的設定？開著的終端機也會關掉。", "Put \u{201C}{name}\u{201D} back to its ~/.ssh/config settings? Its open terminals close.", ["name": h.title])
                : SftpText.fmt("刪除「{name}」？開著的終端機也會關掉。", "Delete \u{201C}{name}\u{201D}? Its open terminals close.", ["name": h.title])
        confirm = ConfirmRequest(title: h.from != nil ? L.t("還原", "Reset") : L.t("刪除主機", "Delete machine"), text: text, action: L.t("好", "OK")) {
            Task {
                do { _ = try await app.client.call("DELETE", "hosts/\(h.id.urlPath)") }
                catch { confirm = ConfirmRequest(title: L.t("終端機", "Terminal"), text: hostMessage(errorText(error))); return }
                openSwipe = nil
                await load()
                // Open beside the list: gone when the machine is.
                if let d = detail, !hosts.contains(where: { $0.id == d.id }) { detail = nil }
            }
        }
    }
}

/// A machine's card: its round-cornered icon with the light, the name with its open terminals,
/// the short address, and two round buttons (terminal, files); editing, edit and delete.
struct HostCard: View {
    let host: TerminalHostItem
    let status: String?
    var editMode = false
    var edit: () -> Void = {}
    var remove: () -> Void = {}
    var ssh: () -> Void = {}
    var sftp: () -> Void = {}

    var body: some View {
        HStack(spacing: 16) {
            avatar
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(host.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
                    if let n = host.tabs?.count, n > 0 {
                        HStack(spacing: 3) {
                            if host.busy { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11) }
                            else { F7("terminal", size: 13) }
                            Text("\(n)")
                        }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(DP.text2)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(SftpText.fmt("{n} 個終端機開著", "{n} terminals open", ["n": "\(n)"]))
                    }
                }
                Text(host.subtitle).font(.system(size: 15)).foregroundStyle(DP.rowText).lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if editMode {
                if !host.isLocal {
                    HStack(spacing: 2) {
                        Button(action: edit) { F7("pencil_circle_fill", size: 22).foregroundStyle(DP.text).frame(width: 34, height: 34) }
                            .buttonStyle(.borderless).accessibilityLabel(L.t("編輯", "Edit") + " " + host.title)
                        Button(action: remove) { F7(host.from != nil ? "arrow_uturn_left_circle_fill" : "minus_circle_fill", size: 22).foregroundStyle(DP.red).frame(width: 34, height: 34) }
                            .buttonStyle(.borderless).accessibilityLabel((host.from != nil ? L.t("還原", "Reset") : L.t("刪除", "Delete")) + " " + host.title)
                    }
                }
                F7("line_horizontal_3", size: 22).foregroundStyle(DP.text2).frame(width: 34, height: 34)
                    .accessibilityLabel(L.t("按住拖曳排序", "Hold and drag to reorder"))
            } else {
                HStack(spacing: 8) {
                    action(label: host.isLocal ? L.t("終端機", "Terminal") : "SSH", run: ssh) { F7("terminal", size: 19) }
                        .accessibilityIdentifier("host.ssh." + host.id)
                    action(label: host.isLocal ? L.t("檔案", "Files") : "SFTP", run: sftp) { F7("folder", size: 19) }
                        .accessibilityIdentifier("host.sftp." + host.id)
                }
            }
        }
        .padding(.leading, 16).padding(.trailing, editMode ? 8 : 14).padding(.vertical, 10)
        .frame(minHeight: 65)  // measured beside the home-screen PWA
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.card))
        .contentShape(RoundedRectangle(cornerRadius: DP.radiusCard))
    }

    /// .host-avatar: 45 pt, 38 % rounded, the card's fill with its glass edge; the light 14 pt
    /// at the corner with the page's colour round it (none when not known).
    private var avatar: some View {
        F7(host.isLocal ? "device_laptop" : "desktopcomputer", size: 24).foregroundStyle(DP.text)
            .frame(width: 45, height: 45)
            .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(DP.card))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(DP.ringSoft, lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                if let status, status == "online" || status == "offline" {
                    Circle().fill(status == "online" ? DP.green : DP.grey).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(DP.page, lineWidth: 3))
                        .offset(x: 3, y: 3)
                        .accessibilityLabel(status == "online" ? L.t("已連線", "Connected") : L.t("未連線", "Not connected"))
                }
            }
    }

    /// .host-action: a 38 pt grey circle, the icon 19 pt.
    private func action<I: View>(label: String, run: @escaping () -> Void, @ViewBuilder icon: () -> I) -> some View {
        Button(action: run) {
            icon().foregroundStyle(DP.text)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.gray.opacity(0.22)))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

/// Folded category tags, wrapped as the PWA's flex-wrap row.
struct FlowTags<Item: Identifiable, V: View>: View {
    let items: [Item]
    @ViewBuilder let tag: (Item) -> V
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items) { tag($0) } }
    }
}

struct HostFormTarget: Identifiable { let id = UUID(); let host: TerminalHostItem? }

/// Adding or changing a machine (the page's popup): ✕, the title and a tick; name, address,
/// user, port and key file, each its own card, and what CC Agent keeps and does not.
struct HostFormSheet: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    let host: TerminalHostItem?
    var saved: (String?) async -> Void

    @State private var name = ""
    @State private var address = ""
    @State private var user = ""
    @State private var port = ""
    @State private var identityFile = ""
    @State private var saving = false
    @State private var error: String?
    /// The fields as they opened; closing with changes asks first.
    @State private var opened: [String]?
    @State private var askClose = false
    private var fields: [String] { [name, address, user, port, identityFile] }
    private var dirty: Bool { opened.map { $0 != fields } ?? false }

    private var from: String? { host?.kind == "config" ? host?.name : host?.from }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    field(L.t("名稱", "Name"), L.t("例如 公司伺服器", "e.g. Office server"), $name, id: "name")
                    field(L.t("主機位址", "Address"), "example.com / 192.168.1.20", $address, id: "host", plain: true)
                    field(L.t("使用者", "User"), "ubuntu", $user, id: "user", plain: true)
                    field(L.t("連接埠", "Port"), "22", $port, id: "port", keyboard: .numberPad)
                    field(L.t("金鑰檔（可不填）", "Key file (optional)"), "~/.ssh/id_ed25519", $identityFile, id: "key", plain: true)
                    if let from {
                        note(SftpText.fmt("這台來自 ~/.ssh/config（{alias}）。改過的設定存在這頁，~/.ssh/config 不會被改；之後刪掉這頁的設定就回到原本的。", "This machine comes from ~/.ssh/config ({alias}). Changes are kept here and ~/.ssh/config is not changed; deleting them here goes back to the original.", ["alias": from]))
                    }
                    note(L.t("CC Agent 不存密碼也不存金鑰：用這台電腦現有的 ssh 金鑰；要密碼的主機，在 SSH 分頁自己輸入。第一次連一台新主機時，終端機會問要不要信任它的指紋。", "CC Agent keeps no password or key: it uses this computer's own ssh keys, and for a machine that asks for a password you type it in its SSH tab. The first time you connect to a new machine, the terminal asks whether to trust its fingerprint."))
                    if let error { Text(error).font(.system(size: 15)).foregroundStyle(DP.red).padding(.horizontal, 20).padding(.top, 6) }
                }
                .padding(.top, 8).padding(.bottom, 30)
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(host == nil ? L.t("新增主機", "Add machine") : L.t("編輯主機", "Edit machine"))
            .navigationBarTitleDisplayMode(.inline)
            .softTopEdge()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { if dirty { askClose = true } else { dismiss() } } label: { F7("xmark") }.buttonStyle(NavFaceStyle()).accessibilityLabel(L.t("關閉", "Close"))
                }.ownFace()
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await save() } } label: { F7("checkmark_alt") }
                        .buttonStyle(NavFaceStyle())
                        .disabled(saving || address.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel(host == nil ? L.t("新增", "Add") : L.t("保存", "Save"))
                        .accessibilityIdentifier("hostForm.save")
                }.ownFace()
            }
            .discardGuard(dirty, ask: $askClose) { dismiss() }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
        .onAppear {
            name = host?.name ?? ""; address = host?.host ?? ""; user = host?.user ?? ""
            port = host?.port.map { $0 != 22 ? String($0) : "" } ?? ""; identityFile = host?.identityFile ?? ""
            opened = [name, address, user, port, identityFile]
        }
    }

    /// f7-list-input in its own card: the label small above, the field under it.
    // F7 list inputs, each on its own card 20 in and 10 apart, 64 high (measured beside the
    // home-screen PWA).
    private func field(_ label: String, _ placeholder: String, _ value: Binding<String>, id: String, plain: Bool = false, keyboard: UIKeyboardType = .default) -> some View {
        ListInput(label: label) {
            TextField("", text: value, prompt: inputPrompt(placeholder))
                .keyboardType(keyboard)
                .numberArrows(value, Int.min...Int.max, shown: keyboard == .numberPad)
                .textInputAutocapitalization(plain ? .never : .sentences)
                .autocorrectionDisabled(plain)
                .accessibilityLabel(label)
                .accessibilityIdentifier("hostForm." + id)
        }
        .dpCard(DP.radiusCard)
        .padding(.horizontal, 20)
    }

    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 13)).foregroundStyle(DP.grey).lineSpacing(2)
            .padding(.horizontal, 20).padding(.top, 27)
    }

    private func save() async {
        guard !saving else { return }
        saving = true; error = nil
        defer { saving = false }
        let body: JSONBody = ["name": name, "host": address, "user": user, "port": Int(port) ?? 22, "identityFile": identityFile]
        do {
            let made = try await app.client.call(host == nil ? "POST" : "PUT", host.map { "hosts/\($0.id.urlPath)" } ?? "hosts", json: body)
            await saved(made["id"]?.string)
            dismiss()
        } catch { self.error = hostMessage(errorText(error)) }
    }
}

/// Editing, a category is drawn as the PWA draws it (.host-group-block, .in-group): a faint
/// box with a dashed edge round its title and its machines, made of one piece per row.
struct GroupBoxSegment: Shape {
    var top: Bool
    var bottom: Bool
    var radius: CGFloat = 20
    func path(in r: CGRect) -> Path {
        var p = Path()
        let tr = top ? radius : 0, br = bottom ? radius : 0
        p.move(to: CGPoint(x: r.minX, y: top ? r.minY + tr : r.minY))
        if top {
            p.addArc(center: CGPoint(x: r.minX + tr, y: r.minY + tr), radius: tr, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
            p.addArc(center: CGPoint(x: r.maxX - tr, y: r.minY + tr), radius: tr, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        } else {
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        if bottom {
            p.addArc(center: CGPoint(x: r.maxX - br, y: r.maxY - br), radius: br, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            p.addLine(to: CGPoint(x: r.minX + br, y: r.maxY))
            p.addArc(center: CGPoint(x: r.minX + br, y: r.maxY - br), radius: br, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
        }
        p.addLine(to: CGPoint(x: r.minX, y: top ? r.minY + tr : r.minY))
        return p
    }
}

extension View {
    /// A List row inside an edited category's box: the box 20 pt from the screen's sides, the row in
    /// it; short: how far the list itself ends before the screen.
    func boxRow(top: Bool, bottom: Bool, insets: EdgeInsets, short: CGFloat = 0, above: CGFloat = 22, below: CGFloat = 5) -> some View {
        listRowInsets(insets)
            .listRowSeparator(.hidden)
            .listRowBackground(
                ZStack {
                    UnevenRoundedRectangle(topLeadingRadius: top ? 20 : 0, bottomLeadingRadius: bottom ? 20 : 0, bottomTrailingRadius: bottom ? 20 : 0, topTrailingRadius: top ? 20 : 0, style: .circular)
                        .fill(DP.text.opacity(0.04))
                    GroupBoxSegment(top: top, bottom: bottom)
                        .stroke(DP.text.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .padding(.leading, 20).padding(.trailing, 20 - short)
                .padding(.top, top ? above : 0)
                .padding(.bottom, bottom ? below : 0)
            )
    }
}
