import SwiftUI

// PeerLinkPage.vue, with the pieces it shares with the report pages (AdminReports.swift): the dialogs, adminAgain.js, the
// notes, the big button and the PWA's short time.

// MARK: - shared

/// f7.dialog for one page: prompts and alerts, and adminAgain.js's withAdminAgain. A dialog
/// opened from another dialog's button waits for that one to go (`chain`).
@MainActor @Observable
final class AdminPageDialogs {
    var prompt: PromptRequest?
    var confirm: ConfirmRequest?

    func show(_ p: PromptRequest) { prompt = p }
    func show(_ c: ConfirmRequest) { confirm = c }
    func chain(_ p: PromptRequest) { Task { try? await Task.sleep(for: .milliseconds(350)); prompt = p } }
    func chain(_ c: ConfirmRequest) { Task { try? await Task.sleep(for: .milliseconds(350)); confirm = c } }
    func alert(_ text: String, title: String = "CC Agent") { chain(ConfirmRequest(title: title, text: text)) }
    /// adminAgain.js adminProblem, else the server's own words.
    func fail(_ e: Error) { if !(e is CancellationError) { alert(Self.adminProblem(e) ?? errorText(e)) } }

    static func adminProblem(_ e: Error) -> String? {
        guard let e = e as? APIError else { return nil }
        switch e.code {
        case "NEED_CODE": return L.t("你的帳號已開啟兩步驟驗證，請重新整理頁面後再試一次", "Two-step sign-in is on for your account: reload the page and try again")
        case "CODES_SPENT": return L.t("今天驗證碼輸錯太多次，今天不再接受驗證器的碼，請改用備用碼", "Too many wrong codes today: no authenticator code is taken until tomorrow. Use a recovery code.")
        default: break
        }
        if e.status == 429 { return L.t("嘗試次數過多，請稍後再試。", "Too many attempts. Please try again later.") }
        switch e.code {
        case "WRONG_PASSWORD": return L.t("密碼不正確", "Wrong password")
        case "WRONG_CODE": return L.t("驗證碼不正確", "That code is not right")
        case "PASSKEY_REFUSED": return L.t("通行密鑰沒有通過，請再試一次或改用密碼", "The passkey was not accepted; try again or use your password")
        default: return nil
        }
    }

    /// withAdminAgain: asked first without; where the server answers NEED_PASSWORD (it widens
    /// something), the admin's own password (and code, with two-step on) is asked for and the
    /// call made again with it. `done` gets the answer; cancelled, nothing happens.
    func withAdminAgain(_ app: AppState, _ title: String, _ call: @escaping ([String: Any]) async throws -> JSONValue, done: @escaping (JSONValue) async -> Void) async {
        do { await done(try await call([:])); return }
        catch let e as APIError where e.code == "NEED_PASSWORD" {}
        catch { fail(error); return }
        let finish: ([String: String]) -> Void = { again in
            Task { @MainActor in
                do { await done(try await call(again)) } catch { self.fail(error) }
            }
        }
        chain(PromptRequest(title: title, text: L.t("請輸入你自己的密碼確認。", "Enter your own password to confirm."), secure: true) { password in
            guard !password.isEmpty else { return }
            guard app.user?.twoStep == true else { finish(["adminPassword": password]); return }
            self.chain(PromptRequest(title: title, text: L.t("請輸入你的驗證碼或備用碼。", "Enter your code or a recovery code.")) { code in
                let c = code.trimmingCharacters(in: .whitespaces)
                if !c.isEmpty { finish(["adminPassword": password, "adminCode": c]) }
            })
        })
    }
}

extension View {
    func adminDialogs(_ d: AdminPageDialogs) -> some View {
        let b = Bindable(d)
        return promptDialog(b.prompt).confirmDialog(b.confirm)
    }
}

/// The PWA's text helpers (agent-i18n.js labelled, listJoin; access-reports.js plain).
enum AdminText {
    static func labelled(_ name: String, _ text: String) -> String { name + L.t("：", ": ") + text }
    static func listJoin(_ items: [String]) -> String { items.joined(separator: L.t("、", ", ")) }
    /// What an agent or a person wrote, without direction marks, zero-width and other
    /// characters that show nothing (tab and newline stay).
    static func plain(_ v: String?) -> String {
        guard let v else { return "" }
        var out = String.UnicodeScalarView()
        for s in v.unicodeScalars {
            if s.value == 0x09 || s.value == 0x0A { out.append(s); continue }
            let cat = s.properties.generalCategory
            if cat == .control || cat == .format || s.value == 0x2028 || s.value == 0x2029 { continue }
            out.append(s)
        }
        return String(out)
    }
    static func plain(_ v: JSONValue?) -> String { plain(v?.string) }
    /// A control or format character shown as its code, so what is read is what is granted.
    static func visible(_ v: String?) -> String {
        var out = ""
        for s in (v ?? "").unicodeScalars {
            let cat = s.properties.generalCategory
            if cat == .control || cat == .format { out += "\\u{" + String(s.value, radix: 16) + "}" } else { out.unicodeScalars.append(s) }
        }
        return out
    }
    /// toLocaleString(month, day, 2-digit hour and minute): 11/25 下午03:04, 11/25, 03:04 PM.
    /// `pad` writes the month and day with two digits (reportTime).
    static func time(_ iso: String?, pad: Bool = false) -> String {
        guard let d = ISO.date(iso) else { return "" }
        let loc = Locale(identifier: L.english ? "en_US" : "zh_TW")
        let day = DateFormatter(); day.locale = loc; day.dateFormat = pad ? "MM/dd" : "M/d"
        let clock = DateFormatter(); clock.locale = loc; clock.dateFormat = L.english ? "hh:mm a" : "ahh:mm"
        return L.english ? day.string(from: d) + ", " + clock.string(from: d) : day.string(from: d) + " " + clock.string(from: d).replacingOccurrences(of: " ", with: "")
    }
}

/// A grey note between the lists (.peer-note): 12 pt, the intro 13 pt.
struct AdminNote: View {
    var text: String
    var size: CGFloat = 12
    var color: Color = DP.grey
    var top: CGFloat = 8
    var body: some View {
        Text(text).font(.system(size: size)).lineSpacing(size >= 13 ? 4 : 1).foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, top).padding(.bottom, 8)
    }
}

/// Rows with no block title: the inset list's cards.
struct AdminCards<Content: View>: View {
    var top: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 10) { content }.padding(.horizontal, 25).padding(.top, top)
    }
}

/// f7-button round large: filled in the accent colour, or the plain one on the card colour.
struct AdminBigButton: View {
    var title: String
    var fill = true
    var tint: Color? = nil
    var disabled = false
    var height: CGFloat = 50
    var action: (CGPoint) -> Void
    var body: some View {
        Text(title).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(fill ? DP.onAccent : (tint ?? DP.text))
            .frame(maxWidth: .infinity).frame(height: height)
            .background(Capsule().fill(fill ? DP.accent : DP.text.opacity(0.1)))
            .contentShape(Capsule())
            .opacity(disabled ? 0.55 : 1)
            .onTapGesture(coordinateSpace: .global) { p in if !disabled { action(p) } }
            .accessibilityElement().accessibilityLabel(title).accessibilityAddTraits(.isButton)
            .accessibilityAction { if !disabled { action(.zero) } }
    }
}

/// .peer-tag: a small chip, green or orange or grey.
struct AdminTag: View {
    var text: String
    var color: Color?
    var body: some View {
        Text(text).font(.system(size: 12)).lineLimit(1)
            .foregroundStyle(color ?? DP.text)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.map { $0.opacity(0.18) } ?? Color(red: 120/255, green: 120/255, blue: 128/255).opacity(0.24)))
    }
}

/// A list row whose footer has its own look (an error in red, an id in monospace), or a
/// title that wraps in grey (an empty list's line).
struct AdminFootRow<Trailing: View>: View {
    var icon: String? = nil
    var title: String
    var titleColor: Color = DP.text
    var titleSize: CGFloat = 17
    var footer: String? = nil
    var footerColor: Color = DP.text3
    var mono = false
    var tap: ((CGPoint) -> Void)? = nil
    @ViewBuilder var trailing: Trailing
    var body: some View {
        let row = HStack(spacing: 0) {
            if let icon { F7(icon, size: 28).foregroundStyle(titleColor).padding(.trailing, 16) }
            VStack(alignment: .leading, spacing: 3.3) {
                Text(title).font(.system(size: titleSize)).foregroundStyle(titleColor).fixedSize(horizontal: false, vertical: true)
                if let footer, !footer.isEmpty {
                    // An address or id has no spaces: let it break anywhere, as the PWA's
                    // word-break does, instead of pushing the card past the screen.
                    Text(mono ? footer.map { String($0) + "\u{200B}" }.joined() : footer).font(mono ? .system(size: 11, design: .monospaced) : .system(size: 12)).foregroundStyle(footerColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            trailing.fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .dpCard(DP.radiusCard)
        .accessibilityElement(children: .combine)
        if let tap {
            row.onTapGesture(coordinateSpace: .global) { tap($0) }.accessibilityAddTraits(.isButton).accessibilityAction { tap(.zero) }
        } else { row }
    }
}

extension AdminFootRow where Trailing == EmptyView {
    init(icon: String? = nil, title: String, titleColor: Color = DP.text, titleSize: CGFloat = 17, footer: String? = nil, footerColor: Color = DP.text3, mono: Bool = false, tap: ((CGPoint) -> Void)? = nil) {
        self.init(icon: icon, title: title, titleColor: titleColor, titleSize: titleSize, footer: footer, footerColor: footerColor, mono: mono, tap: tap) { EmptyView() }
    }
}

/// f7-list-input in a form list: the label over the field, an info line under it; the
/// fields of one form share a card with thin dividers.
struct AdminFormCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 10) { content }
            .padding(.horizontal, 25).padding(.top, 10)
    }
}

struct AdminField: View {
    var label: String
    @Binding var text: String
    var placeholder = ""
    var secure = false
    var info: String? = nil
    var maxLength: Int? = nil
    var capitalization: TextInputAutocapitalization = .never
    var divider = true
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(DP.text2)
            Group {
                if secure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
            }
            .font(.system(size: 17)).foregroundStyle(DP.text)
            .textInputAutocapitalization(capitalization).autocorrectionDisabled()
            .onChange(of: text) { _, v in if let maxLength, v.count > maxLength { text = String(v.prefix(maxLength)) } }
            if let info { Text(info).font(.system(size: 12)).foregroundStyle(DP.text3) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dpCard(DP.radiusCard)
    }
}

// MARK: - 跨機連線

/// PeerLinkPage.vue: this machine paired with another CC Agent. The answering side makes a
/// ten-minute code, the calling side types it; each side enables the pairing; only agents
/// opened in Agent Profile exchange messages. Reloads when the live socket says so.
struct PeerLinkView: View {
    @Environment(AppState.self) private var app
    @State private var data: JSONValue?
    @State private var error: String?
    @State private var code = ""
    @State private var expiresAt: Date?
    @State private var joinCode = ""
    @State private var joinName = ""
    @State private var joining = false
    @State private var d = AdminPageDialogs()

    private var joinReady: Bool {
        let n = joinName.trimmingCharacters(in: .whitespaces)
        return !joinCode.trimmingCharacters(in: .whitespaces).isEmpty && !n.isEmpty && n.count <= 40
    }

    var body: some View {
        SPage(title: L.t("跨機連線", "Peer link"), large: false) {
            AdminNote(text: L.t("跨機連線讓這台和另一台 CC Agent 的 agent 互傳訊息。要兩台一起設定：一台產生配對碼，另一台輸入配對碼加入。配對後，兩邊的管理員都要按「啟用」才會生效。只有在 Agent Profile 開通「跨機傳訊」的 agent 才能互傳訊息。", "The peer link lets agents on this computer and another CC Agent send each other messages. Both computers take part: one makes a pairing code, the other enters it to join. Once paired, an admin on each side has to press Enable before it works. Only agents opened to peer messages in their Agent Profile can exchange messages."), size: 13, top: 12.5)
            if let error { AdminNote(text: error, size: 14, color: DP.red) }
            if let data { content(data) }
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: app.changeTick) { _, _ in Task { await load() } }
        .adminDialogs(d)
    }

    @ViewBuilder private func content(_ data: JSONValue) -> some View {
        let caller = data["role"]?.string == "caller"
        // PeerLinkPage.vue: the block title 6.7 above SSection's, its card on its own list,
        // 產生配對碼 a list of its own 35 below (measured beside the PWA).
        blockTitle(L.t("這台電腦", "This computer"), top: 28.3)
        AdminCards(top: 11.7) {
            SRow(icon: "desktopcomputer", title: L.t("連線方式", "How it connects"), footer: L.t("編號", "ID") + " " + String((data["machineId"]?.string ?? "").prefix(8)),
                 after: caller ? L.t("主動連到對方", "Connects to the other one") : L.t("等對方連過來", "Waits for the other one"))
        }
        if !caller {
            AdminCards(top: 35) {
                SRow(icon: "number_square", title: L.t("產生配對碼", "Make a pairing code")) { _ in Task { await makeInvite() } }
            }
            TimelineView(.periodic(from: .now, by: 1)) { t in inviteState(data, now: t.date) }
        } else {
            blockTitle(L.t("加入配對", "Join a pairing"))
            AdminFormCard {
                AdminField(label: L.t("配對碼", "Pairing code"), text: $joinCode, placeholder: L.t("另一台電腦顯示的配對碼", "The code shown on the other computer"), capitalization: .characters)
                AdminField(label: L.t("替對方取名", "Name for the other computer"), text: $joinName, placeholder: L.t("例如 辦公室那台", "e.g. the office computer"), info: L.t("1 到 40 個字", "1 to 40 characters"), maxLength: 40, divider: false)
            }
            AdminBigButton(title: L.t("加入配對", "Join a pairing"), disabled: joining || !joinReady) { _ in Task { await join() } }
                .padding(.horizontal, 25).padding(.top, 20)
        }

        let peers = data["peers"]?.array ?? []
        blockTitle(L.t("已配對的電腦", "Paired computers"))
        if peers.isEmpty {
            Text(L.t("還沒有配對的電腦", "No paired computers yet")).font(.system(size: 14)).foregroundStyle(DP.grey)
                .padding(.horizontal, 32).padding(.top, 14)
        }
        ForEach(peers.indices, id: \.self) { i in peer(peers[i]) }
    }

    /// The code for ten minutes, else a note that one is still open or that it expired.
    @ViewBuilder private func inviteState(_ data: JSONValue, now: Date) -> some View {
        let left = expiresAt.map { max(0, $0.timeIntervalSince(now)) } ?? 0
        let open: TimeInterval = ISO.date(data["invite"]?["expiresAt"]?.string).map { max(0, $0.timeIntervalSince(now)) } ?? 0
        if !code.isEmpty && left > 0 {
            VStack(spacing: 0) {
                Text(code).font(.system(size: 34, weight: .bold, design: .monospaced)).tracking(4)
                    .foregroundStyle(DP.text).multilineTextAlignment(.center).textSelection(.enabled)
                    .accessibilityAddTraits(.updatesFrequently)
                Text(L.t("剩下", "Expires in") + " " + Self.clock(left)).font(.system(size: 13)).monospacedDigit().foregroundStyle(DP.orange).padding(.top, 6)
                Text(L.t("請在另一台電腦的「跨機連線」按「加入配對」，輸入這組配對碼。配對碼只能用一次。", "On the other computer, open Peer link, press Join a pairing and enter this code. It works once."))
                    .font(.system(size: 12)).foregroundStyle(DP.grey).multilineTextAlignment(.center).padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 14)
            .dpCard(DP.radiusCard)
            .padding(.horizontal, 25).padding(.top, 10)
        } else if open > 0 {
            AdminNote(text: L.t("有一組配對碼還沒過期", "A pairing code is still open") + L.t("（", " (") + Self.clock(open) + L.t("）。", "). ") + L.t("看不到碼的話，請重新產生。", "If you cannot see it, make a new one."))
        } else if !code.isEmpty {
            AdminNote(text: L.t("配對碼已過期，請重新產生。", "The pairing code expired. Make a new one."))
        }
    }

    @ViewBuilder private func peer(_ p: JSONValue) -> some View {
        let state = p["state"]?.string ?? ""
        let pairName = p["name"]?.string ?? ""
        AdminCards {
            SRow(icon: "link", title: pairName, footer: p["flowing"]?.bool == true ? L.t("可以互傳訊息", "Messages can flow") : L.t("還不能互傳訊息", "Messages cannot flow yet")) {
                AdminTag(text: Self.stateLabel(state), color: state == "active" ? Color(hex: 0x30D158) : state == "paused" ? DP.orange : nil)
            }
            SRow(title: L.t("對方", "Other side"), after: p["remote"]?["paused"]?.bool == true ? L.t("已暫停", "Paused") : p["remote"]?["enabled"]?.bool == true ? L.t("已啟用", "Enabled") : L.t("還沒啟用", "Not enabled yet"))
            SRow(title: L.t("上次連線", "Last contact"), after: p["lastContact"]?.string.map { AdminText.time($0) } ?? L.t("尚未連線", "Not yet"))
            if let err = p["lastError"]?.string, !err.isEmpty {
                AdminFootRow(title: L.t("最近的錯誤", "Last error"), footer: err, footerColor: Color(hex: 0xFF453A))
            }
            if state != "active" {
                SRow(icon: "play_circle", title: state == "paused" ? L.t("恢復", "Resume") : L.t("啟用這組配對", "Enable")) { _ in Task { await enable(p) } }
            } else {
                SRow(icon: "pause_circle", title: L.t("暫停", "Pause")) { _ in Task { await pause(p) } }
            }
            SRow(icon: "pencil", title: L.t("改名", "Rename")) { _ in rename(p) }
            SRow(icon: "xmark_circle", title: L.t("解除配對", "Remove pairing"), tint: DP.red) { _ in remove(p) }
        }
        // .peer-note between two inset lists: their 35 margins around it (measured).
        AdminNote(text: L.t("對方開放的 agent", "Agents the other side opened"), top: 37)
        AdminCards(top: 27) {
            let dir = p["directory"]?.array ?? []
            if dir.isEmpty { SRow(title: L.t("對方還沒有開放任何 agent", "The other side has not opened any agent yet")) }
            ForEach(dir.indices, id: \.self) { i in
                let a = dir[i]
                let id = a["agentId"]?.string ?? ""
                AdminFootRow(title: (a["title"]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? id, footer: [a["owner"]?.string ?? "", id].filter { !$0.isEmpty }.joined(separator: " · "), mono: true)
            }
        }
    }

    private func blockTitle(_ text: String, top: CGFloat = 35) -> some View {
        Text(text).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .padding(.horizontal, DP.hInset).padding(.top, top).accessibilityAddTraits(.isHeader)
    }

    static func stateLabel(_ s: String) -> String {
        switch s {
        case "linked": return L.t("待啟用", "Waiting to be enabled")
        case "active": return L.t("已啟用", "Enabled")
        case "paused": return L.t("已暫停", "Paused")
        default: return s
        }
    }
    static func clock(_ left: TimeInterval) -> String {
        let s = Int(left.rounded(.up))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    // MARK: actions

    private func pairPath(_ p: JSONValue, _ tail: String) -> String {
        "peer-link/" + (p["pairId"]?.string ?? "").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))! + "/" + tail
    }
    private func post(_ path: String, _ body: [String: Any]) async throws -> JSONValue {
        try await app.client.call("POST", path, json: JSONBody(body))
    }

    private func load() async {
        do { data = try await app.client.get("peer-link", as: JSONValue.self); error = nil }
        catch is CancellationError {}
        catch { self.error = errorText(error) }
    }

    private func makeInvite() async {
        await d.withAdminAgain(app, L.t("產生配對碼", "Make a pairing code"), { again in try await post("peer-link/invite", again) }) { r in
            code = r["code"]?.string ?? ""
            expiresAt = ISO.date(r["expiresAt"]?.string) ?? Date().addingTimeInterval(600)
            await load()
        }
    }

    private func join() async {
        guard !joining, joinReady else { return }
        joining = true
        defer { joining = false }
        let body: [String: Any] = ["code": joinCode.trimmingCharacters(in: .whitespaces), "name": joinName.trimmingCharacters(in: .whitespaces)]
        await d.withAdminAgain(app, L.t("加入配對", "Join a pairing"), { again in try await post("peer-link/join", body.merging(again) { _, b in b }) }) { _ in
            joinCode = ""; joinName = ""
            app.say(L.t("已配對，請兩邊都按「啟用」", "Paired. Press Enable on both sides"))
            await load()
        }
    }

    private func enable(_ p: JSONValue) async {
        let title = p["state"]?.string == "paused" ? L.t("恢復", "Resume") : L.t("啟用這組配對", "Enable")
        await d.withAdminAgain(app, title, { again in try await post(pairPath(p, "enable"), again) }) { _ in
            app.say(L.t("已啟用", "Enabled")); await load()
        }
    }

    private func pause(_ p: JSONValue) async {
        do { _ = try await post(pairPath(p, "pause"), [:]); app.say(L.t("已暫停", "Paused")); await load() }
        catch { d.fail(error) }
    }

    private func rename(_ p: JSONValue) {
        let old = p["name"]?.string ?? ""
        d.show(PromptRequest(title: L.t("改名", "Rename"), text: L.t("1 到 40 個字", "1 to 40 characters"), value: old) { v in
            let n = v.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty, n != old else { return }
            Task {
                do { _ = try await post(pairPath(p, "rename"), ["name": n]); app.say(L.t("設定已儲存。", "Settings saved.")); await load() }
                catch { d.fail(error) }
            }
        })
    }

    private func remove(_ p: JSONValue) {
        let title = L.t("解除配對", "Remove pairing")
        d.show(ConfirmRequest(title: title + " " + (p["name"]?.string ?? ""), text: L.t("解除後這組配對作廢，排隊中的訊息不會送出；要再連線得重新產生配對碼。", "The pairing ends and queued messages are not sent. To connect again, make a new pairing code."), action: L.t("好", "OK")) {
            Task {
                await d.withAdminAgain(app, title, { again in try await post(pairPath(p, "remove"), again) }) { _ in
                    app.say(L.t("已解除配對", "Pairing removed")); await load()
                }
            }
        })
    }
}
