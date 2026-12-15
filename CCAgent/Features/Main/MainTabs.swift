import SwiftUI

/// The tab bar: Agents, 排程, 終端機, 設定, the admin's tabs only for an admin, the unread count
/// on Agents. The system's own bar (Liquid Glass, follows a sliding finger).
/// Group chats open from Agents and the admin's pages from Settings, unless 外觀 gave them a tab
/// of their own (App.vue ALL_TABS). Hidden inside a chat.
struct MainTabs: View {
    @Environment(AppState.self) private var app
    /// The tab left on is the one it opens on (tab-session.js).
    @State private var tab = UserDefaults.standard.string(forKey: "activeTab") ?? "chat"

    struct Item: Identifiable { let id: String; let label: String; let icon: String }

    private var items: [Item] {
        let admin = app.user?.isAdmin == true
        var t = [Item(id: "chat", label: "Agents", icon: "chat_bubble_2_fill")]
        if app.ownGroupsTab { t.append(Item(id: "groups", label: L.t("群組", "Groups"), icon: "person_3_fill")) }
        t.append(Item(id: "schedules", label: L.t("排程", "Schedules"), icon: "calendar"))
        if admin { t.append(Item(id: "terminal", label: L.t("終端機", "Terminal"), icon: "terminal")) }
        t.append(Item(id: "settings", label: L.t("設定", "Settings"), icon: "gear_alt_fill"))
        if app.ownAdminTab { t.append(Item(id: "admin", label: L.t("管理", "Admin"), icon: "shield_lefthalf_fill")) }
        return t
    }

    @ViewBuilder private func page(_ id: String) -> some View {
        switch id {
        case "chat": AgentsTab()
        case "groups": GroupsView()
        case "schedules": SchedulesView()
        case "terminal": TerminalHostsView()
        case "settings": SettingsTab()
        default: AdminView()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SigningWarning()
            if app.wide {
                DesktopShell(tab: $tab, items: items) { AnyView(page($0)) }
            } else if items.count > 5 {
                SixTabs(tab: $tab, items: items) { AnyView(page($0)) }
            } else {
                TabView(selection: $tab) {
                    ForEach(items) { it in
                        Tab(value: it.id) {
                            page(it.id)
                        } label: {
                            Label { Text(it.label) } icon: { F7.image(it.icon, size: 26) }
                        }
                        .badge(it.id == "chat" ? app.unreadTotal : 0)
                    }
                }
                .tint(DP.text)
            }
        }
        .background(DP.page.ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { app.windowWidth = $0 }
        .overlay { if !app.splitOpen, let c = app.cover { c } }
        .overlay(alignment: .bottom) { if let t = app.toast { ToastView(text: t).padding(.bottom, app.wide ? 32 : 80).allowsHitTesting(false) } }
        .animation(.easeOut(duration: 0.2), value: app.toast)
        .overlay { if app.glassMenu != nil, !app.splitOpen { GlassMenuLayer(menu: Bindable(app).glassMenu) } }
        // A tag opens its chat in the Agents tab, whatever tab it was in.
        .onChange(of: app.openChat, initial: true) { _, id in if id != nil { tab = "chat"; app.agentsOnGroups = false } }
        .onChange(of: app.openGroup, initial: true) { _, id in
            guard id != nil else { return }
            if app.ownGroupsTab { tab = "groups" } else { tab = "chat"; if app.wide { app.agentsOnGroups = true } }
        }
        .onChange(of: app.openTab, initial: true) { _, t in
            guard let t else { return }
            app.openTab = nil
            if t == "admin" || t == "settings" { app.adminShowing = t == "admin" && app.user?.isAdmin == true && !app.adminTab }
            if t == "chat" { app.agentsOnGroups = false }
            if items.contains(where: { $0.id == t }) { tab = t } else if t == "admin", app.adminShowing { tab = "settings" }
        }
        // One kept from before that is not here any more (another account, a narrower window).
        .onAppear {
            if tab == "settings" { app.adminShowing = false } else if tab == "admin" { settle() }
            else { app.adminShowing = app.adminPicked }
        }
        .task { try? await Task.sleep(for: .milliseconds(300)); settle() }
        .onChange(of: tab) { was, _ in
            if was == "settings", app.adminShowing != app.adminPicked { app.adminShowing = app.adminPicked }
            keep()
        }
        .onChange(of: app.adminShowing) { _, _ in keep() }
        .onChange(of: app.user?.isAdmin) { _, _ in settle() }
        .onChange(of: app.wide) { _, _ in settle() }
        .onChange(of: app.groupsTab) { _, own in
            if own { app.agentsOnGroups = false }
            settle()
        }
        .onChange(of: app.adminTab) { _, own in
            if own, tab == "settings", app.adminShowing { tab = "admin" }
            if own { app.adminShowing = false }
            settle()
        }
    }

    /// A tab that is not here any more (another account, its switch turned off) leads to the one that holds its page.
    private func settle() {
        guard !items.contains(where: { $0.id == tab }) else { return }
        if tab == "admin", app.user?.isAdmin == true { app.adminShowing = true; tab = "settings" }
        else { if tab == "groups", app.groupsInAgents, app.wide { app.agentsOnGroups = true }; tab = "chat" }
    }
    private func keep() {
        UserDefaults.standard.set(tab == "settings" && app.adminShowing && !app.adminTab ? "admin" : tab, forKey: "activeTab")
    }
}

/// The Agents tab. On a computer the group list takes the page's place, with its own stack,
/// while group chats have no tab (agentsSide.js); on a phone it is pushed over the list.
struct AgentsTab: View {
    @Environment(AppState.self) private var app
    @Environment(\.tabOnScreen) private var on
    @State private var visited = false
    var body: some View {
        let groups = app.groupsShowing
        ZStack {
            AgentListView().sideOfTab(!groups, on: on)
            if app.wide && app.groupsInAgents && (groups || visited) {
                GroupsView(inAgents: true).sideOfTab(groups, on: on).onAppear { visited = true }
            }
        }
    }
}

/// The Settings tab and its other side, the admin's pages (settingsSide.js): each keeps its stack and scroll.
struct SettingsTab: View {
    @Environment(AppState.self) private var app
    @Environment(\.tabOnScreen) private var on
    @State private var visited = false
    var body: some View {
        let both = app.user?.isAdmin == true && !app.adminTab, admin = both && app.adminShowing
        ZStack {
            SettingsView().sideOfTab(!admin, on: on)
            if both && (admin || visited) { AdminView().sideOfTab(admin, on: on).onAppear { visited = true } }
        }
    }
}

private extension View {
    func sideOfTab(_ shown: Bool, on: Bool) -> some View {
        environment(\.tabOnScreen, on && shown).zIndex(shown ? 1 : 0).opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
    }
}

/// Settings and Admin, at the top right of both, an admin's (SettingsSwitch.vue).
struct SettingsSwitch: View {
    @Environment(AppState.self) private var app
    let admin: Bool
    var body: some View {
        HStack(spacing: 4) {
            side(L.t("設定", "Settings"), on: !admin, id: "settings") { app.pickSide(admin: false) }
            side(L.t("管理", "Admin"), on: admin, id: "admin", waiting: admin ? 0 : app.adminWaiting) { app.pickSide(admin: true) }
        }
        .padding(2).frame(width: 168, height: 32)
        .background { Capsule().fill(DP.card) }
    }
    private func side(_ t: String, on: Bool, id: String, waiting: Int = 0, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack(spacing: 5) {
                Text(t).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if waiting > 0 {
                    Text(waiting > 99 ? "99+" : "\(waiting)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 20).background(Capsule().fill(DP.orange))
                }
            }
            .foregroundStyle(DP.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if on { Capsule().fill(DP.selected) } }
            .contentShape(Rectangle().inset(by: -6))  // a finger's height, over the 28 drawn
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t + (waiting > 0 ? " \(waiting)" : ""))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("side." + id)
    }
}

/// Both tabs of their own on a phone make six, one more than the system's bar takes before it
/// hides the rest under More: the same bar with all six, the pages kept as it keeps them.
private struct SixTabs: View {
    @Environment(AppState.self) private var app
    @Binding var tab: String
    let items: [MainTabs.Item]
    let page: (String) -> AnyView
    @State private var visited: Set<String> = []
    @State private var homeBar = false
    var body: some View {
        ZStack {
            ForEach(items) { it in
                if visited.contains(it.id) || it.id == tab {
                    page(it.id)
                        .environment(\.tabOnScreen, it.id == tab).environment(\.tabId, it.id)
                        .zIndex(it.id == tab ? 1 : 0).opacity(it.id == tab ? 1 : 0).allowsHitTesting(it.id == tab).accessibilityHidden(it.id != tab)
                        .onAppear { visited.insert(it.id) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if (app.tabBarHidden[tab] ?? 0) == 0 {
                SixBar(tab: $tab, items: items, unread: app.unreadTotal) { app.retap = .init(tab: $0, n: (app.retap?.n ?? 0) + 1) }
                    .frame(height: 49)
                    .padding(.bottom, homeBar ? -13 : 0)  // as low as the system's own stands
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom > 0 } action: { homeBar = $0 }
    }
}

private struct SixBar: UIViewRepresentable {
    @Binding var tab: String
    let items: [MainTabs.Item]
    let unread: Int
    let again: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UITabBar {
        let b = UITabBar()
        b.delegate = context.coordinator
        b.tintColor = UIColor(DP.text)
        return b
    }
    func updateUIView(_ b: UITabBar, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.shown != items.map(\.label) {
            c.shown = items.map(\.label)
            b.items = items.enumerated().map { i, it in
                let item = UITabBarItem(title: it.label, image: c.image(it.icon), tag: i)
                item.accessibilityIdentifier = "tab." + it.id
                return item
            }
        }
        b.items?.first?.badgeValue = unread > 0 ? (unread > 99 ? "99+" : "\(unread)") : nil
        let at = items.firstIndex { $0.id == tab } ?? 0
        if b.selectedItem?.tag != at { b.selectedItem = b.items?[at] }
    }
    @MainActor final class Coordinator: NSObject, UITabBarDelegate {
        var parent: SixBar?
        var shown: [String] = []
        private var images: [String: UIImage] = [:]
        func image(_ name: String) -> UIImage? {
            if let i = images[name] { return i }
            let r = ImageRenderer(content: F7(name, size: 26).foregroundStyle(.black))
            r.scale = 3
            let i = r.uiImage?.withRenderingMode(.alwaysTemplate)
            images[name] = i
            return i
        }
        func tabBar(_ bar: UITabBar, didSelect item: UITabBarItem) {
            guard let p = parent, p.items.indices.contains(item.tag) else { return }
            let id = p.items[item.tag].id
            if id == p.tab { p.again(id) } else { p.tab = id }
        }
    }
}

/// Liquid Glass where the system has it, a material pill before that.
struct GlassPill: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(Capsule().fill(.ultraThinMaterial)).overlay(GlassRing(shape: Capsule()))
        }
    }
}

extension View {
    func hideSystemTabBar() -> some View { toolbar(.hidden, for: .tabBar) }
    /// A tap on the messages puts the keyboard away and the box back to one line, as a tap
    /// outside the box does in Safari; taps on bubbles and cards still reach them.
    func tapDismissesKeyboard() -> some View {
        simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
    }
    /// A page that covers the tab bar while it shows (a chat, deleted agents).
    func coversTabBar(_ app: AppState) -> some View { toolbar(.hidden, for: .tabBar).modifier(CoversBar(app: app)) }
}

/// Remembers a tab's open pages in AppState, and puts them back once in a tab just made.
private struct KeepsPages<V: Equatable>: ViewModifier {
    let id: String
    @Binding var value: V
    let empty: Bool
    let back: (V) -> Void
    @Environment(AppState.self) private var app
    @State private var asked = false
    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !asked else { return }
                asked = true
                // One opened meanwhile (a tag, an address) goes first.
                if empty, let v = app.kept[id] as? V { back(v) }
                app.kept[id] = value  // as put back here, which a change that ends where it began would not tell
            }
            .onChange(of: value) { _, v in if asked { app.kept[id] = v } }
    }
}
extension View {
    func keepsPages<V: Equatable>(_ id: String, _ value: Binding<V>, empty: Bool, back: ((V) -> Void)? = nil) -> some View {
        modifier(KeepsPages(id: id, value: value, empty: empty, back: back ?? { value.wrappedValue = $0 }))
    }
}

/// Counted for its own tab: the pages of the others stay alive behind, their chats open.
private struct CoversBar: ViewModifier {
    let app: AppState
    @Environment(\.tabId) private var tab
    func body(content: Content) -> some View {
        content.onAppear { app.tabBarHidden[tab, default: 0] += 1 }
            .onDisappear { app.tabBarHidden[tab] = max(0, (app.tabBarHidden[tab] ?? 0) - 1) }
    }
}

/// A tab the native app has not built yet.
struct ComingLater: View {
    let title: String
    var body: some View {
        NavigationStack {
            Text(L.t("這一頁之後會做成跟網頁版一樣。", "This page comes later, as on the web."))
                .font(.system(size: 15)).foregroundStyle(DP.text2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DP.page.ignoresSafeArea())
                .largeTitle(title)
        }
    }
}

extension View {
    /// The PWA's navbar is opaque in the page's colour (skin.css .navbar .navbar-bg, no blur):
    /// the messages stop at its edge instead of running up under the buttons (measured in the
    /// home-screen PWA beside the app).
    @ViewBuilder func softTopEdge() -> some View {
        if #available(iOS 26, *) {
            self.toolbarBackgroundVisibility(.visible, for: .navigationBar).toolbarBackground(DP.page, for: .navigationBar)
                .scrollEdgeEffectHidden(true, for: .top)
        } else { self.toolbarBackgroundVisibility(.visible, for: .navigationBar).toolbarBackground(DP.page, for: .navigationBar) }
    }
}
