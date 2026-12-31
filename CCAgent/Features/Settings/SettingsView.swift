import SwiftUI

/// When the free Personal Team signature runs out (7 days), read from the app's own
/// embedded.mobileprovision. Nil in the simulator or when there is no profile.
enum SigningExpiry {
    static let date: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }()

    /// The profile is a CMS envelope around a plain XML plist: cut the plist out.
    static func parse(_ data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
        return plist?["ExpirationDate"] as? Date
    }

    static var daysLeft: Int? {
        guard let d = date else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: d).day
    }
}

struct SigningWarning: View {
    var body: some View {
        if let d = SigningExpiry.date, let left = SigningExpiry.daysLeft, left <= 2 {
            Label(left < 0 ? L.t("App 簽章已過期，請重新簽章安裝。", "The app's signature has expired; sign and install it again.")
                           : L.t("App 簽章將在 \(d.formatted(date: .abbreviated, time: .shortened)) 到期，到期後重新簽章安裝即可。", "The app's signature expires \(d.formatted(date: .abbreviated, time: .shortened)); sign and install it again then."),
                  systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(.orange)
                .padding(8).frame(maxWidth: .infinity).background(Color.orange.opacity(0.12))
        }
    }
}

enum SettingsRoute: Hashable { case scanLogin, devices, passkeys, twoStep, changePassword, licenses }

/// The Settings tab (SettingsPage.vue): Agent (auto sort), System (notifications, language,
/// dark mode, the server, the version) and Account (who, display name, scan sign-in,
/// devices, passkeys, two-step, password, sign out), then the copyright line.
struct SettingsView: View {
    @Environment(AppState.self) private var app
    @AppStorage("language") private var language = "en"
    @AppStorage("appearance") private var appearance = "dark"
    @State private var autoSort = false
    @State private var sortLoaded = false
    @State private var prompt: PromptRequest?
    @State private var confirm: ConfirmRequest?
    @State private var showServer = false
    @State private var path = NavigationPath()

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " (" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") + ")"
    }

    /// The line under the page, like the web's "CC Agent © 2026 · <build>": the app's own version
    /// first, then the server's on a line of its own so the two are not mistaken for each other.
    static func footer(app: String, build: String, server: String?) -> String {
        let top = "CC Agent © 2026 · v" + app + (build.isEmpty ? "" : " (" + build + ")")
        guard let s = server, !s.isEmpty else { return top }
        return top + "\n" + L.t("伺服器 ", "Server ") + s
    }

    var body: some View {
        NavigationStack(path: $path) {
            SPage(title: L.t("設定", "Settings"), tab: "settings") {
                SSection(title: "Agent", first: true) {
                    SToggleRow(icon: "arrow_up_arrow_down", title: L.t("Agents 自動排序", "Sort Agents automatically"), isOn: autoSort) { v in Task { await saveAutoSort(v) } }
                }
                SSection(title: L.t("系統", "System"), footer: L.t("App 版不能收推播通知，通知照舊由網頁版收。", "The app cannot receive notifications; the web app does as before.")) {
                    SToggleRow(icon: "bell_fill", title: L.t("通知", "Notifications"), isOn: false, enabled: false) { _ in }
                    SRow(icon: "globe", title: L.t("語言", "Language"), after: language == "en" ? "English" : "中文") { at in
                        app.glassMenu = .choose(at: at, [("en", "English"), ("zh-TW", "中文")], selected: language) { v in Task { await saveLanguage(v) } }
                    }
                    SToggleRow(icon: "moon_fill", title: L.t("深色模式", "Dark mode"), isOn: appearance != "light") { appearance = $0 ? "dark" : "light" }
                    // A computer only, kept on this device (SettingsPage.vue sidebar-auto, list-detail-setting).
                    if app.wide {
                        SToggleRow(icon: "sidebar_left", title: L.t("自動收合電腦版選單", "Auto-collapse the menu on a computer"), footer: L.t("選單平常收成一排圖示，滑鼠移上去才展開，移開就收回。只影響這台裝置。", "The menu stays a row of icons and opens while the mouse is on it. This device only."), isOn: app.sidebarAuto) { app.sidebarAuto = $0 }
                        SToggleRow(icon: "square_split_2x1", title: L.t("清單在左、聊天在右", "List on the left, chat on the right"), footer: L.t("視窗夠寬時（1280 px 以上），點 Agent 或群組後清單縮到左邊，聊天室開在右邊，點另一個直接切換。只影響這台裝置。", "In a window at least 1280 px wide, tapping an agent or a group moves the list into a column on the left and opens the chat on the right; tapping another switches to it. This device only."), isOn: app.listDetailOn) { app.listDetailOn = $0 }
                    }
                    SRow(icon: "link", title: L.t("伺服器", "Server"), after: app.config.baseURL.host() ?? app.config.baseURL.absoluteString, chevron: true) { _ in showServer = true }
                    SRow(icon: "arrow_2_circlepath", title: L.t("檢查新版本", "Check for Updates"), chevron: true) { _ in checkVersion() }
                    SRow(icon: "doc_text", title: L.t("授權與第三方元件", "Licenses"), chevron: true) { _ in path.append(SettingsRoute.licenses) }
                        .accessibilityIdentifier("settings.licenses")
                }
                SSection(title: L.t("帳號", "Account")) {
                    if let u = app.user {
                        SRow(icon: "person_crop_circle", title: u.displayName, after: u.role ?? "")
                        SRow(icon: "pencil", title: L.t("顯示名稱", "Display Name"), after: u.name ?? "") { _ in editName() }
                    }
                    SRow(icon: "qrcode_viewfinder", title: L.t("掃碼登入", "QR sign-in"), chevron: true) { _ in path.append(SettingsRoute.scanLogin) }
                    SRow(icon: "device_phone_portrait", title: L.t("裝置", "Devices"), chevron: true) { _ in path.append(SettingsRoute.devices) }
                    SRow(icon: "checkmark_shield", title: L.t("通行密鑰", "Passkeys"), chevron: true) { _ in path.append(SettingsRoute.passkeys) }
                    SRow(icon: "lock_shield", title: L.t("兩步驟驗證", "Two-step sign-in"), after: app.user?.twoStep == true ? L.t("已開啟", "On") : L.t("未開啟", "Off"), chevron: true) { _ in path.append(SettingsRoute.twoStep) }
                    SRow(icon: "lock", title: L.t("修改密碼", "Change password"), chevron: true) { _ in path.append(SettingsRoute.changePassword) }
                    SRow(icon: "square_arrow_right", title: L.t("登出", "Log Out"), tint: DP.red) { _ in
                        confirm = ConfirmRequest(title: "CC Agent", text: L.t("確定登出 CC Agent？", "Log out of CC Agent?"), action: L.t("好", "OK")) { Task { await app.logout() } }  // f7.dialog.confirm: 取消 and 好, not a red 登出
                    }
                    .accessibilityIdentifier("settings.logout")
                }
                Text(Self.footer(app: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                                 build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                                 server: app.serverBuild))
                    .font(.system(size: 14)).foregroundStyle(DP.rowText)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .padding(.horizontal, DP.hInset).padding(.top, 35)
            }
            .toolbar {
                if app.user?.isAdmin == true && !app.adminTab {
                    ToolbarItem(placement: .topBarTrailing) { SettingsSwitch(admin: false) }.ownFace()
                }
            }
            .navigationDestination(for: SettingsRoute.self) { r in
                switch r {
                case .scanLogin: ScanLoginView()
                case .devices: DevicesView()
                case .passkeys: PasskeysView()
                case .twoStep: TwoStepView()
                case .changePassword: ChangePasswordView()
                case .licenses: LicensesView()
                }
            }
            .task { await loadSort() }
            .refreshable { await loadSort() }
            .promptDialog($prompt)
            .confirmDialog($confirm)
            .sheet(isPresented: $showServer) { ServerAddressSheet() }
        }
        .keepsPages("settings", $path, empty: path.isEmpty)
        .onChange(of: app.retap) { _, t in if t?.tab == "settings", !app.adminShowing || app.adminTab { if !path.isEmpty { path.removeLast() } else { app.toTop = t } } }
        .tint(DP.accent)
        // Counted again whenever either side of the tab comes up.
        .task(id: tabOnScreen) { if tabOnScreen { await app.loadAdminCounts() } }
    }
    @Environment(\.tabOnScreen) private var tabOnScreen

    private func loadSort() async {
        let asked = app.askSettings()
        guard let p: AgentListPrefs = try? await asked.seat.client.call("GET", "agent-list", still: app.still(asked)), app.holds(asked) else { return }
        autoSort = p.autoSort ?? false; sortLoaded = true
        app.takeTabs(groups: p.groupsTab, admin: p.adminTab, avatars: p.agentAvatars, asked: asked)
    }

    private func saveAutoSort(_ on: Bool) async {
        let was = autoSort
        autoSort = on
        do { _ = try await app.client.call("PATCH", "agent-list", json: ["autoSort": on]); app.changeTick &+= 1; app.say(L.t("設定已儲存。", "Settings saved.")) }
        catch { autoSort = was; confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    private func saveLanguage(_ v: String) async {
        guard v != language else { return }
        do {
            _ = try await app.client.call("PUT", "auth/me", json: ["language": v])
            language = v
            app.user?.language = v
            app.changeTick &+= 1
            app.say(L.t("設定已儲存。", "Settings saved."))
        } catch { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    /// The name is for the account it was opened on: another server, person or sign-in meanwhile,
    /// and it is not sent, and an answer on its way changes and says nothing.
    private func editName() {
        let mine = app.thisSignIn
        prompt = PromptRequest(title: L.t("顯示名稱", "Display Name"), value: app.user?.name ?? "") { value in
            let name = value.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            Task {
                do {
                    struct R: Decodable { let user: User? }
                    let r: R = try await mine.seat.client.call("PUT", "auth/me", json: ["name": name], still: app.still(mine))
                    // Only the name is taken from the answer, never who is signed in or their role.
                    guard app.holds(mine), r.user == nil || r.user?.id == mine.seat.user else { return }
                    app.user?.name = r.user?.name ?? name
                    app.say(L.t("設定已儲存。", "Settings saved."))
                } catch { if app.holds(mine) { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) } }
            }
        }
    }

    /// The PWA asks its server for a newer page; the app is installed by hand, so this says
    /// which version is installed and which build the server runs.
    private func checkVersion() {
        var lines = [L.t("App 版本：", "App version: ") + appVersion]
        if let b = app.serverBuild { lines.append(L.t("伺服器版本：", "Server version: ") + b) }
        if let d = SigningExpiry.date { lines.append(L.t("簽章到期：", "Signature expires: ") + d.formatted(date: .abbreviated, time: .shortened)) }
        lines.append(L.t("新版本請從原始碼用 Xcode 重新建置安裝。", "Build and install a new version from the source with Xcode."))
        confirm = ConfirmRequest(title: L.t("檢查新版本", "Check for Updates"), text: lines.joined(separator: "\n"))
    }
}


