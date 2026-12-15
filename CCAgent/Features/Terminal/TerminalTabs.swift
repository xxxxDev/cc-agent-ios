import SwiftUI

/// A terminal the server keeps open (server/hostTerminal.js tabs, terminalShells.js shells).
struct ShellTab: Codable, Hashable, Sendable {
    let n: Int
    @Lenient var cwd: String?
    @Lenient var busy: Bool?
    @Lenient var running: Bool?
    @Lenient var command: String?
    @Lenient var title: String?
}

/// TerminalTabs.vue on a phone: a row of tabs in a translucent track (Claude's first for an
/// agent, then its shells; a machine's terminals for the Terminal tab), ＋ to open one, ✕ on the
/// current one, and that terminal under them. On a computer's width two of them can show side
/// by side or one above the other (layout cc-terminal-layout, share cc-terminal-split).
struct TerminalTabs: View {
    @Environment(AppState.self) private var app
    /// The Terminal tab's machine, or nil for an agent's terminal.
    var host: TerminalHostItem? = nil
    var conversationId: String? = nil
    /// An agent's terminal the server lets files into.
    var acceptFiles = false
    var avatar: String? = nil
    /// Claude's light: working, online or offline.
    var agentState: String = "offline"

    @State private var shells: [ShellTab] = []
    @State private var available = true
    @State private var folder = ""
    @State private var opening = false
    @State private var loaded = false
    @State private var error: String?
    @State private var current: String = ""
    @State private var askClose: ShellTab?
    @State private var alert: String?
    /// The tabs' own width: the track hugs them as the PWA's does, ＋ right after it.
    @State private var tabsWidth: CGFloat?
    /// Two panes: the other pane's tab, which pane typing goes to, the layout and the share.
    @State private var other = ""
    @State private var focusOther = false
    @State private var layout = UserDefaults.standard.string(forKey: "cc-terminal-layout") ?? "single"
    @State private var split: Double = {
        let n = UserDefaults.standard.double(forKey: "cc-terminal-split"); return n >= 0.2 && n <= 0.8 ? n : 0.5
    }()
    @State private var size: CGSize = .zero
    @State private var dragFrom: Double?

    private var canColumns: Bool { app.wide && size.width >= 720 }
    private var canRows: Bool { app.wide && size.height >= 480 && size.width >= 420 }
    private var effective: String { layout == "columns" && canColumns ? "columns" : layout == "rows" && canRows ? "rows" : "single" }
    private var split2: Bool { effective != "single" && !other.isEmpty && other != current && tabs.contains { $0.key == other } }
    /// The tab typing goes to.
    private var focusedKey: String { split2 && focusOther ? other : current }

    private struct Tab: Identifiable { let key: String; let n: Int?; let label: String; let cwd: String?; let state: String; var id: String { key } }

    private func fileTarget(_ t: Tab) -> TerminalFileTarget? {
        if let host { return .host(host.id, cwd: t.cwd) }
        return acceptFiles ? conversationId.map { .agent($0) } : nil
    }

    private var store: String { host != nil ? "cc-host-tabs:" + host!.id : "cc-terminal-tabs:" + (conversationId ?? "") }
    private var tabs: [Tab] {
        let mine = shells.map { s in Tab(key: "sh\(s.n)", n: s.n, label: host != nil ? hostLabel(s) : (shellLabel(s) ?? L.t("終端機", "Terminal") + " \(s.n)"), cwd: s.cwd, state: s.busy == true ? "working" : "online") }
        return host != nil ? mine : [Tab(key: "claude", n: nil, label: "Claude", cwd: nil, state: agentState)] + mine
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            ZStack {
                Color(hex: 0x121212)
                if split2, let a = tabs.first(where: { $0.key == current }), let b = tabs.first(where: { $0.key == other }) {
                    GeometryReader { g in
                        let rows = effective == "rows", total = rows ? g.size.height : g.size.width
                        let first = max(0, (total - 8) * split)
                        let stack = rows ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                        stack {
                            cell(a, focused: !focusOther) { focusOther = false }
                                .frame(width: rows ? nil : first, height: rows ? first : nil)
                            splitDivider(rows: rows, total: total)
                            cell(b, focused: focusOther) { focusOther = true }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 8)
                    }
                } else if let t = tabs.first(where: { $0.key == current }) {
                    TerminalPane(client: app.client, path: socketPath(t), label: t.label, folder: t.key == "claude" ? folder : t.cwd, claude: t.key == "claude", files: fileTarget(t))
                        .id(socketPath(t))
                } else if host != nil {
                    Group {
                        if opening || (!loaded && error == nil) { ProgressView().tint(.white) }
                        else if let error { Text(error).font(.system(size: 15)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center).padding(20) }
                        else {
                            Button(L.t("開一個終端機", "Open a terminal")) { Task { await openShell() } }
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 14).frame(height: 28).background(Capsule().fill(.white))
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .background(Color(hex: 0x121212), ignoresSafeAreaEdges: .bottom)
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .task {
            current = UserDefaults.standard.string(forKey: store) ?? (host == nil ? "claude" : "")
            other = UserDefaults.standard.string(forKey: store + ":2") ?? ""
            await poll()
        }
        .onChange(of: current) { _, k in UserDefaults.standard.set(k, forKey: store) }
        .onChange(of: other) { _, k in UserDefaults.standard.set(k, forKey: store + ":2") }
        .alert((askClose.map { L.t("關閉", "Close") + " " + label($0) } ?? "") + "？", isPresented: Binding(get: { askClose != nil }, set: { if !$0 { askClose = nil } }), presenting: askClose) { s in
            Button(L.t("取消", "Cancel"), role: .cancel) {}
            Button(L.t("好", "OK")) { Task { await close(s) } }
        } message: { _ in Text(L.t("裡面正在執行的程式會一起結束。", "The program running in it ends with it.")) }
        .alert(alert ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) { Button(L.t("好", "OK"), role: .cancel) {} }
    }

    // MARK: the row of tabs

    /// .terminal-tabbar: 8 by 12 in; the track a 2 pt padded capsule at 8 %, each tab 30 pt
    /// with its icon, name (56 pt, 140 for the current one) and light; ＋ a 34 pt circle.
    private var tabBar: some View {
        let tight = size.width > 0 && size.width < 130 * CGFloat(tabs.count)
        return HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(tabs) { t in tabButton(t, tight: tight).id(t.key) }
                    }
                    .padding(2)
                    .background(Capsule().fill(.white.opacity(0.08)))
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
                }
                .clipShape(Capsule())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: tabsWidth ?? .infinity)
                .onChange(of: current) { _, k in withAnimation { proxy.scrollTo(k) } }
            }
            if available {
                Button { Task { await openShell() } } label: {
                    F7("plus", size: 15).foregroundStyle(.white)
                        .frame(width: 34, height: 34).background(Circle().fill(.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(opening).opacity(opening ? 0.4 : 1)
                .padding(.leading, 6)
                .accessibilityLabel(L.t("新增終端機", "New terminal"))
                .accessibilityIdentifier("terminal.add")
            }
            Spacer(minLength: 0)
            if (canColumns || canRows) && (available || tabs.count > 1) { layoutButtons }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(hex: 0x121212), ignoresSafeAreaEdges: .bottom)
    }

    /// .terminal-layouts: 單一, 左右分割, 上下分割, the one showing lit.
    private var layoutButtons: some View {
        let shown = split2 ? effective : "single"
        let items: [(String, String, String)] = [("single", "rectangle", L.t("單一", "Single"))]
            + (canColumns ? [("columns", "square_split_2x1", L.t("左右分割", "Side by side"))] : [])
            + (canRows ? [("rows", "square_split_1x2", L.t("上下分割", "One above the other"))] : [])
        return HStack(spacing: 2) {
            ForEach(items, id: \.0) { k, icon, name in
                Button { Task { await setLayout(k) } } label: {
                    F7(icon, size: 15).foregroundStyle(.white.opacity(shown == k ? 1 : 0.6))
                        .frame(width: 30, height: 30)
                        .background { if shown == k { Capsule().fill(.white.opacity(0.11)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).help(name)
                .accessibilityLabel(name).accessibilityAddTraits(shown == k ? .isSelected : [])
                .accessibilityIdentifier("terminal.layout." + k)
            }
        }
        .padding(2).background(Capsule().fill(.white.opacity(0.08)))
    }

    private func setLayout(_ next: String) async {
        // Back to one: the pane typing goes to stays.
        if next == "single", split2, focusOther { let was = current; current = other; other = was; focusOther = false }
        layout = next
        UserDefaults.standard.set(next, forKey: "cc-terminal-layout")
        guard next != "single", other.isEmpty || other == current || !tabs.contains(where: { $0.key == other }) else { return }
        // Splitting with a single tab opens a shell for the other side.
        if let t = tabs.first(where: { $0.key != current }) { other = t.key } else { await openShell(second: true) }
    }

    /// One pane of two: its own card, a thin blue frame on the one typing goes to.
    private func cell(_ t: Tab, focused: Bool, focus: @escaping () -> Void) -> some View {
        TerminalPane(client: app.client, path: socketPath(t), label: t.label, folder: t.key == "claude" ? folder : t.cwd, claude: t.key == "claude", autofocus: focused, files: fileTarget(t))
            .id(socketPath(t))
            // Which tab this pane shows (TerminalPane.vue choose).
            .overlay(alignment: .topTrailing) {
                Menu {
                    ForEach(tabs) { o in
                        Button { show(o.key, in: t.key) } label: { if o.key == t.key { Label(o.label, systemImage: "checkmark") } else { Text(o.label) } }
                    }
                } label: { F7("arrow_right_arrow_left", size: 14).foregroundStyle(.white.opacity(0.6)).frame(width: 32, height: 28).contentShape(Rectangle()) }
                .accessibilityLabel(L.t("換這一邊的終端機", "Change this pane's terminal")).accessibilityIdentifier("terminal.pane.choose." + t.key)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(focused ? DP.accentBlue.opacity(0.7) : .white.opacity(0.08), lineWidth: 1))
            .simultaneousGesture(TapGesture().onEnded(focus))
    }

    private func splitDivider(rows: Bool, total: CGFloat) -> some View {
        Color.clear.contentShape(Rectangle())
            .frame(width: rows ? nil : 8, height: rows ? 8 : nil)
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    let from = dragFrom ?? split; dragFrom = from
                    split = min(0.8, max(0.2, from + Double((rows ? v.translation.height : v.translation.width) / max(1, total))))
                }
                .onEnded { _ in dragFrom = nil; UserDefaults.standard.set(split, forKey: "cc-terminal-split") })
            .onTapGesture(count: 2) { split = 0.5; UserDefaults.standard.set(0.5, forKey: "cc-terminal-split") }
            .help(L.t("拖曳調整大小，按兩下恢復", "Drag to resize, double-click to reset"))
            .accessibilityLabel(L.t("拖曳調整大小", "Drag to resize"))
            .accessibilityIdentifier("terminal.split.divider")
    }

    /// The pane showing `old` shows `key`; the other pane's own tab trades places.
    private func show(_ key: String, in old: String) {
        guard key != old else { return }
        if old == current { if key == other { other = current }; current = key }
        else { if key == current { current = other }; other = key }
    }

    /// A tab goes into the pane typing goes to; one already showing is focused instead.
    private func pick(_ key: String) {
        guard split2 else { current = key; return }
        if key == current { focusOther = false } else if key == other { focusOther = true }
        else if focusOther { other = key } else { current = key }
    }

    private func tabButton(_ t: Tab, tight: Bool) -> some View {
        let on = t.key == focusedKey
        return Button { pick(t.key) } label: {
            HStack(spacing: 6) {
                if t.key == "claude" { AvatarView(path: avatar, size: 16, look: .cover(5)) }
                else { F7(on ? "chevron_right_square_fill" : "chevron_right_square", size: 16) }
                if on || !tight {
                    Text(t.label).lineLimit(1).truncationMode(.tail).frame(maxWidth: on ? 140 : 56, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: on ? 140 : 56)
                }
                if t.state == "working" { ProgressView().controlSize(.mini).tint(DP.accentBlue).scaleEffect(0.8).frame(width: 13, height: 13) }
                else { Circle().fill(t.state == "online" ? DP.green : DP.grey).frame(width: 6, height: 6) }
                if on, let n = t.n {
                    Button { if t.state == "working" { askClose = shells.first { $0.n == n } } else if let s = shells.first(where: { $0.n == n }) { Task { await close(s) } } } label: {
                        F7("xmark", size: 11).foregroundStyle(.white.opacity(0.5)).frame(width: 18, height: 18).contentShape(Circle()).pointerTint(.white.opacity(0.16))
                    }
                    .buttonStyle(.plain).padding(.trailing, -6)
                    .accessibilityLabel(L.t("關閉", "Close") + " " + t.label)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(on ? 1 : 0.6))
            .padding(.horizontal, tight && !on ? 9 : 10).frame(height: 30)
            .background { if on { Capsule().fill(.white.opacity(0.11)).shadow(color: .black.opacity(0.35), radius: 1.5, y: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("terminal.tab." + t.key)
    }

    // MARK: names

    private func hostLabel(_ s: ShellTab) -> String {
        if let l = shellLabel(s) { return l }
        guard let host else { return "" }
        return host.kind == "local" ? L.t("終端機", "Terminal") + " \(s.n)" : host.title + (shells.count > 1 ? " \(s.n)" : "")
    }
    private func label(_ s: ShellTab) -> String { host != nil ? hostLabel(s) : (shellLabel(s) ?? L.t("終端機", "Terminal") + " \(s.n)") }

    /// A tab named as a terminal app names it: the program and its title while one runs, else the folder.
    private func shellLabel(_ s: ShellTab) -> String? {
        let command = s.command ?? ""
        if !(s.running == true || s.busy == true) || command.isEmpty { let f = folderName(s.cwd); return f.isEmpty ? nil : f }
        let title = s.title ?? ""
        if title.isEmpty || title.range(of: "^[^\\s@]+@[^\\s:]+:", options: .regularExpression) != nil || title.lowercased() == command.lowercased() { return command }
        if title.split(separator: " ").first.map(String.init) == command { return title }
        return title + " (" + command + ")"
    }
    private func folderName(_ cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "" }
        return cwd == "~" ? "~" : cwd.split(separator: "/").last.map(String.init) ?? ""
    }

    private func socketPath(_ t: Tab) -> String {
        if let host { return "terminal/host/\(host.id)/\(t.n ?? 1)" }
        let id = conversationId ?? ""
        return t.n.map { "terminal/\(id)/sh/\($0)" } ?? "terminal/\(id)"
    }

    // MARK: the server

    private var base: String { host.map { "hosts/\($0.id.urlPath)/tabs" } ?? "conversations/\(conversationId ?? "")/shells" }

    /// The list read every 4 s while the tab shows (TerminalTabs.vue load).
    private func poll() async {
        while !Task.isCancelled {
            await load()
            try? await Task.sleep(for: .seconds(4))
        }
    }

    private func load() async {
        do {
            if let host {
                let r: HostsReply = try await app.client.get("hosts")
                shells = r.hosts?.first { $0.id == host.id }?.tabs ?? []
                error = nil
            } else {
                let r = try await app.client.get("conversations/\(conversationId ?? "")/shells", as: JSONValue.self)
                shells = (try? JSONDecoder().decode([ShellTab].self, from: JSONEncoder().encode(r["shells"] ?? .array([])))) ?? []
                available = r["available"]?.bool != false
                folder = r["folder"]?.string ?? ""
            }
        } catch {
            if host != nil { self.error = hostMessage(errorText(error)) }
            return
        }
        let first = !loaded
        loaded = true
        // A machine opened for SSH with no terminal yet gets one, once.
        if host != nil, first, shells.isEmpty { await openShell(); return }
        let keys = tabs.map(\.key)
        if !keys.contains(current) { current = keys.first ?? "" }
        // The last shell gone, nothing is left to split with.
        if !first, keys.count < 2, layout != "single" { layout = "single"; UserDefaults.standard.set("single", forKey: "cc-terminal-layout") }
    }

    private func openShell(second: Bool = false) async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        do {
            let s: ShellTab = try await app.client.call("POST", base, json: [:])
            await load()
            if second || (split2 && focusOther) { other = "sh\(s.n)"; focusOther = true } else { current = "sh\(s.n)" }
        } catch {
            let m = hostMessage(errorText(error))
            if host != nil && shells.isEmpty { self.error = m } else { alert = m }
        }
    }

    private func close(_ s: ShellTab) async {
        do { _ = try await app.client.call("DELETE", base + "/\(s.n)") }
        catch let e as APIError where e.status == 404 {}
        catch { alert = hostMessage(errorText(error)); return }
        await load()
    }
}

extension String {
    /// One path segment, escaped as encodeURIComponent does.
    var urlPath: String { addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? self }
}
