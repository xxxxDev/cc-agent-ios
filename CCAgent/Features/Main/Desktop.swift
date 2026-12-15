import SwiftUI

// The computer layout (iPad, Mac), as the PWA at 1024 px and up (App.vue, skin.css,
// sidebarState.js, listDetail.js): a sidebar in place of the tab bar,
// lists in a column beside what is open, side panels in place of popups.

/// The sidebar and the page beside it. Every tab visited stays alive, as the tab bar keeps them.
struct DesktopShell: View {
    @Environment(AppState.self) private var app
    @Binding var tab: String
    let items: [MainTabs.Item]
    let page: (String) -> AnyView
    @State private var visited: Set<String> = []
    @State private var peek = false
    @State private var peekTask: Task<Void, Never>?
    @State private var edgeHover = false

    static let open: CGFloat = 260, rail: CGFloat = 72
    private var narrow: Bool { app.sidebarRail && !(app.sidebarAuto && peek) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                ForEach(items) { it in
                    if visited.contains(it.id) || it.id == tab {
                        page(it.id)
                            .environment(\.tabOnScreen, it.id == tab)
                            .opacity(it.id == tab ? 1 : 0)
                            .allowsHitTesting(it.id == tab)
                            .accessibilityHidden(it.id != tab)
                            .onAppear { visited.insert(it.id) }
                    }
                }
            }
            .padding(.leading, app.sidebarRail ? Self.rail : Self.open)

            Sidebar(tab: $tab, items: items, narrow: narrow)
                .frame(width: narrow ? Self.rail : Self.open)
                .frame(maxHeight: .infinity)
                .background(DP.panel.ignoresSafeArea())
                .shadow(color: .black.opacity(app.sidebarRail && !narrow ? 0.35 : 0), radius: 16, x: 12)
                .onHover { inside in
                    peekTask?.cancel()
                    guard app.sidebarAuto else { peek = false; return }
                    peekTask = Task { try? await Task.sleep(for: .milliseconds(inside ? 120 : 250)); if !Task.isCancelled { peek = inside } }
                }

            // The handle on the line between the sidebar and the page (App.vue sidebar-edge).
            if !app.sidebarAuto {
                Button { app.sidebarFolded.toggle() } label: {
                    F7(app.sidebarFolded ? "chevron_right" : "chevron_left", size: 13).foregroundStyle(DP.text2)
                        .frame(width: 22, height: 48)
                        .background(RoundedRectangle(cornerRadius: 11).fill(DP.panel))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(DP.text.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .frame(width: 28).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .opacity(edgeHover ? 1 : 0.35)
                .onHover { edgeHover = $0 }
                .offset(x: (narrow ? Self.rail : Self.open) - 14)
                .help(app.sidebarFolded ? L.t("展開選單", "Expand the menu") : L.t("收合選單", "Collapse the menu"))
                .accessibilityLabel(app.sidebarFolded ? L.t("展開選單", "Expand the menu") : L.t("收合選單", "Collapse the menu"))
                .accessibilityIdentifier("sidebar.handle")
            }
        }
        .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22), value: narrow)
        .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22), value: app.sidebarRail)
        .onAppear { visited.insert(tab) }
    }
}

/// The sidebar (App.vue panel-left): the logo, the tabs, and the usage at its foot.
private struct Sidebar: View {
    @Environment(AppState.self) private var app
    @Binding var tab: String
    let items: [MainTabs.Item]
    let narrow: Bool

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                Image("AgentSymbol").resizable().scaledToFit()
                    .frame(width: narrow ? 34 : 56, height: narrow ? 34 : 56)
                    .padding(.top, g.size.height * 0.08).padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 8) {
                    ForEach(items) { it in row(it) }
                }
                .padding(.vertical, 8)
                Spacer(minLength: 12)
                if app.user?.isAdmin == true { SidebarUsage(compact: narrow) }
            }
            .frame(width: g.size.width, alignment: .leading)
        }
        .clipped()
    }

    private func row(_ it: MainTabs.Item) -> some View {
        let selected = tab == it.id
        let unread = it.id == "chat" ? app.unreadTotal : 0
        return Button { if selected { app.retap = .init(tab: it.id, n: (app.retap?.n ?? 0) + 1) } else { tab = it.id } } label: {
            HStack(spacing: 0) {
                F7.image(it.icon, size: 28).frame(width: 28, height: 28)
                    .overlay(alignment: .topTrailing) {
                        if narrow && unread > 0 {
                            Circle().fill(DP.red).frame(width: 9, height: 9)
                                .overlay(Circle().stroke(DP.panel, lineWidth: 2)).offset(x: 4)
                        }
                    }
                    .padding(.trailing, 16)
                if !narrow {
                    Text(it.label).font(.system(size: 14, weight: .medium)).lineLimit(1).fixedSize()
                    Spacer(minLength: 4)
                }
                if !narrow && unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(Capsule().fill(DP.red))
                }
            }
            .foregroundStyle(DP.text)
            .padding(.leading, narrow ? 14 : 8).padding(.trailing, 8)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(selected ? DP.selected : .clear))
            .contentShape(Rectangle())
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .help(narrow ? it.label : "")
        .accessibilityLabel(it.label + (unread > 0 ? " \(unread)" : ""))
        .accessibilityIdentifier("sidebar." + it.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The Claude limits at the sidebar's foot (UsageMeters.vue): rows when open,
/// rings around the logos when folded. Admin only; read every five minutes.
struct SidebarUsage: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var phase
    let compact: Bool
    @State private var claude: JSONValue?

    struct Row: Identifiable { let id: String; let logo: String; let name: String; let label: String; let percent: Double?; let resets: String; let share: Double; let note: String; let stale: String }

    private var rows: [Row] {
        var out: [Row] = []
        for (key, name, logo, u) in [("claude", "Claude", "src-anthropic", claude)] {
            guard let u else { continue }
            if let e = u["error"]?.string {
                out.append(Row(id: key, logo: logo, name: name, label: "", percent: nil, resets: "", share: 0, note: UsageText.error(e, key), stale: ""))
                continue
            }
            for (k, label) in [("fiveHour", L.t("5 小時額度", "5-hour limit")), ("sevenDay", L.t("每週額度", "Weekly limit"))] {
                guard let m = u[k], let p = m["percent"]?.double else { continue }
                let share = k == "sevenDay" ? min(p, u["session"]?["share"]?.double ?? 0) : 0
                let stale = UsageText.stale(u, m, key)
                out.append(Row(id: key + k, logo: logo, name: name, label: label, percent: p, resets: UsageText.when(m["resetsAt"]?.string), share: share, note: "", stale: stale))
            }
        }
        return out
    }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 12) {
                    ForEach(rows) { r in
                        ZStack {
                            Circle().stroke(DP.text.opacity(0.12), lineWidth: 3.5 * 40 / 40)
                            if let p = r.percent {
                                Circle().trim(from: 0, to: min(1, max(0, p) / 100))
                                    .stroke(UsageLevel.color(p), style: StrokeStyle(lineWidth: 3.5, lineCap: .round)).rotationEffect(.degrees(-90))
                            }
                            Image(r.logo).resizable().scaledToFit().frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .padding(3).frame(width: 40, height: 40)
                        .help(r.note.isEmpty ? "\(r.name) \(r.label) " + L.t("已用 \(Int(r.percent ?? 0))%", "\(Int(r.percent ?? 0))% used") : r.note)
                        .accessibilityElement().accessibilityLabel(r.name + " " + r.label)
                    }
                }
                .padding(.bottom, 12).frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(rows) { r in
                        HStack(alignment: .center, spacing: 10) {
                            Image(r.logo).resizable().scaledToFit().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 0) {
                                if !r.note.isEmpty {
                                    Text(r.note).font(.system(size: 12)).foregroundStyle(DP.text2)
                                } else if let p = r.percent {
                                    HStack {
                                        Text(r.label); Spacer(minLength: 4); Text(L.t("已用 \(Int(p.rounded()))%", "\(Int(p.rounded()))% used"))
                                    }
                                    .font(.system(size: 12)).foregroundStyle(DP.text2).lineLimit(1).padding(.bottom, 4)
                                    GeometryReader { g in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(DP.text.opacity(0.12))
                                            Capsule().fill(UsageLevel.color(p)).frame(width: g.size.width * min(1, p / 100))
                                            if r.share > 0 {
                                                Rectangle().fill(.white.opacity(0.5)).frame(width: g.size.width * min(1, r.share / 100))
                                                    .offset(x: g.size.width * max(0, min(1, p / 100) - min(1, r.share / 100)))
                                                    .mask(alignment: .leading) { Capsule().frame(width: g.size.width * min(1, p / 100)) }
                                            }
                                        }
                                    }
                                    .frame(height: 6)
                                    if !r.resets.isEmpty {
                                        Text(L.t("\(r.resets) 重置", "Resets \(r.resets)") + (r.share > 0 ? L.t(" · 這 5 小時約 \(Int(r.share.rounded()))%", " · this 5 hours ≈\(Int(r.share.rounded()))%") : ""))
                                            .font(.system(size: 11)).foregroundStyle(DP.text2).padding(.top, 3).lineLimit(1)
                                    }
                                    if !r.stale.isEmpty { Text(r.stale).font(.system(size: 11)).foregroundStyle(DP.text3).padding(.top, 3) }
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
        }
        .accessibilityIdentifier("sidebar.usage")
        .task {
            while !Task.isCancelled { await read(); try? await Task.sleep(for: .seconds(300)) }
        }
        .onChange(of: phase) { _, p in if p == .active { Task { await read() } } }
    }

    private func read() async {
        if let c = try? await app.client.get("claude-usage", as: JSONValue.self) { claude = c }
    }
}

/// The words both usage views share (usage.js).
enum UsageText {
    static func when(_ iso: String?) -> String {
        guard let d = ISO.date(iso) else { return "" }
        let f = DateFormatter(); f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }
    static func error(_ e: String, _ key: String) -> String {
        switch e {
        case "login-expired", "no-login": return L.t("需要重新登入 Claude Code", "sign in to Claude Code again")
        case "login-idle": return L.t("下次 Claude 執行時更新", "updates the next time Claude runs")
        case "keychain": return L.t("鑰匙圈沒有允許讀取登入", "the Keychain did not allow reading the login")
        case "rate-limited": return L.t("Anthropic 要求稍後再查，晚點會自動再試", "Anthropic asked us to wait; trying again later")
        default: return L.t("暫時讀不到", "not available right now")
        }
    }
    /// Numbers kept while nothing newer can be read: when they are from, and why (usageKept.js).
    static func stale(_ u: JSONValue, _ window: JSONValue?, _ key: String) -> String {
        guard u["stale"]?.bool == true else { return "" }
        let at = window?["checkedAt"]?.string ?? ""
        let time = when(at.isEmpty ? u["checkedAt"]?.string : at), why = u["reason"]?.string ?? ""
        if why.isEmpty || why == "rate-limited" { return L.t("\(time) 讀到的數字；Anthropic 要求稍後再查", "as of \(time); Anthropic asked us to wait") }
        return L.t("\(time) 讀到的數字；\(error(why, key))", "as of \(time); \(error(why, key))")
    }
}

/// A list in a column beside what it opened (listDetail.css): the column's width dragged
/// at its edge (260 to 640, the detail keeping 560), a double tap back to the built-in width.
/// Without a detail the list has the whole page.
struct ListDetail<ListContent: View, Detail: View>: View {
    @Environment(AppState.self) private var app
    let showDetail: Bool
    @ViewBuilder var list: ListContent
    @ViewBuilder var detail: Detail
    @State private var dragFrom: CGFloat?

    static func clamp(_ w: CGFloat, _ view: CGFloat) -> CGFloat { (max(260, min(w, 640, view - 560))).rounded() }

    var body: some View {
        GeometryReader { g in
            let built = min(420, max(380, app.windowWidth * 0.28))
            let col = Self.clamp(app.listColumnSet ?? built, g.size.width)
            HStack(spacing: 0) {
                list.frame(width: showDetail ? col : g.size.width).environment(\.inListColumn, showDetail)
                if showDetail {
                    Rectangle().fill(DP.text.opacity(0.12)).frame(width: 1)
                        .overlay {
                            DividerGrip(vertical: true, held: dragFrom != nil).frame(width: 12)
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { v in
                                        let from = dragFrom ?? col
                                        dragFrom = from
                                        app.listColumnSet = Self.clamp(from + v.translation.width, g.size.width)
                                    }
                                    .onEnded { _ in dragFrom = nil })
                                .onTapGesture(count: 2) { app.listColumnSet = nil }
                                .accessibilityIdentifier("listdetail.resize")
                        }
                        .zIndex(1)
                    detail.frame(maxWidth: .infinity)
                        .modifier(SlidIn())
                }
            }
        }
    }
}

/// What opened beside the list slides in (list-detail-in), as it is made.
private struct SlidIn: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var there = false
    func body(content: Content) -> some View {
        content.opacity(there || still ? 1 : 0).offset(x: there || still ? 0 : 48)
            .onAppear { withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)) { there = true } }
    }
}

/// A line that can be dragged (list-column-divider, split-divider): it shows while the pointer is over it.
struct DividerGrip: View {
    let vertical: Bool
    var held = false
    @State private var over = false
    var body: some View {
        Color.clear.contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: 1).fill(DP.accent).frame(width: vertical ? 2 : nil, height: vertical ? nil : 2)
                    .opacity(over || held ? 0.8 : 0).animation(.easeInOut(duration: 0.15), value: over || held)
            }
            .onHover { over = $0 }
    }
}

/// A sheet's close that also closes it as a side panel (the computer layout shows the
/// same views beside the chat; closePanel is set there).
struct PanelDismiss: DynamicProperty {
    @Environment(\.dismiss) private var system
    @Environment(\.closePanel) private var panel
    @Environment(\.closeSheet) private var sheet
    func callAsFunction() { if let panel { panel() } else if let sheet { sheet() } else { system() } }
}

extension EnvironmentValues {
    /// The page's tab is the one showing: pages of the others stay alive behind it.
    @Entry var tabOnScreen = true
    /// The tab the page is in, where several stay alive at once.
    @Entry var tabId = ""
    /// Set when the view shows as a side panel: its close button closes the panel.
    @Entry var closePanel: (() -> Void)? = nil
    /// A list narrowed to its column beside what it opened: compact rows (listDetail.css).
    @Entry var inListColumn = false
    /// Set when a chat or room shows beside its list: its back button closes it.
    @Entry var closeDetail: (() -> Void)? = nil
}

/// A side panel beside the chat (chatPage.css profile-panel): min(500, 40%) of the page,
/// or min(500, 45%) beside the list column; a hairline on its left.
struct SidePanel<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(DP.text.opacity(0.12)).frame(width: 1)
            content.frame(width: width - 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("side.panel")
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

/// A list on a computer: one column centred at 828 (skin.css, the desktop pages), the
/// large title staying at the page's edge as in the PWA.
private struct DesktopColumn: ViewModifier {
    @Environment(AppState.self) private var app
    @State private var width: CGFloat = 0
    func body(content: Content) -> some View {
        if app.wide {
            content
                .contentMargins(.horizontal, max(0, (width - 828) / 2), for: .scrollContent)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        } else { content }
    }
}

/// What a pointer over it shows (the PWA's :hover rules); nothing on a touch screen.
private struct PointerLook: ViewModifier {
    var rest = 1.0, over = 1.0
    var tint = Color.clear
    var corner: CGFloat = 0
    @State private var on = false
    func body(content: Content) -> some View {
        content.opacity(on ? over : rest)
            .background(RoundedRectangle(cornerRadius: corner, style: .circular).fill(on ? tint : .clear))
            .onHover { on = $0 }
            .animation(.easeInOut(duration: 0.15), value: on)
    }
}
extension View {
    func pointerOpacity(_ rest: Double = 1, _ over: Double) -> some View { modifier(PointerLook(rest: rest, over: over)) }
    /// A tint behind it, its corners as round as they go unless told.
    func pointerTint(_ c: Color, corner: CGFloat = 999, rest: Double = 1) -> some View { modifier(PointerLook(rest: rest, tint: c, corner: corner)) }
}

extension View {
    func desktopColumn() -> some View { modifier(DesktopColumn()) }
}

/// A sheet's title and its buttons at the left and right: the navbar of the sheet, or, in
/// a side panel, a bar of the panel's own (a toolbar there would join the chat's navbar).
struct SheetBar<Leading: View, Trailing: View>: ViewModifier {
    @Environment(\.closePanel) private var panel
    let title: String
    let leading: Leading
    let trailing: Trailing
    func body(content: Content) -> some View {
        if panel != nil {
            content.safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 8) {
                    leading.frame(minWidth: 36, minHeight: 36)
                    Spacer(minLength: 8)
                    trailing.frame(minWidth: 36, minHeight: 36)
                }
                .overlay { Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1).padding(.horizontal, 52) }
                .buttonStyle(.plain)
                .foregroundStyle(DP.text)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(DP.page)
                .overlay(alignment: .bottom) { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 1) }
            }
        } else {
            content
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .softTopEdge()  // opaque, as the PWA's sheet navbar: nothing shows under it
                // The PWA's round faces on the sheet's buttons, not the system's capsules.
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { leading.buttonStyle(NavFaceStyle()) }.ownFace()
                    ToolbarItem(placement: .topBarTrailing) { trailing.buttonStyle(NavFaceStyle()) }.ownFace()
                }
        }
    }
}

extension View {
    func sheetBar<L: View, T: View>(_ title: String, @ViewBuilder leading: () -> L, @ViewBuilder trailing: () -> T = { EmptyView() }) -> some View {
        modifier(SheetBar(title: title, leading: leading(), trailing: trailing()))
    }
}

/// A sheet's NavigationStack, left out when the view shows as a side panel (PanelHost gives it one).
struct PanelStack<Content: View>: View {
    @Environment(\.closePanel) private var panel
    @ViewBuilder var content: Content
    var body: some View {
        if panel != nil { content } else { NavigationStack { content } }
    }
}
