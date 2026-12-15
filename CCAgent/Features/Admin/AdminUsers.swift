import SwiftUI

// UsersPage.vue (管理使用者) and UserEditPage.vue (one account), with users-store.js and
// adminAgain.js. The user editor is pushed with UserRoute inside the Admin tab's stack.

struct UserRoute: Hashable { let id: String }

/// One row of GET /auth/users.
struct AdminUserEntry: Identifiable, Hashable {
    let id: String
    let username: String
    let name: String
    let role: String
    let status: String
    let online: Bool
    let twoStep: Bool
    init(_ v: JSONValue) {
        id = v["id"]?.string ?? ""
        username = v["username"]?.string ?? ""
        name = v["name"]?.string ?? v["username"]?.string ?? ""
        role = v["role"]?.string ?? "user"
        status = v["lifecycleStatus"]?.string ?? "active"
        online = v["online"]?.bool == true
        twoStep = v["twoStep"]?.bool == true
    }
}

/// users-store.js: the list the Users page loads and the editor looks entries up in.
@MainActor @Observable
final class AdminUsersStore {
    var users: [AdminUserEntry] = []
    var loading = false
    /// Which saved order the list was loaded in, sent back with a new one.
    var orderVersion = ""

    func load(_ app: AppState) async throws {
        loading = true
        defer { loading = false }
        let r: JSONValue = try await app.client.get("auth/users", timeout: 20)
        users = (r["users"]?.array ?? []).map(AdminUserEntry.init)
        orderVersion = r["orderVersion"]?.string ?? ""
    }

    func find(_ id: String) -> AdminUserEntry? { users.first { $0.id == id } }
}

enum UsersText {
    static func lifecycle(_ s: String) -> String {
        switch s {
        case "active": return L.t("已啟用", "Enabled")
        case "disabled": return L.t("已停用", "Disabled")
        case "deleted_tombstone": return L.t("已刪除", "Deleted")
        default: return L.t("未知", "Unknown")
        }
    }
    static var manageUsers: String { L.t("管理使用者", "Manage Users") }
    static var saved: String { L.t("設定已儲存。", "Settings saved.") }
    static var failed: String { L.t("設定儲存失敗。", "Could not save settings.") }

    /// adminAgain.js adminProblem.
    static func adminProblem(_ e: Error) -> String? {
        guard let a = e as? APIError else { return nil }
        switch a.code {
        case "NEED_CODE": return L.t("你的帳號已開啟兩步驟驗證，請重新整理頁面後再試一次", "Two-step sign-in is on for your account: reload the page and try again")
        case "CODES_SPENT": return L.t("今天驗證碼輸錯太多次，今天不再接受驗證器的碼，請改用備用碼", "Too many wrong codes today: no authenticator code is taken until tomorrow. Use a recovery code.")
        default: break
        }
        if a.status == 429 { return L.t("嘗試次數過多，請稍後再試。", "Too many attempts. Please try again later.") }
        switch a.code {
        case "WRONG_PASSWORD": return L.t("密碼不正確", "Wrong password")
        case "WRONG_CODE": return L.t("驗證碼不正確", "That code is not right")
        case "PASSKEY_REFUSED": return L.t("通行密鑰沒有通過，請再試一次或改用密碼", "The passkey was not accepted; try again or use your password")
        default: return nil
        }
    }

    static func lifecycleError(_ e: Error) -> String {
        if (e as? APIError)?.code == "USER_HAS_ACTIVE_SCHEDULE" { return L.t("請先暫停這位使用者的 Claude 對話，才能刪除帳號。", "Pause this user’s Claude conversations before deleting the account.") }
        let m = errorText(e)
        return m.isEmpty ? failed : m
    }

    /// The JSON a refusal carried (err.data in the PWA).
    static func data(_ e: Error) -> JSONValue? {
        guard let d = (e as? APIError)?.body else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: d)
    }
}

// MARK: - The list

struct UsersView: View {
    @Environment(AppState.self) private var app
    @State private var store = AdminUsersStore()
    @State private var editing = false
    @State private var ordering = false
    @State private var prompt: PromptRequest?
    @State private var confirm: ConfirmRequest?

    var body: some View {
        Group {
            if editing { orderList } else { plainList }
        }
        .background(DP.page.ignoresSafeArea())
        .navigationTitle(UsersText.manageUsers)
        .toolbarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if store.users.count > 1 {
                    Button(editing ? "Done" : "Edit") { toggleEditing() }
                        .disabled(ordering)
                        .accessibilityHint(L.t("拖曳調整順序", "Drag to reorder"))
                }
            }
            // Two glass buttons, as the PWA's navbar draws Edit and + apart.
            if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
            ToolbarItem(placement: .topBarTrailing) {
                if !editing {
                    Button { addUser() } label: { F7("plus") }.buttonStyle(NavFaceStyle())
                        .accessibilityLabel(L.t("新增使用者", "Add User"))
                }
            }.ownFace()
        }
        .refreshable { await load() }
        // Presence is polled every 10 s while the page is on screen, never while dragging.
        .task {
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { break }
                if !editing { try? await store.load(app) }
            }
        }
        .onDisappear { editing = false }
        .navigationDestination(for: UserRoute.self) { r in UserEditView(userId: r.id, store: store) }
        .promptDialog($prompt)
        .confirmDialog($confirm)
    }

    private var intro: some View {
        SBlockFooter(text: L.t("管理帳號存取權。停用後可以恢復；刪除後只保留歷史辨識資料。", "Manage account access. Disabled users can be restored; deleted users remain as history-only records."))
    }

    private var plainList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                intro
                if store.loading && store.users.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 72)
                } else {
                    VStack(spacing: 10) {
                        ForEach(store.users) { u in row(u) }
                    }
                    .padding(.horizontal, 25).padding(.top, 20)
                }
            }
            .padding(.bottom, 40)
        }
    }

    /// Edit puts the accounts in order by drag, as the Agents list's Edit does.
    private var orderList: some View {
        List {
            intro.plainRow(leading: 0, trailing: 0, top: 0, bottom: 10)
            ForEach(store.users) { u in row(u).plainRow(leading: 25, trailing: 25, top: 5, bottom: 5) }
                .onMove(perform: ordering ? nil : { from, to in move(from, to) })
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
    }

    private func row(_ u: AdminUserEntry) -> some View {
        HStack(spacing: 0) {
            UserAvatar(user: u).padding(.trailing, 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(u.name).font(.system(size: 17)).foregroundStyle(DP.text).lineLimit(1)
                Text(footer(u)).font(.system(size: 12)).foregroundStyle(DP.text3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if !editing {
                NavigationLink(value: UserRoute(id: u.id)) {
                    F7("gear_alt_fill", size: 24).foregroundStyle(DP.text).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(u.name)
                .accessibilityIdentifier("users.open." + u.username)
            }
        }
        .padding(.leading, 16).padding(.trailing, editing ? 16 : 6).padding(.vertical, 10)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        // In Edit the card runs under the list's drag handle, as the PWA's sortable row does.
        .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.card)
            .padding(.trailing, editing ? -36 : 0))
    }

    private func footer(_ u: AdminUserEntry) -> String {
        "\(u.username) · \(u.role) · \(UsersText.lifecycle(u.status))" + (u.id == app.user?.id ? " · " + L.t("本人", "you") : "")
    }

    private func load() async {
        do { try await store.load(app) } catch { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error)) }
    }

    private func toggleEditing() {
        if ordering { return }
        withAnimation { editing.toggle() }
        if !editing { Task { await load() } }
    }

    private func move(_ from: IndexSet, _ to: Int) {
        guard !ordering else { return }
        var next = store.users
        next.move(fromOffsets: from, toOffset: to)
        guard next.map(\.id) != store.users.map(\.id) else { return }
        store.users = next
        ordering = true
        Task {
            do {
                let r: JSONValue = try await app.client.call("PUT", "auth/users/order", json: JSONBody(["ids": next.map(\.id), "version": store.orderVersion]))
                store.orderVersion = r["orderVersion"]?.string ?? ""
            } catch {
                // users-store.js orderProblem.
                let text = (error as? APIError)?.code == "USER_ORDER_STALE" ? L.t("清單剛剛變了，已重新載入，請再排一次。", "The list changed meanwhile and was reloaded; please order it again.") : errorText(error)
                confirm = ConfirmRequest(title: "CC Agent", text: text.isEmpty ? UsersText.failed : text)
                await load()
            }
            ordering = false
        }
    }

    // Two steps (username, then password), each checked here first; a refused step opens
    // again so the admin keeps typing.
    private func addUser() {
        prompt = PromptRequest(title: L.t("新增使用者", "Add User"), text: L.t("新帳號的使用者名稱", "Username for the new account")) { v in
            let name = v.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                later { confirm = ConfirmRequest(title: "CC Agent", text: L.t("請輸入使用者名稱。", "Please enter a username."), ok: { later { addUser() } }) }
                return
            }
            later { askPassword(name) }
        }
    }

    private func askPassword(_ name: String) {
        prompt = PromptRequest(title: L.t("新增使用者", "Add User"), text: L.t("密碼（至少 8 個字元）", "Password (at least 8 characters)"), secure: true) { password in
            guard password.count >= 8 else {
                later { confirm = ConfirmRequest(title: "CC Agent", text: L.t("密碼至少需要 8 個字元。", "The password needs at least 8 characters."), ok: { later { askPassword(name) } }) }
                return
            }
            Task {
                do {
                    try await app.client.call("POST", "auth/users", json: JSONBody(["username": name, "password": password]))
                    app.say(L.t("使用者已建立。", "User created."))
                    await load()
                } catch {
                    let m = errorText(error)
                    confirm = ConfirmRequest(title: "CC Agent", text: m.isEmpty ? UsersText.failed : m)
                }
            }
        }
    }
}

/// A dialog opened from another dialog's button waits for that one to close.
@MainActor fileprivate func later(_ f: @escaping @MainActor () -> Void) {
    Task { @MainActor in try? await Task.sleep(for: .milliseconds(400)); f() }
}

/// The 45 pt round tile: a star for an admin, a person otherwise, the presence dot on its corner.
private struct UserAvatar: View {
    let user: AdminUserEntry
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 45 * 0.38, style: .continuous)
        F7(user.role == "admin" ? "star_fill" : "person_fill", size: 22)
            .foregroundStyle(user.role == "admin" ? Color(hex: 0xFFCC00) : DP.text)
            .frame(width: 45, height: 45)
            .background(shape.fill(DP.card))
            .overlay(GlassRing(shape: shape))
            .overlay(alignment: .bottomTrailing) {
                Circle().fill(user.status == "active" && user.online ? DP.green : DP.grey)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(DP.page, lineWidth: 2).padding(-2))
                    .offset(x: 1, y: 1)
            }
            .opacity(user.status == "disabled" || user.status == "deleted_tombstone" ? 0.58 : 1)
            .accessibilityHidden(true)
    }
}

// MARK: - One user

struct UserEditView: View {
    let userId: String
    let store: AdminUsersStore
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var agents: [JSONValue] = []
    @State private var prompt: PromptRequest?
    @State private var confirm: ConfirmRequest?
    @State private var queue: [ConfirmRequest] = []
    @State private var accessEditing: UserAgentAccessDraft?

    private var user: AdminUserEntry? { store.find(userId) }
    private var isSelf: Bool { user?.id == app.user?.id }
    private var status: String { user?.status ?? "active" }
    private var canEdit: Bool { status != "deleted_tombstone" }
    private var canDisable: Bool { status == "active" && !isSelf }
    private var canEnable: Bool { status == "disabled" && !isSelf }
    private var canDelete: Bool { status != "deleted_tombstone" && !isSelf }
    private var canPurge: Bool { status == "deleted_tombstone" }

    var body: some View {
        SPage(title: user?.name ?? UsersText.manageUsers, large: false) {
            if let user {
                if canEdit { editRows(user) }
                if canEdit { agentRows }
                if !isSelf && (canDisable || canEnable || canDelete) {
                    SSection(title: nil) {
                        if canDisable { SRow(icon: "pause_circle", title: L.t("停用使用者", "Disable User")) { _ in disableUser() } }
                        if canEnable { SRow(icon: "play_circle", title: L.t("啟用使用者", "Enable User")) { _ in enableUser() } }
                        if canDelete { SRow(icon: "trash", title: L.t("刪除使用者", "Delete User"), tint: DP.red) { _ in removeUser() } }
                    }
                }
                if canPurge {
                    SSection(title: nil) {
                        SRow(icon: "xmark_octagon", title: L.t("永久移除", "Permanently Remove"), tint: DP.red) { _ in purgeUser() }
                    }
                }
            } else {
                Text(L.t("未知", "Unknown")).font(.system(size: 17)).foregroundStyle(DP.grey)
                    .frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        // Opened straight from a scope report, the list may not be loaded yet.
        .task {
            if user == nil { try? await store.load(app) }
            await loadAgents()
        }
        .promptDialog($prompt)
        .confirmDialog($confirm)
        .onChange(of: confirm?.id) { _, now in if now == nil { showNext() } }
        .onChange(of: prompt?.id) { _, now in if now == nil && confirm == nil { showNext() } }
        .pushSheet(item: $accessEditing) { d in
            UserAgentAccessSheet(draft: d, opened: d, allowFull: user?.role == "admin") { saved in await saveAccess(saved) }
        }
    }

    private func editRows(_ user: AdminUserEntry) -> some View {
        SSection(title: nil, first: true) {
            SRow(icon: "textformat", title: L.t("修改顯示名稱", "Change Display Name")) { _ in changeDisplayName() }
            SRow(icon: "at", title: L.t("修改登入帳號", "Change User Name")) { _ in changeUserName() }
            SRow(icon: "star", title: L.t("變更角色", "Change Role"), after: user.role) { at in
                app.glassMenu = .choose(at: at, [(value: "admin", label: "admin"), (value: "user", label: "user")], selected: user.role) { changeRole($0) }
            }
            // One's own password is changed on the change-password page, with the old one.
            if !isSelf { SRow(icon: "lock_rotation", title: L.t("重設密碼", "Reset Password")) { _ in resetPassword() } }
            // For someone whose authenticator and recovery codes are gone.
            if user.twoStep && !isSelf { SRow(icon: "lock_shield", title: L.t("重設兩步驟驗證", "Reset two-step sign-in")) { _ in resetTwoStep() } }
        }
    }

    // This person's agents: an admin sets their scope and deletes them here.
    private var agentRows: some View {
        SSection(title: L.t("這個使用者的 Agent", "This user's agents")) {
            ForEach(agents, id: \.self) { c in
                let title = c["title"]?.string ?? ""
                SRow(icon: "bubble_left", title: title, after: phaseLabel(c["phase"]?.string), tap: { _ in accessEditing = UserAgentAccessDraft(c) }) {
                    ListChevron().padding(.leading, 12)
                    Button { archiveAgent(c) } label: {
                        F7("trash", size: 22).foregroundStyle(DP.red).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
                    .accessibilityLabel(L.t("刪除 Agent", "Delete agent") + " " + title)
                }
            }
            if agents.isEmpty { SRow(title: L.t("還沒有 Agent", "No agents yet")) }
        }
    }

    private func phaseLabel(_ p: String?) -> String {
        switch p {
        case "ready": return L.t("在線", "Online")
        case "stopped": return L.t("已暫停", "Paused")
        case "error": return L.t("需要重新連線", "Reconnection required")
        case "starting": return L.t("啟動中", "Starting")
        case "busy": return L.t("處理中", "Processing")
        default: return p ?? ""
        }
    }

    // MARK: dialogs

    private func alert(_ text: String, title: String = "CC Agent", then: (() -> Void)? = nil) { show(ConfirmRequest(title: title, text: text, ok: then)) }
    /// One dialog at a time, as the PWA stacks them: the next shows when this one closes.
    private func show(_ r: ConfirmRequest) {
        later { if confirm == nil && prompt == nil { confirm = r } else { queue.append(r) } }
    }
    private func showNext() {
        guard !queue.isEmpty else { return }
        let r = queue.removeFirst()
        later { confirm = r }
    }
    private func ask(_ p: PromptRequest) { later { prompt = p } }

    /// adminAgain.js: the acting admin's own password again, and the code when their
    /// two-step is on. (The PWA offers a passkey first when the account has one; the
    /// password is always accepted.)
    private func adminAgain(_ title: String, _ text: String = L.t("請輸入你自己的密碼確認。", "Enter your own password to confirm."), then: @escaping ([String: Any]) -> Void) {
        ask(PromptRequest(title: title, text: text, secure: true) { password in
            guard !password.isEmpty else { return }
            guard app.user?.twoStep == true else { then(["adminPassword": password]); return }
            ask(PromptRequest(title: title, text: L.t("請輸入你的驗證碼或備用碼。", "Enter your code or a recovery code.")) { code in
                let c = code.trimmingCharacters(in: .whitespaces)
                if !c.isEmpty { then(["adminPassword": password, "adminCode": c]) }
            })
        })
    }

    // MARK: agents

    private func loadAgents() async {
        if let r: JSONValue = try? await app.client.get("agent-admin/users/\(userId)/agents") { agents = r["conversations"]?.array ?? [] }
    }

    private func saveAccess(_ d: UserAgentAccessDraft) async -> Bool {
        do {
            let r: JSONValue = try await app.client.call("PUT", "agent-admin/users/\(userId)/agents/\(d.id)/access", json: JSONBody(["access": d.access]))
            agents = r["conversations"]?.array ?? []
            app.say(L.t("範圍已保存，執行中的 Agent 會重新連線", "Access saved; a running agent reconnects"))
            return true
        } catch {
            alert(errorText(error))
            return false
        }
    }

    private func archiveAgent(_ c: JSONValue) {
        guard let id = c["id"]?.string else { return }
        confirm = ConfirmRequest(title: L.t("刪除 Agent", "Delete agent"), text: L.t("停止這個 Agent 並從這位使用者的清單移除？它的紀錄會留在這台電腦上，直到依保留設定清除。", "Stop this agent and remove it from this user's list? Its record stays on this machine until the retention setting clears it."), action: L.t("好", "OK")) {
            Task {
                do {
                    let r: JSONValue = try await app.client.call("POST", "agent-admin/users/\(userId)/agents/\(id)/archive", json: JSONBody([:]))
                    agents = r["conversations"]?.array ?? []
                    app.say(L.t("已刪除 Agent", "Agent deleted"))
                } catch { alert(errorText(error)) }
            }
        }
    }

    /// Agents a disable or delete could not stop, named so the admin stops them by hand.
    private func agentsLeft(_ data: JSONValue?, then: (() -> Void)? = nil) {
        let names = (data?["agentsNotStopped"]?.array ?? []).compactMap { $0["title"]?.string ?? $0["id"]?.string }.filter { !$0.isEmpty }
        let unchecked = data?["agentsStopUnchecked"].map { $0.bool ?? !$0.isNull } ?? false
        guard !names.isEmpty || unchecked else { then?(); return }
        Task { await loadAgents() }
        alert(names.isEmpty ? L.t("無法確認這個帳號的 Agent 都已停止，請檢查並手動停止。", "Could not confirm that this account's agents all stopped. Check them and stop them by hand.") : L.t("這些 Agent 沒有停下來，請手動停止：", "These agents did not stop. Stop them by hand:") + "\n" + names.joined(separator: "\n"),
              title: L.t("Agent 沒有全部停止", "Not every agent stopped"), then: then)
    }

    // MARK: account changes

    private var path: String { "auth/users/\(userId)" }

    private func reload() async { try? await store.load(app) }

    private func updateUser(_ patch: [String: Any], _ ok: String) async {
        do {
            try await app.client.call("PUT", path, json: JSONBody(patch))
            try await store.load(app)
            app.say(ok)
        } catch {
            alert(errorText(error))
            await reload()
            agentsLeft(UsersText.data(error))
        }
    }

    /// A call made with the admin's password again; a refusal that says the clean-up was
    /// incomplete has changed the account all the same, so the list is read either way.
    private func adminDo(_ ok: String, _ call: @escaping () async throws -> JSONValue) {
        Task {
            do {
                let done = try await call()
                await reload()
                app.say(ok)
                agentsLeft(done)
            } catch {
                alert(UsersText.adminProblem(error) ?? UsersText.lifecycleError(error))
                await reload()
                agentsLeft(UsersText.data(error))
            }
        }
    }

    private func changeDisplayName() {
        prompt = PromptRequest(title: "CC Agent", text: L.t("修改顯示名稱", "Change Display Name"), value: user?.name ?? "") { v in
            let name = v.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            Task { await updateUser(["name": name], UsersText.saved) }
        }
    }

    private func changeUserName() {
        let title = L.t("修改登入帳號", "Change User Name")
        prompt = PromptRequest(title: title, text: L.t("新的登入帳號名稱", "New username (used to sign in)"), value: user?.username ?? "") { v in
            let username = v.trimmingCharacters(in: .whitespaces)
            guard !username.isEmpty else { return }
            // An administrator's name is changed with the acting admin's own password again.
            if user?.role != "admin" || username == user?.username { Task { await updateUser(["username": username], UsersText.saved) }; return }
            adminAgain(title) { again in
                adminDo(UsersText.saved) { try await app.client.call("PUT", path, json: JSONBody(again.merging(["username": username]) { $1 })) }
            }
        }
    }

    private func changeRole(_ role: String) {
        guard let user, role != user.role else { return }
        // Taking another administrator down is confirmed the same way.
        if role != "admin" && user.role == "admin" && !isSelf {
            adminAgain(L.t("取消管理員", "Remove administrator"), L.t("把這個管理員改成一般使用者，請輸入你自己的密碼確認。", "This administrator becomes an ordinary user. Enter your own password to confirm.")) { again in grantAdmin(again.merging(["role": role]) { $1 }) }
            return
        }
        if role != "admin" { Task { await updateUser(["role": role], UsersText.saved) }; return }
        adminAgain(L.t("設為管理員", "Make administrator"), L.t("把這個帳號設為管理員，請輸入你自己的密碼確認。", "To make this account an administrator, enter your own password.")) { again in grantAdmin(again.merging(["role": role]) { $1 }) }
    }

    private func grantAdmin(_ patch: [String: Any]) {
        Task {
            do {
                try await app.client.call("PUT", path, json: JSONBody(patch))
                try await store.load(app)
                app.say(UsersText.saved)
            } catch {
                alert(UsersText.adminProblem(error) ?? errorText(error))
                await reload()
                agentsLeft(UsersText.data(error))
            }
        }
    }

    private func resetPassword() {
        let title = L.t("重設密碼", "Reset Password")
        let name = user?.username ?? ""
        prompt = PromptRequest(title: title, text: L.t("幫 \(name) 設定新密碼（至少 8 個字元）", "New password for \(name) (at least 8 characters)"), secure: true) { password in
            guard !password.isEmpty else { return }
            // Anyone's password is reset with the acting admin's own password again.
            adminAgain(title) { again in
                adminDo(L.t("密碼已重設。", "Password reset.")) { try await app.client.call("POST", "\(path)/reset-password", json: JSONBody(again.merging(["newPassword": password]) { $1 })) }
            }
        }
    }

    private func resetTwoStep() {
        let title = L.t("重設兩步驟驗證", "Reset two-step sign-in")
        adminAgain(title, L.t("這個帳號之後只用密碼就能登入，直到本人重新開啟。請輸入你自己的密碼確認。", "This account will sign in with its password alone until its owner turns two-step sign-in on again. Enter your own password to confirm.")) { again in
            Task {
                do {
                    try await app.client.call("POST", "\(path)/reset-two-step", json: JSONBody(again))
                    try await store.load(app)
                    app.say(L.t("兩步驟驗證已重設", "Two-step sign-in reset"))
                } catch {
                    alert(UsersText.adminProblem(error) ?? errorText(error))
                    await reload()
                }
            }
        }
    }

    private func changeLifecycle(_ action: String, _ question: String, _ done: String) {
        confirm = ConfirmRequest(title: "CC Agent", text: question, action: L.t("好", "OK"), destructive: action == "disable") {
            // An administrator is disabled, or brought back, with the acting admin's own password again.
            if user?.role == "admin" {
                adminAgain(question) { again in
                    adminDo(done) { try await app.client.call("POST", "\(path)/\(action)", json: JSONBody(again.merging(["reason": "admin_\(action)"]) { $1 })) }
                }
                return
            }
            Task {
                do {
                    let r = try await app.client.call("POST", "\(path)/\(action)", json: JSONBody(["reason": "admin_\(action)"]))
                    try await store.load(app)
                    app.say(done)
                    agentsLeft(r)
                } catch {
                    alert(UsersText.lifecycleError(error))
                    await reload()
                    agentsLeft(UsersText.data(error))
                }
            }
        }
    }

    private func disableUser() {
        let n = user?.username ?? ""
        changeLifecycle("disable", L.t("確定停用 \(n)？所有已登入裝置與通知都會立即失效。", "Disable user \(n)? All signed-in devices and notifications will be revoked."), L.t("使用者已停用。", "User disabled."))
    }

    private func enableUser() {
        let n = user?.username ?? ""
        changeLifecycle("enable", L.t("確定重新啟用 \(n)？對方需要重新登入並重新開啟通知。", "Enable user \(n)? They must sign in and enable notifications again."), L.t("使用者已啟用。", "User enabled."))
    }

    private func removeUser() {
        let n = user?.username ?? ""
        let question = L.t("確定永久刪除 \(n)？登入憑證會移除，但會保留只供歷史辨識的紀錄。", "Permanently delete user \(n)? Login credentials will be removed, while a history-only record is retained.")
        let done = L.t("使用者已刪除。", "User deleted.")
        confirm = ConfirmRequest(title: "CC Agent", text: question, action: L.t("好", "OK")) {
            let remove: ([String: Any]?) -> Void = { again in
                Task {
                    do {
                        let r = try await app.client.call("DELETE", path, json: again.map { JSONBody($0) })
                        app.say(done)
                        await reload()
                        // The page goes once it is read: leaving first took the warning with it.
                        agentsLeft(r) { dismiss() }
                    } catch {
                        alert((again != nil ? UsersText.adminProblem(error) : nil) ?? UsersText.lifecycleError(error))
                        await reload()
                        agentsLeft(UsersText.data(error))
                    }
                }
            }
            // Deleting an administrator takes the acting admin's own password again.
            if user?.role == "admin" { adminAgain(question) { remove($0) } } else { remove(nil) }
        }
    }

    /// Irreversible, so it is asked twice; the account then leaves the list.
    private func purgeUser() {
        let n = user?.username ?? ""
        confirm = ConfirmRequest(title: "CC Agent", text: L.t("確定永久移除 \(n)？這會徹底刪除只供歷史辨識的紀錄：\(n) 會從清單上永久消失，且無法復原。", "Permanently remove \(n)? This deletes the history-only record for good: \(n) disappears from the list forever and cannot be restored."), action: L.t("好", "OK")) {
            show(ConfirmRequest(title: "CC Agent", text: L.t("此操作無法復原，確定永久移除 \(n)？", "This cannot be undone. Remove \(n) for good?"), action: L.t("好", "OK")) {
                let purge: ([String: Any]?) -> Void = { again in
                    Task {
                        do {
                            try await app.client.call("DELETE", "\(path)/purge", json: again.map { JSONBody($0) })
                            app.say(L.t("使用者已永久移除。", "User permanently removed."))
                            await reload()
                            dismiss()
                        } catch {
                            let m = UsersText.adminProblem(error) ?? errorText(error)
                            alert(m.isEmpty ? UsersText.failed : m)
                            await reload()
                        }
                    }
                }
                // What is left of an administrator goes with the acting admin's own password again.
                if user?.role == "admin" { adminAgain(L.t("永久移除", "Permanently Remove")) { purge($0) } } else { purge(nil) }
            })
        }
    }
}

// MARK: - An agent's access scope (AgentProfileFields with access-only)

/// The scope as the sheet edits it: one entry per line, as the PWA's text areas.
struct UserAgentAccessDraft: Identifiable, Equatable {
    let id: String
    let title: String
    var full: Bool
    var allow: String
    var exclude: String
    var domains: String
    var readOnly: String
    var unsandboxed: String
    var mcp: [String]
    let original: JSONValue

    init(_ c: JSONValue) {
        id = c["id"]?.string ?? ""
        title = c["title"]?.string ?? ""
        let a = c["access"] ?? .object([:])
        original = a
        func lines(_ k: String) -> String { (a[k]?.array ?? []).compactMap(\.string).joined(separator: "\n") }
        full = a["full"]?.bool == true
        allow = lines("allow"); exclude = lines("exclude"); domains = lines("domains"); readOnly = lines("readOnly")
        // A program outside the sandbox is "<program> <folder>", with " +args" when it takes arguments.
        unsandboxed = (a["unsandboxed"]?.array ?? []).map { e in
            if e.object != nil { return "\(e["program"]?.string ?? "") \(e["folder"]?.string ?? "")" + (e["args"]?.bool == true ? " +args" : "") }
            return e.string ?? ""
        }.joined(separator: "\n")
        mcp = (a["mcp"]?.array ?? []).compactMap(\.string)
    }

    static func entries(_ s: String) -> [String] { s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    /// What PUT …/access takes: the scope as it was, with the edited lists over it.
    var access: [String: Any] {
        var a: [String: Any] = original.object?.mapValues(\.any) ?? [:]
        a["allow"] = Self.entries(allow)
        a["exclude"] = Self.entries(exclude)
        a["domains"] = Self.entries(domains)
        let ro = Self.entries(readOnly)
        if ro.isEmpty { a.removeValue(forKey: "readOnly") } else { a["readOnly"] = ro }
        let programs: [Any] = Self.entries(unsandboxed).map { line in
            let w = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if w.count == 2 || (w.count == 3 && w[2] == "+args") {
                var e: [String: Any] = ["program": w[0], "folder": w[1]]
                if w.count == 3 { e["args"] = true }
                return e
            }
            return ["program": line]
        }
        if programs.isEmpty { a.removeValue(forKey: "unsandboxed") } else { a["unsandboxed"] = programs }
        if mcp.isEmpty { a.removeValue(forKey: "mcp") } else { a["mcp"] = mcp }
        // Off removes the key rather than storing false, as the server stores it.
        if full { a["full"] = true } else { a.removeValue(forKey: "full") }
        return a
    }

    /// For the unsaved-changes question: the scope as it would be saved.
    var shape: [String] { [String(full), Self.entries(allow).joined(separator: "\n"), Self.entries(exclude).joined(separator: "\n"), Self.entries(domains).joined(separator: "\n"), Self.entries(readOnly).joined(separator: "\n"), Self.entries(unsandboxed).joined(separator: "\n"), mcp.sorted().joined(separator: ",")] }
}

struct UserAgentAccessSheet: View {
    @State var draft: UserAgentAccessDraft
    let opened: UserAgentAccessDraft
    var allowFull: Bool
    var save: (UserAgentAccessDraft) async -> Bool
    private var dismiss = PanelDismiss()
    @Environment(AppState.self) private var app
    @State private var options: [JSONValue] = []
    @State private var saving = false
    @State private var confirm: ConfirmRequest?

    init(draft: UserAgentAccessDraft, opened: UserAgentAccessDraft, allowFull: Bool, save: @escaping (UserAgentAccessDraft) async -> Bool) {
        _draft = State(initialValue: draft); self.opened = opened; self.allowFull = allowFull; self.save = save
    }

    private var dirty: Bool { draft.shape != opened.shape }
    private var scoped: Bool { !(allowFull && draft.full) }

    /// This computer's MCP servers, plus any already chosen that it no longer lists.
    private var choices: [(name: String, label: String, kind: String)] {
        let listed = options.compactMap { o -> (name: String, label: String, kind: String)? in
            guard let n = o["name"]?.string else { return nil }
            return (n, o["label"]?.string ?? n, o["kind"]?.string ?? "")
        }
        return listed + draft.mcp.filter { n in !listed.contains { $0.name == n } }.map { ($0, $0, "") }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if allowFull {
                        SSection(title: nil, first: true) {
                            SRow(title: L.t("完整權限", "Full access"), footer: "--dangerously-skip-permissions") {
                                Toggle("", isOn: $draft.full).toggleStyle(DPToggleStyle()).labelsHidden()
                                    .accessibilityLabel(L.t("完整權限", "Full access"))
                            }
                        }
                    }
                    if scoped { AccessScopeFields(draft: $draft, choices: choices) }
                    if allowFull && !draft.full {
                        SBlockFooter(text: AccessNotes.auto)
                    } else if !allowFull {
                        SBlockFooter(text: L.t("這個 Agent 以 auto mode 執行：範圍外的檔案一律讀寫不到；讀取網頁只能連到「允許的網站」，其他網站由 CC Agent 擋下（Bash 照沙盒的網站清單、不擋解析到私有位址的名稱；網頁搜尋不受限；同一網站的 www. 轉址、檢查後改變解析位址、檢查逾時這幾種情況擋不到）。MCP 只有勾選的能用，claude.ai 的也一樣，使用者自己不能改。勾選的 MCP 以這台電腦擁有者的身分執行：claude.ai 的用擁有者的帳號，本機的（例如 excel、word）在範圍限制之外，選了它，使用這個 Agent 的人就能透過它讀寫擁有者在那裡碰得到的資料。", "This agent runs in auto mode: files outside its scope stay out of reach; web fetches reach only the allowed websites and CC Agent blocks the rest (Bash follows the sandbox's site list and does not refuse a name that resolves to a private address; web search is not limited; a same-site www. redirect, a site changing its address after the check and a check that times out are not caught). Only the ticked MCP servers can be used, claude.ai ones included, and its user cannot change them. A ticked MCP server runs as this computer's owner: a claude.ai one on the owner's account, a local one (excel, word) outside the scope; choosing it lets whoever uses this agent read and write what the owner can reach there."))
                    }
                    if !draft.full {
                        SBlockFooter(text: L.t("預設只有這個 Agent 自己的工作區。範圍外的動作會被擋下，並開一張報告單給管理員。", "By default an agent reaches only its own workspace. Anything outside its access is refused and reported to an admin."))
                    }
                    Button { Task { saving = true; if await save(draft) { dismiss() }; saving = false } } label: {
                        Text(L.t("保存範圍", "Save access")).font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 50).background(Capsule().fill(DP.accent))
                    }
                    .buttonStyle(.plain).disabled(saving).opacity(saving ? 0.55 : 1)
                    .padding(.horizontal, 25).padding(.top, 30)
                    .accessibilityIdentifier("userAgent.saveAccess")
                }
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(draft.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { close() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close"))
                }
            }
            .confirmDialog($confirm)
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
        .pushDismissDisabled(dirty) { close() }
        .task {
            if let r: JSONValue = try? await app.client.get("agent-mcp-options") { options = r["options"]?.array ?? [] }
        }
    }

    /// The ✕ asks first about unsaved changes.
    private func close() {
        guard dirty else { dismiss(); return }
        confirm = ConfirmRequest(title: "", text: L.t("有未保存的修改，要放棄嗎？", "There are unsaved changes. Discard them?"), choices: [
            ConfirmChoice(label: L.t("繼續編輯", "Keep editing"), cancel: true) {},
            ConfirmChoice(label: L.t("放棄修改", "Discard"), destructive: true) { dismiss() },
        ])
    }
}

/// The scope's fields (AgentProfileFields.vue): folders, websites, read-only folders, MCP
/// and programs outside the sandbox; the user editor's sheet and Agent Profile share them.
struct AccessScopeFields: View {
    @Binding var draft: UserAgentAccessDraft
    var choices: [(name: String, label: String, kind: String)]

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        // Every input on a card of its own, 10 apart, as the PWA's lists draw them (measured
        // beside the home-screen PWA).
        AccessCard {
            AccessField(label: L.t("允許的資料夾", "Allowed folders"), placeholder: L.t("每行一個，例如 ~/Desktop/project", "One per line, e.g. ~/Desktop/project"), text: $draft.allow)
        }
        AccessCard {
            AccessField(label: L.t("排除的資料夾", "Excluded folders"), placeholder: L.t("允許範圍裡要擋掉的資料夾", "Folders inside the allowed ones to keep out"), text: $draft.exclude)
        }
        AccessCard {
            AccessField(label: L.t("允許的網站", "Allowed websites"), placeholder: L.t("每行一個，例如 api.github.com", "One per line, e.g. api.github.com"), text: $draft.domains)
        }
        SBlockFooter(text: L.t("排除是照路徑：排除的資料夾在設定後被移動或改名，就不再被排除。排除不能取代不開通上層資料夾。", "Exclusion goes by path: an excluded folder moved or renamed after it was set is no longer excluded. Excluding is no substitute for not granting the folder above it."))
        AccessCard(top: 40) {
            AccessField(label: L.t("唯讀資料夾", "Read-only folders"), placeholder: L.t("每行一個，例如 ~/Documents/reports", "One per line, e.g. ~/Documents/reports"), text: $draft.readOnly)
        }
        SBlockFooter(text: L.t("Agent 只能讀、不能改。可以是沙盒外程式專案裡放輸出的子資料夾，但不能是專案資料夾本身；放進來的資料夾裡不能有 .env、金鑰等機密。", "The agent can read these but not change them. One may be the output subfolder of a program run outside the sandbox, never that program's project folder itself; a folder listed here must hold no .env, keys or other secrets."))
        SSection(title: L.t("允許的 MCP", "Allowed MCP")) {
            ForEach(choices, id: \.name) { o in
                McpCheckRow(title: o.label, kind: o.kind == "local" ? L.t("本機", "Local") : o.kind == "claude.ai" ? "claude.ai" : "", on: draft.mcp.contains(o.name)) {
                    if draft.mcp.contains(o.name) { draft.mcp.removeAll { $0 == o.name } } else { draft.mcp.append(o.name) }
                }
            }
            if choices.isEmpty { SRow(title: L.t("這台電腦沒有可選的 MCP", "No MCP servers on this computer")) }
        }
        AccessCard {
            AccessField(label: L.t("沙盒外執行的程式", "Programs run outside the sandbox"), placeholder: L.t("每行：程式完整路徑、空格、它的專案資料夾；要接參數再加 +args，例如 /Users/me/mytool/src/login.js /Users/me/mytool", "One per line: the program's full path, a space, its project folder; add +args if it takes arguments, e.g. /Users/me/mytool/src/login.js /Users/me/mytool"), text: $draft.unsandboxed)
        }
        SBlockFooter(text: L.t("這些程式以這台電腦擁有者的身分、在沙盒外執行，碰得到擁有者碰得到的一切。只放沙盒裡跑不動的程式（例如會開瀏覽器的）。CC Agent 會在它的專案資料夾、用清空的環境執行它，專案資料夾對這個 Agent 唯讀。加上 +args 才能接參數；參數可能改變程式做的事，而且會先由沙盒外的 shell 展開（萬用字元、波浪號、$ 變數），可能透露 Agent 讀不到的檔名。", "These programs run as this computer's owner, outside the sandbox, and reach everything the owner can. List only programs that cannot run in the sandbox (such as ones that open a browser). CC Agent runs each in its project folder with a cleared environment, and that folder becomes read-only to this agent. Add +args to let it take arguments; arguments can change what the program does, and a shell outside the sandbox expands them first (wildcards, tildes, $ variables), which can reveal names of files the agent cannot read."))
      }
    }

}

/// The PWA's checkbox list item: a round check before the title, the kind on the right.
struct McpCheckRow: View {
    let title: String
    let kind: String
    let on: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 0) {
                ZStack {
                    Circle().strokeBorder(on ? Color.clear : DP.text3, lineWidth: 1.5)
                    if on { Circle().fill(DP.accent); F7("checkmark_alt", size: 14).foregroundStyle(DP.onAccent) }
                }
                .frame(width: 22, height: 22).padding(.trailing, 16)
                Text(title).font(.system(size: 17)).foregroundStyle(DP.text)
                Spacer(minLength: 12)
                if !kind.isEmpty { Text(kind).font(.system(size: 17)).foregroundStyle(DP.rowText).lineLimit(1) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .dpCard(DP.radiusCard)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Inputs grouped on one card, thin dividers between them.
struct AccessCard<Content: View>: View {
    var top: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dpCard()
            .padding(.horizontal, 25).padding(.top, top)
    }
}

struct AccessDivider: View {
    var body: some View { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 0.5).padding(.leading, 16) }
}

/// f7-list-input type=textarea: the label above, a field that grows by line.
struct AccessField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var body: some View {
        // F7's list input: a 12 label 16 high in the text colour, a 16 textarea of two rows and
        // its #a9a9a9 placeholder; 80 high empty.
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 12)).foregroundStyle(DP.text).frame(height: 16)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color(hex: 0xA9A9A9)), axis: .vertical)
                .lineLimit(2...8)
                .font(.system(size: 16)).foregroundStyle(DP.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(.top, 4)
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
