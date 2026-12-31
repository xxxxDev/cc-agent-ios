import SwiftUI

enum AdminRoute: Hashable { case users, security, navButtons, peerLink, accessReports, diagnosticReports }

/// What only an admin sets (AdminPage.vue), the other side of the Settings tab or a tab of its
/// own: usage, then Agent, Handoff, Wrap-up, System, Appearance and Account, every value from /preferences and saved back with PATCH.
struct AdminView: View {
    /// A pull asks the usage again now, not the server's kept answer (fresh=1).
    @State private var usageFresh = 0
    @Environment(AppState.self) private var app
    @Environment(\.tabOnScreen) private var tabOnScreen
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var offset: CGFloat = 0
    private var p: JSONValue { app.adminPrefs }
    @State private var prompt: PromptRequest?
    @State private var confirm: ConfirmRequest?
    @State private var subagentSheet = false
    @State private var wrapUpSheet = false
    @State private var path = NavigationPath()
    /// 蓋上螢幕不睡眠 (server/macSleep.js): available, allowed, on, install, uninstall.
    @State private var macSleep: JSONValue?
    @State private var macSleepBusy = false
    @State private var macSleepSheet = false

    // The values as agentPreferences.js absorb() reads them.
    private var compactThreshold: Int { p["compactThreshold"]?.int ?? 5 }
    private var handoff: JSONValue { p["handoff"] ?? .object([:]) }
    private var handoffRecent: Int { handoff["recent"]?.int ?? 12 }
    private var handoffMax: Int { handoff["max"]?.int ?? 50 }
    private var handoffAsk: Bool { handoff["ask"]?.bool ?? true }
    private var handoffLazy: Bool { handoff["lazy"]?.bool == true }
    private var subagents: JSONValue { p["subagents"] ?? .object([:]) }
    private var autoCompact: Int? { p["autoCompact"]?.int }
    private var autoCompactPresets: [Int] { p["autoCompactPresets"]?.array?.compactMap(\.int) ?? [200000, 300000, 400000, 500000, 700000] }
    private var terminalSwitch: Bool { p["terminalSwitch"]?.bool == true }
    private var openView: String { p["openView"]?.string == "terminal" ? "terminal" : "chat" }
    private var terminalTheme: String { p["terminalTheme"]?.string == "cc-agent" ? "cc-agent" : "computer" }
    private var shellTabs: Bool { p["shellTabs"]?.bool != false }
    private var wrapUp: JSONValue { p["wrapUp"] ?? .object([:]) }
    private var wrapUpOn: Bool { wrapUp["enabled"]?.bool == true }
    private var wrapUpMinutes: Int { wrapUp["minutes"]?.int ?? 10 }
    private var archiveDays: Int? { p["archiveRetentionDays"]?.int }
    private var checklistDays: Int? { p["checklistRetentionDays"]?.int }
    private var uploadMaxMb: Int { p["uploadMaxMb"]?.int ?? 99 }
    private var uploadChoices: [Int] { p["uploadChoicesMb"]?.array?.compactMap(\.int) ?? [99, 256, 512, 1024, 2048] }

    var body: some View {
        NavigationStack(path: $path) {
            SPage(title: L.t("管理", "Admin"), tab: "admin") {
                AdminUsage(freshTick: usageFresh)
                agentSection
                handoffSection
                wrapUpSection
                systemSection
                appearanceSection
                SSection(title: L.t("帳號", "Account")) {
                    SRow(icon: "person_2", title: L.t("管理使用者", "Manage Users"), chevron: true) { _ in path.append(AdminRoute.users) }
                    SRow(icon: "shield_lefthalf_fill", title: L.t("登入防禦", "Sign-in defence"), chevron: true) { _ in path.append(AdminRoute.security) }
                }
            }
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in offset = y }
            .toolbar {
                if app.user?.isAdmin == true && !app.adminTab {
                    ToolbarItem(placement: .topBarTrailing) { SettingsSwitch(admin: true) }.ownFace()
                }
            }
            .navigationDestination(for: AdminRoute.self) { r in
                switch r {
                case .users: UsersView()
                case .security: SecurityView()
                case .navButtons: NavButtonsView()
                case .peerLink: PeerLinkView()
                case .accessReports: AccessReportsView()
                case .diagnosticReports: DiagnosticReportsView()
                }
            }
            .task { await load() }
            .task { await loadMacSleep() }
            .refreshable { usageFresh += 1; await load(); await loadMacSleep() }
            .sheet(isPresented: $macSleepSheet) {
                MacSleepSheet(state: macSleep) {
                    await loadMacSleep()
                    app.say(macSleep?["allowed"]?.bool == true ? L.t("已可以切換", "Ready to switch") : L.t("還沒加權限設定", "The permission rule is not there yet"))
                }
            }
            .onAppear {
                // Asked until it is there: a page just made is not laid out yet, and may be made once more.
                if let y = app.adminScroll {
                    Task {
                        while app.adminScroll == y, abs(offset - y) > 2 { scroll.scrollTo(y: y); try? await Task.sleep(for: .milliseconds(60)) }
                    }
                }
                if tabOnScreen { Task { await app.loadAdminCounts() } }
            }
            .onChange(of: tabOnScreen) { _, on in if on { Task { await app.loadAdminCounts() } } }
            .promptDialog($prompt)
            .confirmDialog($confirm)
            .sheet(isPresented: $subagentSheet) {
                SubagentSheet(title: L.t("子代理模型與 Effort", "Subagent model and effort"),
                              text: L.t("完整權限的 Claude agent 啟動的子代理用這裡的模型和 Effort；個別 agent 可以在 Agent Profile 另外設定。改了要等 agent 重新啟動才生效。", "Subagents of full-access Claude agents use this model and effort; an agent can set its own in Agent Profile. Applies when an agent next starts."),
                              value: subagents, models: ClaudeModels(app.adminPrefs).admin) { next in
                    let asked = app.askSettings()
                    guard let r = try await save(["subagents": next ?? [:]], asked: asked) else { return }
                    offerApply(L.t("子代理模型與 Effort", "Subagent model and effort"), r["subagentPending"], "preferences/subagents-apply", asked)
                }
            }
            .sheet(isPresented: $wrapUpSheet) {
                WrapUpTextSheet(text: wrapUp["text"]?.string ?? "") { text in
                    if try await save(["wrapUp": ["text": text]]) != nil { await load() }
                }
            }
        }
        .keepsPages("admin", $path, empty: path.isEmpty)
        .onChange(of: app.retap) { _, t in if let t, app.adminTab ? t.tab == "admin" : t.tab == "settings" && app.adminShowing { if !path.isEmpty { path.removeLast() } else { app.toTop = .init(tab: "admin", n: t.n) } } }
        .tint(DP.accent)
    }

    // MARK: sections

    private var agentSection: some View {
        SSection(title: "Agent") {
            SRow(icon: "person_2", title: L.t("子代理模型與 Effort", "Subagent model and effort"), after: Self.subagentLabel(subagents)) { _ in subagentSheet = true }
            SRow(icon: "trash", title: L.t("Agent 刪除", "Deleted agents"), after: Self.retentionLabel(archiveDays)) { at in
                choose(at, [("never", Self.retentionLabel(nil))] + [7, 14, 30, 60, 90, 180, 365].map { (String($0), Self.retentionLabel($0)) }, archiveDays.map(String.init) ?? "never") { v in Task { await saveRetention(v) } }
            }
        }
    }

    private var handoffSection: some View {
        SSection(title: L.t("接續", "Handoff")) {
            SRow(icon: "rectangle_compress_vertical", title: L.t("自動壓縮時機", "Auto-compact timing"), footer: L.t("用到這個量就先壓縮，超過模型上限不起作用。太低會一直壓縮。只影響 CC Agent 的 agent。", "Compacts once the context reaches this much; no effect above the model's limit. Too low and it keeps compacting. Only CC Agent's agents are affected."), after: Self.autoCompactLabel(autoCompact)) { at in
                choose(at, [("default", Self.autoCompactLabel(nil))] + autoCompactPresets.map { (String($0), Self.autoCompactLabel($0)) }, autoCompact.map(String.init) ?? "default") { v in Task { await saveAutoCompact(v) } }
            }
            SRow(icon: "arrow_2_circlepath", title: L.t("Compact 自動接續", "Continue after compaction"), after: Self.compactPolicy(compactThreshold)) { at in
                choose(at, (1...10).map { (String($0), Self.compactCount($0)) } + [("0", Self.compactPolicy(0))], String(compactThreshold)) { v in Task { await saveSimple(["compactThreshold": Int(v) ?? 5]) } }
            }
            SRow(icon: "text_bubble", title: L.t("接續時帶入訊息", "Messages carried on a handoff"), after: Self.handoffCount(handoffRecent)) { _ in
                prompt = PromptRequest(title: L.t("接續時帶入訊息", "Messages carried on a handoff"), text: L.t("接續時帶入最近幾則訊息？", "How many recent messages should a handoff carry?") + "（0～\(handoffMax)）", value: String(handoffRecent), keyboard: .numberPad) { v in
                    let t = v.trimmingCharacters(in: .whitespaces)
                    guard let n = Int(t), t.allSatisfy(\.isNumber), n <= handoffMax else {
                        confirm = ConfirmRequest(title: L.t("接續時帶入訊息", "Messages carried on a handoff"), text: L.t("請輸入 0 到 ", "Enter a number from 0 to ") + String(handoffMax)); return
                    }
                    Task { await saveSimple(["handoff": ["recent": n]]) }
                }
            }
            SToggleRow(icon: "question_circle", title: L.t("手動接續時詢問則數", "Ask for the number by hand"), footer: L.t("按「接續」時先問要帶幾則，預先填好上面的數字。", "Pressing Continue asks how many to carry, starting at the number above."), isOn: handoffAsk) { v in Task { await saveSimple(["handoff": ["ask": v]]) } }
            SRow(icon: "play_circle", title: L.t("接續後", "After a handoff"), footer: handoffLazy ? L.t("新 session 在下一則訊息進來時才啟動；其他 agent 直接在本機傳來的訊息叫不醒它。", "The new session starts when the next message arrives; a message another agent sends straight to its session on this machine does not wake it.") : nil, after: handoffLazy ? L.t("等第一則訊息", "At the first message") : L.t("立即啟動", "Start at once")) { at in
                choose(at, [("now", L.t("立即啟動", "Start at once")), ("lazy", L.t("等第一則訊息", "At the first message"))], handoffLazy ? "lazy" : "now") { v in Task { await saveSimple(["handoff": ["lazy": v == "lazy"]]) } }
            }
        }
    }

    private var wrapUpSection: some View {
        SSection(title: L.t("收尾", "Wrap-up")) {
            SToggleRow(icon: "checkmark_seal", title: L.t("自動收尾檢查", "Automatic wrap-up check"), footer: L.t("預設關閉。開啟後，Agent 完成任務並閒置一段時間，會自動請它確認工作已保存、筆記是最新的；只讀資料或回答問題不會送。", "Off by default. When on, an agent that finishes a task and sits idle is asked to make sure its work is saved and its notes are current; not after reading or answering only."), isOn: wrapUpOn) { v in Task { await saveSimple(["wrapUp": ["enabled": v]]) } }
            if wrapUpOn {
                SRow(icon: "timer", title: L.t("收尾檢查等待時間", "Wait before the wrap-up check"), after: "\(wrapUpMinutes) " + L.t("分鐘", "min")) { at in
                    let list = Array(Set([5, 10, 15, 30, 60, wrapUpMinutes])).sorted()
                    choose(at, list.map { (String($0), "\($0) " + L.t("分鐘", "min")) }, String(wrapUpMinutes)) { v in Task { await saveSimple(["wrapUp": ["minutes": Int(v) ?? 10]]) } }
                }
                SRow(icon: "text_alignleft", title: L.t("收尾檢查內容", "Wrap-up check text"), after: wrapUp["custom"]?.bool == true ? L.t("自訂", "Custom") : L.t("內建", "Built in")) { _ in wrapUpSheet = true }
            }
            SRow(icon: "checkmark_square", title: L.t("已完成的待辦事項保留", "Keep finished to-dos"), footer: L.t("整份清單的項目都完成後，從最後一次更新起算，到期自動刪除；還有未完成、進行中或卡住項目的清單不會刪。", "Once every item on a list is done, it is deleted this long after its last change. A list with anything still to do, in progress or blocked is never deleted."), after: Self.checklistLabel(checklistDays)) { at in
                choose(at, [("never", Self.checklistLabel(nil))] + [1, 3, 7, 14, 30].map { (String($0), Self.checklistLabel($0)) }, checklistDays.map(String.init) ?? "never") { v in Task { await saveSimple(["checklistRetentionDays": v == "never" ? NSNull() : (Int(v) ?? 0) as Any]) } }
            }
        }
    }

    private var systemSection: some View {
        SSection(title: L.t("系統", "System")) {
            SRow(icon: "paperclip", title: L.t("最大接收檔案大小", "Largest file to receive"), footer: L.t("網頁可以傳給 agent 的單一檔案上限；大檔案會自動分段上傳。", "The largest single file the page may send to an agent; large files go up in parts by themselves."), after: Self.mbLabel(uploadMaxMb)) { at in
                choose(at, uploadChoices.sorted(by: >).map { (String($0), Self.mbLabel($0)) }, String(uploadMaxMb)) { v in Task { await saveSimple(["uploadMaxMb": Int(v) ?? 99]) } }
            }
            // 直連 (AdminPage.vue direct-link, server/directLink.js): the setting the PWA's pages
            // follow; the app itself keeps to the usual way. Shown when the server sends the key.
            if p["directLink"] != nil {
            SToggleRow(icon: "bolt_horizontal", title: L.t("直連", "Direct link"), footer: L.t("網路允許時，頁面和這台電腦直接連線，不經過通道；手機網路通常連不上，會自動走原本的路。", "Where the network allows, the page talks to this computer directly rather than through the tunnel; phone networks usually do not, and the page then goes the usual way.") + (p["directLink"]?.bool != false ? " " + L.t("這個 App：走原本的路", "This app: the usual way") : ""), isOn: p["directLink"]?.bool != false) { v in Task { await saveSimple(["directLink": v]) } }
            }
            // Lid closed, the Mac stays awake (AdminPage.vue mac-sleep): pmset disablesleep through
            // a sudoers rule the Mac's owner installs. A tap on the row, away from its switch, shows how to take it back.
            if let m = macSleep, m["available"]?.bool == true {
                let allowed = m["allowed"]?.bool == true
                SRow(icon: "device_laptop", title: L.t("蓋上螢幕不睡眠", "Stay awake with the lid closed"), footer: macSleepFooter(m), tap: allowed ? nil : { _ in macSleepSheet = true }) {
                    if !allowed {
                        Text(L.t("設定方式", "How to set up")).font(.system(size: 17)).foregroundStyle(DP.blue)
                    } else {
                        Toggle("", isOn: Binding(get: { m["on"]?.bool == true }, set: { v in Task { await setMacSleep(v) } }))
                            .toggleStyle(DPToggleStyle()).labelsHidden().disabled(macSleepBusy)
                            .accessibilityLabel(L.t("蓋上螢幕不睡眠", "Stay awake with the lid closed"))
                    }
                }
                .accessibilityIdentifier("admin.macSleep")
            }
            SRow(icon: "link", title: L.t("跨機連線", "Peer link"), chevron: true) { _ in path.append(AdminRoute.peerLink) }
            SRow(icon: "lock_shield", title: L.t("範圍報告單", "Scope reports"), chevron: true) { _ in path.append(AdminRoute.accessReports) } trailing: { badge(app.openReports) }
            SRow(icon: "doc_text_search", title: L.t("診斷回報", "Diagnostic reports"), chevron: true) { _ in path.append(AdminRoute.diagnosticReports) } trailing: { badge(app.openDiagnostics) }
        }
    }

    /// How the app looks: the two tabs of their own, then what System held before.
    private var appearanceSection: some View {
        SSection(title: L.t("外觀", "Appearance")) {
            SToggleRow(icon: "person_3", title: L.t("群聊獨立選項頁", "Group chats in their own tab"), isOn: app.groupsTab) { v in Task { await saveTab("groupsTab", v) } }
            SToggleRow(icon: "shield_lefthalf_fill", title: L.t("管理獨立選項頁", "Admin in its own tab"), isOn: app.adminTab) { v in Task { await saveTab("adminTab", v) } }
            SRow(icon: "rectangle_3_offgrid", title: L.t("對話頁按鈕", "Conversation buttons"), footer: L.t("按鈕的順序、要不要顯示，手機右上要顯示幾個", "The buttons' order, which ones show, and how many a phone shows at the top right"), chevron: true) { _ in path.append(AdminRoute.navButtons) }
            // The agents' pictures, shown or not; a server without the setting has no row for it.
            if p["agentAvatars"] != nil {
                SRow(icon: "person_crop_square", title: L.t("Agent 頭像", "Agent pictures"), after: app.agentAvatars ? L.t("顯示", "Show") : L.t("不顯示", "Hide")) { at in
                    choose(at, [("show", L.t("顯示", "Show")), ("hide", L.t("不顯示", "Hide"))], app.agentAvatars ? "show" : "hide") { v in
                        let on = v == "show"
                        Task { await saveSimple(["agentAvatars": on], unless: { app.agentAvatars == on }) }
                    }
                }
                .accessibilityIdentifier("admin.agentAvatars")
            }
            if terminalSwitch {
                SRow(icon: "rectangle_on_rectangle", title: L.t("Agent 預設畫面", "Agent default view"), after: openView == "terminal" ? L.t("終端機", "Terminal") : L.t("聊天室", "Chat")) { at in
                    choose(at, [("chat", L.t("聊天室", "Chat")), ("terminal", L.t("終端機", "Terminal"))], openView) { v in Task { await saveSimple(["openView": v]) } }
                }
                SRow(icon: "paintbrush", title: L.t("終端機配色", "Terminal colours"), after: terminalTheme == "cc-agent" ? L.t("CC Agent 配色", "CC Agent's") : L.t("跟隨電腦", "This computer's")) { at in
                    choose(at, [("computer", L.t("跟隨電腦", "This computer's")), ("cc-agent", L.t("CC Agent 配色", "CC Agent's"))], terminalTheme) { v in Task { await saveSimple(["terminalTheme": v]) } }
                }
            }
            SToggleRow(icon: "square_stack", title: L.t("終端機分頁", "Terminal tabs"), isOn: shellTabs) { v in
                if v { Task { await saveShellTabs(true) } }
                else { confirm = ConfirmRequest(title: L.t("關閉終端機分頁？", "Turn terminal tabs off?"), text: L.t("關閉後就不能再開終端機分頁，現在開著的分頁也會關掉。", "Off, terminal tabs cannot be opened, and the tabs open now are closed."), action: L.t("好", "OK")) { Task { await saveShellTabs(false) } } }
            }
        }
    }

    @ViewBuilder private func badge(_ n: Int) -> some View {
        if n > 0 {
            Text("\(n)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20)
                .background(Capsule().fill(DP.orange))
        }
    }

    // MARK: labels (agent-i18n.js)

    static func compactCount(_ n: Int) -> String { L.t("\(n) 次", "\(n) \(n == 1 ? "compaction" : "compactions")") }
    static func compactPolicy(_ n: Int) -> String { n == 0 ? L.t("不自動換代", "Never automatically") : compactCount(n) }
    static func handoffCount(_ n: Int) -> String { L.t("\(n) 則", "\(n) \(n == 1 ? "message" : "messages")") }
    static func autoCompactLabel(_ n: Int?) -> String {
        guard let n, n > 0 else { return L.t("Claude Code 預設", "Claude Code default") }
        return L.english ? "\(n / 1000)k tokens" : "\(n / 10000) 萬 token"
    }
    static func retentionLabel(_ d: Int?) -> String { d.map { "\($0) " + L.t("天後永久刪除", "days, then purged") } ?? L.t("不刪除", "Never purged") }
    static func checklistLabel(_ d: Int?) -> String { d.map { "\($0) " + L.t("天", "days") } ?? L.t("不刪除", "Never purged") }
    static func mbLabel(_ mb: Int) -> String { mb >= 1024 ? (mb % 1024 == 0 ? "\(mb / 1024)" : String(format: "%.1f", Double(mb) / 1024)) + " GB" : "\(mb) MB" }
    static func subagentLabel(_ s: JSONValue) -> String {
        let model = s["model"]?.string ?? "", effort = s["effort"]?.string ?? ""
        if model.isEmpty && effort.isEmpty { return L.t("不指定", "Not set") }
        let m = model.isEmpty ? L.t("模型不指定", "model not set") : ModelNames.label(model) + (s["lock"]?.bool == true ? L.t("（鎖定）", " (locked)") : "")
        let e = effort.isEmpty ? L.t("Effort 不指定", "effort not set") : ModelNames.effortLabel(effort)
        return m + " · " + e
    }

    // MARK: loading and saving

    private func load() async {
        let asked = app.askSettings()
        do { app.takePrefs(try await asked.seat.client.call("GET", "preferences", still: app.still(asked)), asked: asked) }
        catch { if app.holds(asked), !app.adminPrefsLoaded { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) } }
        if app.holds(asked) { await app.loadAdminCounts() }
    }

    // MARK: 蓋上螢幕不睡眠

    private func loadMacSleep() async {
        guard app.user?.isAdmin == true else { return }
        macSleep = try? await app.client.get("mac-sleep", as: JSONValue.self)
    }
    private func setMacSleep(_ on: Bool) async {
        macSleepBusy = true
        defer { macSleepBusy = false }
        do {
            macSleep = try await app.client.call("PUT", "mac-sleep", json: JSONBody(["on": on]))
            app.say(on ? L.t("已開啟：蓋上螢幕也不會睡眠", "On: the Mac stays awake with its lid closed") : L.t("已關閉：蓋上螢幕會照常睡眠", "Off: the Mac sleeps when its lid is closed"))
        } catch {
            confirm = ConfirmRequest(title: "CC Agent", text: (error as? APIError)?.code == "not-allowed" ? L.t("還沒加權限設定，請先照「設定方式」加上。", "The permission rule is not there yet; add it as How to set up shows.") : L.t("Mac 沒有套用這個設定。", "The Mac did not take the setting."))
            await loadMacSleep()
        }
    }
    private func macSleepFooter(_ m: JSONValue) -> String {
        if m["allowed"]?.bool != true { return L.t("要先在這台 Mac 加一條權限設定，才能從這裡切換。", "Add one permission rule on this Mac first; then it can be switched from here.") }
        let now = m["on"]?.bool.map { $0 ? L.t("目前：開", "Now: on") : L.t("目前：關", "Now: off") } ?? L.t("目前狀態讀不到", "State unknown")
        return L.t("開著時蓋上螢幕，電腦、網路和 agent 都照常運作；放進背包會發燙、耗電，用完記得關。", "On, the Mac, its network and the agents keep running with the lid closed; in a bag it gets hot and drains the battery, so turn it off afterwards.") + " " + now
    }

    /// Group chats, or the admin's pages, as a tab of their own, for every admin.
    private func saveTab(_ key: String, _ on: Bool) async {
        do {
            // This page goes on where it is, in the tab it is in then: that tab makes it anew, and so
            // does another bar (the sixth tab coming or going).
            let at = offset
            app.adminScroll = at
            try await save([key: on], unless: { (key == "groupsTab" ? app.groupsTab : app.adminTab) == on })
            try? await Task.sleep(for: .seconds(1))
            if app.adminScroll == at { app.adminScroll = nil }  // not the next switch's
        } catch { app.adminScroll = nil; confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    /// PATCH /preferences; the reply is the whole set again. Nil, with nothing taken, said or
    /// thrown: another server or another person meanwhile (`asked` is where it began), or the
    /// save before it had already left things so (`unless`).
    @discardableResult
    private func save(_ patch: [String: Any], asked: AppState.Asked? = nil, quiet: Bool = false, unless there: () -> Bool = { false }) async throws -> JSONValue? {
        let asked = asked ?? app.askSettings()
        do {
            return try await app.settingsTurn {
                guard app.holds(asked), !there() else { return nil }
                let r: JSONValue = try await asked.seat.client.call("PATCH", "preferences", json: JSONBody(patch), still: app.still(asked))
                guard app.holds(asked) else { return nil }
                if r.object != nil, r["compactThreshold"] != nil || r["handoff"] != nil { app.takePrefs(r) } else {
                    await load()
                    guard app.holds(asked) else { return nil }
                }
                if patch["terminalTheme"] != nil { app.terminalThemeTick &+= 1 }
                if !quiet { app.say(L.t("設定已儲存。", "Settings saved.")) }
                return r
            }
        } catch { if app.holds(asked) { throw error }; return nil }
    }

    private func saveSimple(_ patch: [String: Any], asked: AppState.Asked? = nil, unless there: () -> Bool = { false }) async {
        do { try await save(patch, asked: asked, unless: there) } catch { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    private func saveShellTabs(_ on: Bool) async {
        do {
            guard let r = try await save(["shellTabs": on], quiet: true) else { return }
            // A warning in place of the saved words.
            if let w = r["shellTabsWarning"]?.string { confirm = ConfirmRequest(title: "CC Agent", text: hostMessage(w)) } else { app.say(L.t("設定已儲存。", "Settings saved.")) }
        } catch { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    private func saveAutoCompact(_ v: String) async {
        let next: Int? = v == "default" ? nil : Int(v)
        guard next != autoCompact else { return }
        do {
            let asked = app.askSettings()
            guard let r = try await save(["autoCompact": next.map { $0 as Any } ?? NSNull()], asked: asked) else { return }
            offerApply(L.t("自動壓縮時機", "Auto-compact timing"), r["autoCompactPending"], "preferences/auto-compact-apply", asked)
        } catch { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    /// Shortening the days says first which deleted agents the next sweep would purge.
    private func saveRetention(_ v: String) async {
        let days: Int? = v == "never" ? nil : Int(v)
        guard days != archiveDays else { return }
        // The days are for the server they were picked on.
        let asked = app.askSettings()
        if let days {
            struct R: Decodable { @Lenient var agents: [JSONValue]? }
            // Not known which would go: nothing is saved (AdminPage.vue saveRetention).
            let deleted: [JSONValue]
            do { deleted = try await asked.seat.client.get("archived-agents", as: R.self).agents ?? [] }
            catch { if app.holds(asked) { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }; return }
            guard app.holds(asked) else { return }
            let cut = Date().addingTimeInterval(-Double(days) * 86400)
            let due = deleted.filter { $0["keep"]?.bool != true && (ISO.date($0["archivedAt"]?.string) ?? .distantFuture) <= cut }
            if !due.isEmpty {
                confirm = ConfirmRequest(title: Self.retentionLabel(days), text: due.compactMap { $0["title"]?.string }.joined(separator: "、") + "\n" + L.t("這些已刪除的 Agent 超過天數，6 小時內會被永久刪除，在平台上建立的連 session 一起清掉。", "These deleted agents are past that and will be purged within six hours, sessions included for those made here."), action: L.t("好", "OK")) {
                    Task { await saveSimple(["archiveRetentionDays": days], asked: asked) }
                }
                return
            }
        }
        await saveSimple(["archiveRetentionDays": days.map { $0 as Any } ?? NSNull()], asked: asked)
    }

    /// The running agents that take a setting only when they start again: listed, and
    /// restarted only on 現在套用.
    private func offerApply(_ title: String, _ pending: JSONValue?, _ endpoint: String, _ asked: AppState.Asked) {
        let list = pending?.array ?? []
        guard !list.isEmpty else { return }
        let names = list.map { ($0["title"]?.string ?? "") + ($0["busy"]?.bool == true ? L.t("（工作中）", " (working)") : "") }.joined(separator: "、")
        let ids = list.compactMap { $0["id"]?.string }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard app.holds(asked) else { return }
            confirm = ConfirmRequest(title: title, text: "\(list.count) " + L.t("個 agent 要重新啟動才會套用：", "running agents take it when they start again: ") + names + "\n\n" + L.t("現在套用：閒著的馬上重新啟動，工作中的等這次回覆結束；稍後：各自下次啟動時套用。", "Apply now: idle ones start again at once, working ones once their reply ends. Later: each at its next start."), choices: [
                ConfirmChoice(label: L.t("稍後", "Later"), cancel: true) {},
                ConfirmChoice(label: L.t("現在套用", "Apply now")) { Task {
                    do {
                        let n: JSONValue = try await asked.seat.client.call("POST", endpoint, json: JSONBody(["ids": ids]), still: app.still(asked))
                        guard app.holds(asked) else { return }
                        app.say(L.t("已套用：", "Applied: ") + L.t("已重新啟動 ", "restarted ") + String(n["now"]?.int ?? 0) + "、" + L.t("回覆結束後 ", "after the reply ") + String(n["after-reply"]?.int ?? 0))
                    } catch { if app.holds(asked) { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) } }
                } },
            ])
        }
    }

    private func choose(_ at: CGPoint, _ options: [(String, String)], _ selected: String, pick: @escaping (String) -> Void) {
        app.glassMenu = .choose(at: at, options.map { (value: $0.0, label: $0.1) }, selected: selected, pick: pick)
    }
}

/// The admin's Claude use (usage.js + UsageMeters.vue in the Admin tab): the
/// 5-hour window above the week, then each model's weekly limit; read when shown, every five minutes, when the app
/// comes back to the front, and asked fresh on a pull. An error or numbers kept while
/// Anthropic asks to wait say so.
struct AdminUsage: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var phase
    var freshTick = 0
    private var claude: JSONValue? { app.adminUsage }
    var body: some View {
        // No title over nothing (AdminPage.vue usageGroups).
        Group {
            if claude?.object != nil {
                SSection(title: L.t("用量", "Usage"), first: true) {
                    group("Claude", "claude", claude)
                }
            } else { Color.clear.frame(height: 0) }
        }
        .task {
            while !Task.isCancelled {
                await load(fresh: false)
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .onChange(of: freshTick) { _, _ in Task { await load(fresh: true) } }
        .onChange(of: phase) { _, p in if p == .active { Task { await load(fresh: false) } } }
    }
    private func load(fresh: Bool) async {
        let q: [String: String?] = fresh ? ["fresh": "1"] : [:]
        let asked = app.thisSignIn
        if let c = try? await asked.seat.client.call("GET", "claude-usage", query: q, still: app.still(asked)), app.holds(asked) { app.adminUsage = c }
    }
    // Each limit its own list row, the source's logo in the icon column (UsageMeters.vue list):
    // a 12 label and 已用 n% over a 6 bar, the reset time in 11 under it.
    @ViewBuilder private func group(_ name: String, _ key: String, _ u: JSONValue?) -> some View {
        let logo = "src-anthropic"
        if let u {
            if let e = u["error"]?.string {
                row(logo, name) { Text(UsageText.error(e, key)).font(.system(size: 12)).foregroundStyle(DP.grey) }
            } else {
                let stale = { (w: JSONValue?) in UsageText.stale(u, w, key) }
                meter(logo, name, L.t("5 小時額度", "5-hour limit"), u["fiveHour"], stale: stale(u["fiveHour"]), share: 0)
                let share = min(u["sevenDay"]?["percent"]?.double ?? 0, u["session"]?["share"]?.double ?? 0)
                meter(logo, name, L.t("每週額度", "Weekly limit"), u["sevenDay"], stale: stale(u["sevenDay"]), share: share)
                // Each model's own weekly limit, which only this page shows.
                ForEach(Array((u["models"]?.array ?? []).enumerated()), id: \.offset) { _, m in
                    let model = m["name"]?.string ?? ""
                    meter(logo, name, L.t("\(model) 每週額度", "\(model) weekly limit"), m, stale: stale(m), share: 0)
                }
            }
        }
    }
    private func row<C: View>(_ logo: String, _ name: String, @ViewBuilder _ main: () -> C) -> some View {
        HStack(spacing: 16) {
            Image(logo).resizable().scaledToFit().frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityLabel(name)
            main().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 16).padding(.trailing, 16).padding(.vertical, 10)
        .frame(minHeight: 44)
        .dpCard(DP.radiusCard)
    }
    @ViewBuilder private func meter(_ logo: String, _ name: String, _ label: String, _ m: JSONValue?, stale: String, share: Double) -> some View {
        if let m, let pct = m["percent"]?.double {
            row(logo, name) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(label)
                        Spacer()
                        Text(L.t("已用 \(Int(pct))%", "\(Int(pct))% used")).monospacedDigit()
                    }
                    .font(.system(size: 12)).foregroundStyle(DP.grey).frame(minHeight: 16.8)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(red: 120/255, green: 120/255, blue: 128/255).opacity(0.24))
                            Capsule().fill(UsageLevel.color(pct)).frame(width: g.size.width * min(1, pct / 100))
                            // The current 5-hour window's share of the week, at the end of what is used.
                            if share > 0 {
                                Capsule().fill(Color.white.opacity(0.5)).frame(width: g.size.width * min(1, share / 100))
                                    .offset(x: g.size.width * max(0, min(1, pct / 100) - min(1, share / 100)))
                            }
                        }
                    }
                    .frame(height: 6).padding(.top, 4)
                    .accessibilityElement().accessibilityLabel(name + " " + label).accessibilityValue("\(Int(pct))%")
                    if let r = m["resetsAt"]?.string {
                        Text(L.t("\(UsageText.when(r)) 重置", "Resets \(UsageText.when(r))") + (share > 0 ? " · " + L.t("這 5 小時約 \(Int(share.rounded()))%", "this 5 hours ≈\(Int(share.rounded()))%") : ""))
                            .font(.system(size: 11)).foregroundStyle(DP.grey).frame(minHeight: 15.4).padding(.top, 3)
                    }
                    if !stale.isEmpty { Text(stale).font(.system(size: 11)).foregroundStyle(DP.grey).frame(minHeight: 15.4).padding(.top, 3) }
                }
            }
        }
    }
}

/// subagentDialog.js editSubagents for the Admin page: model, lock and effort.
struct SubagentSheet: View {
    var title: String
    var text: String
    var value: JSONValue
    /// The admin's Claude models (preferences.claudeModels).
    var models: [String]
    /// One agent's (Agent Profile): whether it follows the admin page; nil on the admin page.
    var follows: Bool? = nil
    var okText: String = L.t("保存", "Save")
    /// nil: follow the admin page.
    var save: ([String: Any]?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var follow = false
    @State private var model = ""
    @State private var lock = false
    @State private var effort = ""
    @State private var error: String?
    @State private var busy = false
    private let efforts = ["low", "medium", "high", "xhigh", "max"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(text).font(.system(size: 13)).lineSpacing(2).foregroundStyle(DP.text2).padding(.horizontal, DP.hInset).padding(.top, 10)
                    SSection(title: nil) {
                        if follows != nil {
                            SRow(title: L.t("設定來源", "Setting"), after: follow ? L.t("跟隨管理設定", "Follow the Admin setting") : L.t("自己設定", "Its own")) { at in
                                pick(at, [("follow", L.t("跟隨管理設定", "Follow the Admin setting")), ("own", L.t("自己設定", "Its own"))], follow ? "follow" : "own") { follow = $0 == "follow" }
                            }
                        }
                        SRow(title: L.t("模型", "Model"), after: model.isEmpty ? L.t("不指定", "Not set") : ModelNames.label(model)) { at in
                            pick(at, [("", L.t("不指定", "Not set"))] + (model.isEmpty || models.contains(model) ? models : [model] + models).map { ($0, ModelNames.label($0)) }, model) { model = $0; if $0.isEmpty { lock = false } }
                        }
                        .disabled(follow).opacity(follow ? 0.55 : 1)
                        SToggleRow(title: L.t("鎖定模型", "Lock the model"), footer: L.t("打開後 agent 不能另外換模型，所有子代理都用同一個模型。", "When on, the agent cannot pick another model: every subagent uses this one."), isOn: lock, enabled: !model.isEmpty && !follow) { lock = $0 }
                        SRow(title: "Effort", footer: L.t("agent 仍可能為某一次另外調整 Effort。", "The agent may still pick another effort for one subagent."), after: effort.isEmpty ? L.t("不指定", "Not set") : (ModelNames.efforts[effort] ?? effort)) { at in
                            pick(at, [("", L.t("不指定", "Not set"))] + efforts.map { ($0, ModelNames.efforts[$0] ?? $0) }, effort) { effort = $0 }
                        }
                        .disabled(follow).opacity(follow ? 0.55 : 1)
                    }
                    if let error { Text(error).font(.system(size: 14)).foregroundStyle(DP.red).padding(.horizontal, DP.hInset).padding(.top, 12) }
                }
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("取消", "Cancel")) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(okText) {
                        busy = true
                        Task {
                            do { try await save(follow ? nil : ["model": model, "lock": !model.isEmpty && lock, "effort": effort]); dismiss() }
                            catch { self.error = errorText(error) }
                            busy = false
                        }
                    }.disabled(busy)
                }
            }
            .overlay { if app.glassMenu != nil { GlassMenuLayer(menu: Bindable(app).glassMenu) } }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
        .onAppear { follow = follows == true; model = value["model"]?.string ?? ""; lock = value["lock"]?.bool == true; effort = value["effort"]?.string ?? "" }
    }
    @Environment(AppState.self) private var app
    private func pick(_ at: CGPoint, _ options: [(String, String)], _ selected: String, _ done: @escaping (String) -> Void) {
        app.glassMenu = .choose(at: at, options.map { (value: $0.0, label: $0.1) }, selected: selected, pick: done)
    }
}

/// The wrap-up check's words (AdminPage editWrapUpText): empty goes back to the built-in.
struct WrapUpTextSheet: View {
    var text: String
    var save: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text(L.t("送給 Agent 的檢查內容；留空會用回內建的內容。", "What the agent is asked; leave it empty to use the built-in text.")).font(.system(size: 13)).foregroundStyle(DP.text2)
                TextEditor(text: $draft).font(.system(size: 15)).scrollContentBackground(.hidden)
                    .padding(10).dpCard(16)
                    .accessibilityIdentifier("wrapUp.text")
                if let error { Text(error).font(.system(size: 14)).foregroundStyle(DP.red) }
            }
            .padding(DP.hInset)
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(L.t("收尾檢查內容", "Wrap-up check text")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("取消", "Cancel")) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("保存", "Save")) { Task { do { try await save(draft); dismiss() } catch { self.error = errorText(error) } } }
                }
            }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
        .onAppear { draft = text }
    }
}

/// AdminPage.vue openMacSleepSetup: the line that adds the sudoers rule and the one that takes
/// it back; 重新檢查 asks the Mac again.
struct MacSleepSheet: View {
    var state: JSONValue?
    var recheck: () async -> Void
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                        Text(L.t("在這台 Mac 打開終端機，貼上下面這行，輸入你的登入密碼。它只允許你這個帳號不用密碼執行「pmset -a disablesleep 1」和「0」這兩條指令，其他 sudo 不受影響。", "On this Mac, open Terminal, paste the line below and type your login password. It lets your account run only pmset -a disablesleep 1 and 0 without a password; nothing else about sudo changes."))
                        command(state?["install"]?.string ?? "")
                        copy(L.t("複製指令", "Copy command"), state?["install"]?.string ?? "")
                        Text(L.t("要撤銷時執行：", "To take it back, run:")).padding(.top, 6)
                        command(state?["uninstall"]?.string ?? "")
                }
                .font(.system(size: 15)).foregroundStyle(DP.text)
                .padding(.horizontal, DP.hInset).padding(.top, 20)
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(L.t("蓋上螢幕不睡眠", "Stay awake with the lid closed")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close")) }
                ToolbarItem(placement: .topBarTrailing) { Button(L.t("重新檢查", "Check again")) { Task { await recheck(); dismiss() } } }
            }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
    }
    private func command(_ s: String) -> some View {
        Text(s).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).foregroundStyle(DP.text)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).dpCard(12)
    }
    private func copy(_ label: String, _ s: String) -> some View {
        Button(label) { UIPasteboard.general.string = s; app.say(L.t("已複製", "Copied")) }.font(.system(size: 15))
    }
}
