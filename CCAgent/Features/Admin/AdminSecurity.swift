import SwiftUI

// SecurityPage.vue (登入防禦) and NavButtonsPage.vue (對話頁按鈕).

// MARK: - Sign-in protection

/// The words SecurityPage.vue builds its rows from.
private enum Sec {
    static let red = Color(hex: 0xFF453A)
    static let orange = Color(hex: 0xFF9F0A)
    static let green = Color(hex: 0x30D158)
    static let blue = Color(hex: 0x0A84FF)

    static func listJoin(_ items: [String]) -> String { items.joined(separator: L.english ? ", " : "、") }
    static func labelled(_ name: String, _ text: String) -> String { name + (L.english ? ": " : "：") + text }

    /// A two-letter country as its flag.
    static func flag(_ c: String?) -> String {
        guard let c, c.count == 2, c.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return "🌐" }
        return String(String.UnicodeScalarView(c.unicodeScalars.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 65) }))
    }
    static func countryName(_ c: String?) -> String {
        guard let c, !c.isEmpty else { return "" }
        return Locale(identifier: L.english ? "en" : "zh-Hant-TW").localizedString(forRegionCode: c) ?? c
    }
    /// An IPv6 address counts by its /64, and is shown so.
    static func label(_ g: String) -> String { g.contains(":") ? "\(g)::/64" : g }
    static func place(_ s: JSONValue) -> String { [countryName(s["country"]?.string), s["city"]?.string ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }

    static func timeText(_ ts: String?) -> String {
        guard let d = ISO.date(ts) else { return "" }
        let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        return Calendar.current.isDateInToday(d) ? hm : "\(c.month ?? 0)/\(c.day ?? 0) \(hm)"
    }

    /// qrLogin.js describeAgent: "iPhone · Safari".
    static func describeAgent(_ ua: String) -> String {
        func has(_ s: String) -> Bool { ua.contains(s) }
        let os = has("iPhone") ? "iPhone" : has("iPad") ? "iPad" : has("Android") ? "Android" : (has("Mac OS X") || has("Macintosh")) ? "Mac" : has("Windows") ? "Windows" : has("Linux") ? "Linux" : ""
        let browser = has("Edg/") ? "Edge" : (has("CriOS") || has("Chrome/")) ? "Chrome" : (has("FxiOS") || has("Firefox/")) ? "Firefox" : has("Safari/") ? "Safari" : ""
        let s = [os, browser].filter { !$0.isEmpty }.joined(separator: " · ")
        return s.isEmpty ? (ua.isEmpty ? "?" : String(ua.prefix(40))) : s
    }

    static let reasons: [String: (String, String)] = [
        "no-such-user": ("帳號不存在", "No such user"), "wrong-password": ("密碼錯誤", "Wrong password"), "wrong-code": ("驗證碼錯誤", "Wrong code"),
        "inactive": ("帳號停用", "Account inactive"), "passkey": ("通行密鑰驗證失敗", "Passkey not accepted"), "blocked": ("封鎖中被擋下", "Turned away while blocked"),
        "codes-spent": ("當天驗證碼次數已用完", "The day's wrong codes are spent"), "account": ("帳號保護中被擋下", "Turned away: account protected"),
    ]
    static let twoStep: [String: (String, String)] = ["on": ("開啟兩步驟驗證", "Turn on two-step sign-in"), "off": ("關閉兩步驟驗證", "Turn off two-step sign-in"), "reset": ("重設兩步驟驗證", "Reset two-step sign-in")]
    static let qr: [String: (String, String)] = [
        "bind": ("綁定手機", "Bound a phone"), "unbind": ("解除手機", "Unbound a phone"), "approve": ("手機核准", "Phone approved"), "deny": ("手機拒絕", "Phone refused"),
        "wrong-code": ("選錯數字", "Wrong number picked"), "wrong-account": ("帳號不符", "Another account"), "signed-in": ("掃碼登入", "QR sign-in"),
    ]
    static func word(_ table: [String: (String, String)], _ key: String?) -> String {
        guard let key else { return "" }
        return table[key].map { L.t($0.0, $0.1) } ?? key
    }

    static func eventTitle(_ e: JSONValue) -> String {
        let kind = e["kind"]?.string ?? "", action = e["action"]?.string ?? ""
        switch kind {
        case "login":
            let m = e["method"]?.string ?? ""
            let user = (e["username"]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? L.t("（沒有帳號）", "(no username)")
            let how = m == "bind" ? L.t("綁定手機", "Bound a phone") : m == "change-password" ? L.t("修改密碼", "Change password") : m == "admin-grant" ? L.t("管理員再次確認", "Admin confirming again") : m == "passkey" ? L.t("通行密鑰", "Passkeys") : m.hasPrefix("two-step") ? L.t("兩步驟驗證", "Two-step sign-in") : ""
            return how.isEmpty ? user : user + " · " + how
        case "account": return (action == "protect" ? L.t("帳號進入保護", "Account protected:") : L.t("解除帳號保護", "Lift account protection")) + " " + (e["name"]?.string ?? "")
        case "two-step": return word(twoStep, action)
        case "passkey": return action == "add" ? L.t("建立通行密鑰", "Create a passkey") : L.t("刪除通行密鑰", "Passkey deleted")
        case "qr": return word(qr, action)
        case "block": return (action == "block" ? L.t("手動封鎖", "Blocked by hand") : L.t("解除封鎖", "Unblock")) + " " + label(e["group"]?.string ?? "")
        default: return kind
        }
    }

    static func eventFooter(_ e: JSONValue) -> String {
        var bits = [timeText(e["ts"]?.string)]
        if let ip = e["ip"]?.string, !ip.isEmpty { bits.append("\(flag(e["country"]?.string)) \(ip)") }
        if e["kind"]?.string == "login", let r = e["reason"]?.string, !r.isEmpty { bits.append(word(reasons, r)) }
        if let n = e["times"]?.int, n > 1 {
            bits.append("\(n) " + L.t("次", "times") + ((e["lastTs"]?.string).map { L.t("，最後 ", ", last ") + timeText($0) } ?? ""))
        }
        if e["kind"]?.string == "login", e["outcome"]?.string == "ok", let ua = e["ua"]?.string, !ua.isEmpty { bits.append(describeAgent(ua)) }
        if let by = e["by"]?.string, !by.isEmpty { bits.append(by) }
        return bits.joined(separator: " · ")
    }

    static func eventTag(_ e: JSONValue) -> (String, Color?) {
        let action = e["action"]?.string ?? ""
        switch e["kind"]?.string {
        case "login":
            switch e["outcome"]?.string {
            case "ok": return (L.t("成功", "Succeeded"), green)
            case "fail": return (L.t("失敗", "Failed"), red)
            case "locked": return (L.t("封鎖", "Blocked"), orange)
            case "blocked": return (L.t("擋下", "Turned away"), orange)
            default: return (e["outcome"]?.string ?? "", nil)
            }
        case "qr": return (L.t("掃碼", "QR"), ["wrong-code", "wrong-account", "deny"].contains(action) ? red : green)
        case "passkey": return (L.t("通行密鑰", "Passkeys"), green)
        case "two-step": return (L.t("兩步驟", "Two-step"), action == "on" ? green : orange)
        case "account": return (L.t("保護", "Protected"), orange)
        default: return (L.t("封鎖", "Blocked"), orange)
        }
    }

    static func blockFooter(_ b: JSONValue) -> String {
        (b["auto"]?.bool == true ? L.t("自動", "Automatic") : L.t("手動", "manual")) + " · " + L.t("封鎖到", "until") + " " + timeText(b["until"]?.string)
            + ((b["strikes"]?.int).flatMap { $0 > 0 ? " · " + L.t("第 \($0) 次", "time \($0)") : nil } ?? "")
    }

    static func sourceFooter(_ s: JSONValue) -> String {
        let names = (s["usernames"]?.array ?? []).compactMap(\.string)
        return [countryName(s["country"]?.string), "\(s["fails"]?.int ?? 0) " + L.t("次失敗", "failures"), names.isEmpty ? "" : L.t("試過 ", "tried ") + listJoin(names)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func signTitle(_ s: JSONValue) -> String {
        switch s["sign"]?.string {
        case "burst": return L.t("短時間大量嘗試", "Many tries at once")
        case "guessing": return L.t("試了不存在的帳號", "Tried users that do not exist")
        case "new-country": return L.t("沒登入過的國家", "A country never signed in from")
        default: return s["sign"]?.string ?? ""
        }
    }

    static func signFooter(_ s: JSONValue) -> String {
        switch s["sign"]?.string {
        case "burst": return L.t("10 次失敗只花了", "10 failures in") + " \(s["minutes"]?.int ?? 0) " + L.t("分鐘，像是自動程式", "minutes, like a program")
        case "guessing": return labelled(listJoin((s["usernames"]?.array ?? []).compactMap(\.string)), L.t("在猜帳號", "guessing usernames"))
        case "new-country": return labelled(L.t("過去 180 天沒有從這裡成功登入過", "No sign-in from here in 180 days"), countryName(s["country"]?.string))
        default: return ""
        }
    }
}

/// A coloured pill (sec-tag).
private struct SecTag: View {
    let text: String
    let tone: Color?
    var body: some View {
        Text(text).font(.system(size: 12)).lineLimit(1).fixedSize()
            .foregroundStyle(tone ?? DP.text)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 10).fill((tone ?? DP.grey).opacity(0.18)))
    }
}

/// One card row with an optional picture on the left (the inset lists of SecurityPage).
private struct SecRow<Media: View, Trailing: View>: View {
    let title: String
    var footer: String = ""
    var link = false
    var tap: (() -> Void)? = nil
    @ViewBuilder var media: Media
    @ViewBuilder var trailing: Trailing
    var body: some View {
        let row = HStack(spacing: 0) {
            media
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 17)).monospacedDigit().foregroundStyle(DP.text).fixedSize(horizontal: false, vertical: true)
                if !footer.isEmpty { Text(footer).font(.system(size: 12)).monospacedDigit().foregroundStyle(DP.text3).fixedSize(horizontal: false, vertical: true) }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            trailing
            if link { ListChevron().padding(.leading, 12) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .dpCard(DP.radiusCard)
        if let tap { row.onTapGesture { tap() }.accessibilityAddTraits(.isButton) } else { row }
    }
}

/// The three numbers on a card (sec-stats).
private struct SecStats: View {
    let items: [(Int, String, Color?)]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                // Lines 1.4 as the page's: the number 33.6, its label in the row's 17 line, 23.8.
                VStack(spacing: 0) {
                    Text("\(items[i].0)").font(.system(size: 24, weight: .bold)).monospacedDigit().foregroundStyle(items[i].2 ?? DP.text).frame(minHeight: 33.6)
                    Text(items[i].1).font(.system(size: 12)).foregroundStyle(DP.grey).multilineTextAlignment(.center).frame(minHeight: 23.8)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct SecSource: Identifiable { let id: String }

struct SecurityView: View {
    @Environment(AppState.self) private var app
    @State private var data: JSONValue?
    @State private var error = ""
    @State private var filter = "all"
    @State private var source: SecSource?
    @State private var confirm: ConfirmRequest?

    private let filters: [(String, String, String)] = [("all", "全部", "All"), ("fail", "失敗", "Failed"), ("block", "封鎖", "Blocked"), ("qr", "掃碼", "QR")]
    private var days: [JSONValue] { data?["days"]?.array ?? [] }
    private var today: JSONValue { days.last ?? .object([:]) }
    private var blocks: [JSONValue] { data?["blocks"]?.array ?? [] }

    var body: some View {
        SPage(title: L.t("登入防禦", "Sign-in defence"), large: false) {
            if !error.isEmpty {
                Text(error).font(.system(size: 15)).foregroundStyle(Sec.red).padding(.horizontal, DP.hInset).padding(.top, 20)
            }
            if let data { content(data) }
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmDialog($confirm)
        .sheet(item: $source) { s in SecuritySourceSheet(group: s.id) { await load() } }
    }

    @ViewBuilder private func content(_ d: JSONValue) -> some View {
        SSection(title: L.t("總覽", "Overview"), first: true) { overview.padding(.top, 0.5) }
        let g = today["guards"] ?? .object([:])
        SecNote(text: Sec.labelled(L.t("其他防禦（今天）", "Other defences (today)"), L.t("未登入存取", "Not signed in")) + " \(g["unauth"]?.int ?? 0) · " + L.t("被限速", "Rate-limited") + " \(g["rate"]?.int ?? 0) · " + L.t("被拒絕", "Refused") + " \(g["refused"]?.int ?? 0)", top: 35)
        SecNote(text: L.t("同一個 IP 15 分鐘內失敗 10 次會被封鎖：第一次 1 小時，7 天內再犯 1 天，之後 1 週。封鎖只擋密碼登入，掃碼登入不受影響。", "An IP with 10 failures in 15 minutes is blocked: an hour the first time, a day if it happens again within 7 days, then a week. A block stops password sign-in only; QR sign-in still works."))
        SecNote(text: L.t("同一個帳號 1 小時內失敗 20 次（不論來自幾個 IP），或 1 天內驗證碼錯 10 次，會進入保護：1 小時內只有最近 30 天用過的 IP 能用密碼登入，24 小時內再發生則保護 1 天。掃碼登入不受影響。", "An account with 20 failures in an hour, from however many IPs, or 10 wrong codes in a day, is protected: for an hour only IPs it was used from in the last 30 days can use its password; a day if it happens again within 24 hours. QR sign-in still works."))

        if let accounts = d["accounts"]?.array, !accounts.isEmpty {
            SSection(title: L.t("保護中的帳號", "Protected accounts")) {
                ForEach(accounts, id: \.self) { a in
                    let name = a["name"]?.string ?? ""
                    let times = a["times"]?.int ?? 0
                    SecRow(title: name, footer: L.t("保護到", "Protected until") + " " + Sec.timeText(a["until"]?.string) + (times > 1 ? " · " + L.t("第 \(times) 次", "time \(times)") : "")) { EmptyView() } trailing: {
                        liftButton { releaseAccount(name) }
                    }
                }
            }
        }

        if !blocks.isEmpty {
            SSection(title: L.t("封鎖中", "Blocked")) {
                ForEach(blocks, id: \.self) { b in
                    let group = b["group"]?.string ?? ""
                    SecRow(title: Sec.label(group), footer: Sec.blockFooter(b), link: true, tap: { source = SecSource(id: group) }) { EmptyView() } trailing: {
                        liftButton { unblock(group) }
                    }
                }
            }
        }

        let sources = d["sources"]?.array ?? []
        SSection(title: L.t("可疑來源", "Suspicious sources")) {
            if sources.isEmpty {
                empty(L.t("還沒有失敗的登入", "No failed sign-ins yet"))
            } else {
                ForEach(sources, id: \.self) { s in
                    let group = s["group"]?.string ?? ""
                    SecRow(title: Sec.label(group), footer: Sec.sourceFooter(s), link: true, tap: { source = SecSource(id: group) }) {
                        Text(Sec.flag(s["country"]?.string)).font(.system(size: 22)).padding(.trailing, 16)
                    } trailing: {
                        if let b = s["blocked"], b.object != nil { SecTag(text: L.t("封鎖中", "Blocked"), tone: Sec.orange) }
                        else if group == d["mine"]?.string { SecTag(text: L.t("你目前", "You now"), tone: Sec.green) }
                        else if s["known"]?.bool == true { SecTag(text: L.t("曾成功登入", "Signed in before"), tone: Sec.green) }
                    }
                }
            }
        }

        let recent = d["recent"]?.array ?? []
        SSection(title: L.t("最近的紀錄", "Recent")) {
            segmented.padding(.bottom, 25)
            if recent.isEmpty {
                empty(L.t("沒有紀錄", "Nothing here"))
            } else {
                ForEach(Array(recent.enumerated()), id: \.offset) { _, e in
                    let group = e["group"]?.string
                    let tag = Sec.eventTag(e)
                    SecRow(title: Sec.eventTitle(e), footer: Sec.eventFooter(e), link: group != nil, tap: group.map { g in { source = SecSource(id: g) } }) { EmptyView() } trailing: {
                        SecTag(text: tag.0, tone: tag.1)
                    }
                }
            }
        }
    }

    private var overview: some View {
        let most = max(1, days.map { ($0["ok"]?.int ?? 0) + ($0["fail"]?.int ?? 0) + ($0["locked"]?.int ?? 0) + ($0["blocked"]?.int ?? 0) }.max() ?? 1)
        func h(_ n: Int) -> CGFloat { n > 0 ? max(3, (CGFloat(n) / CGFloat(most) * 60).rounded()) : 0 }
        return VStack(spacing: 0) {
            SecStats(items: [
                (today["ok"]?.int ?? 0, L.t("今天登入成功", "Signed in today"), nil),
                ((today["fail"]?.int ?? 0) + (today["locked"]?.int ?? 0), L.t("今天失敗", "Failed today"), Sec.red),
                (blocks.count, L.t("封鎖中", "Blocked"), Sec.orange),
            ])
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(days, id: \.self) { d in
                    VStack(spacing: 2) {
                        bar(Sec.orange, h(d["blocked"]?.int ?? 0))
                        bar(Sec.red, h((d["fail"]?.int ?? 0) + (d["locked"]?.int ?? 0)))
                        bar(Sec.green, h(d["ok"]?.int ?? 0))
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(d["date"]?.string ?? "")
                }
            }
            .frame(height: 64, alignment: .bottom)
            .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 6)
            HStack(spacing: 6) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    Text(i == days.count - 1 ? L.t("今天", "Today") : Self.shortDay(d["date"]?.string ?? ""))
                        .font(.system(size: 10)).foregroundStyle(DP.grey).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 14)
                }
            }
            .padding(.horizontal, 8)
            HStack(spacing: 14) {
                legend(Sec.green, L.t("成功", "Succeeded"))
                legend(Sec.red, L.t("失敗", "Failed"))
                legend(Sec.orange, L.t("被擋下", "Turned away"))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.top, 8)
        }
        .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 10)
        .dpCard(DP.radiusCard)
    }

    /// "2026-11-05" as "11/5".
    static func shortDay(_ s: String) -> String {
        let p = s.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), let d = Int(p[2]) else { return s }
        return "\(m)/\(d)"
    }

    @ViewBuilder private func bar(_ c: Color, _ height: CGFloat) -> some View {
        if height > 0 { RoundedRectangle(cornerRadius: 3).fill(c).frame(height: height) }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8)
            Text(t).font(.system(size: 11)).foregroundStyle(DP.grey)
        }
        .frame(minHeight: 15.4)
    }

    private func empty(_ t: String) -> some View {
        Text(t).font(.system(size: 14)).foregroundStyle(DP.grey).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func liftButton(_ action: @escaping () -> Void) -> some View {
        Button(L.t("解除", "Unbind"), action: action).font(.system(size: 17)).foregroundStyle(Sec.blue).buttonStyle(.borderless)
    }

    /// The record's filter (sec-seg).
    private var segmented: some View {
        HStack(spacing: 0) {
            ForEach(filters, id: \.0) { f in
                Button { filter = f.0; Task { await load() } } label: {
                    Text(L.t(f.1, f.2)).font(.system(size: 13))
                        .foregroundStyle(filter == f.0 ? DP.text : DP.grey)
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(filter == f.0 ? Color(red: 120/255, green: 120/255, blue: 128/255).opacity(0.5) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(filter == f.0 ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(red: 120/255, green: 120/255, blue: 128/255).opacity(0.24)))
    }

    private func load() async {
        do { data = try await app.client.get("admin/security", query: ["filter": filter], as: JSONValue.self); error = "" }
        catch { self.error = errorText(error) }
    }

    private func unblock(_ group: String) {
        confirm = ConfirmRequest(title: L.t("解除封鎖", "Unblock"), text: L.t("這個 IP 可以再用密碼登入。", "This IP can sign in with a password again."), action: L.t("好", "OK")) {
            Task {
                do { try await app.client.call("DELETE", "admin/security/blocks", query: ["group": group]); await load() }
                catch { alert(errorText(error)) }
            }
        }
    }

    private func releaseAccount(_ name: String) {
        confirm = ConfirmRequest(title: L.t("解除帳號保護", "Lift account protection"), text: L.t("任何 IP 都可以再用密碼登入這個帳號。", "Any IP can use this account's password again."), action: L.t("好", "OK")) {
            Task {
                do { try await app.client.call("DELETE", "admin/security/accounts", query: ["name": name]); await load() }
                catch { alert(errorText(error)) }
            }
        }
    }

    private func alert(_ t: String) {
        Task { try? await Task.sleep(for: .milliseconds(400)); confirm = ConfirmRequest(title: "CC Agent", text: t) }
    }
}

/// One address (the sec-source popup): what it tried, the signs, its timeline, and block or lift.
private struct SecuritySourceSheet: View {
    let group: String
    var changed: () async -> Void
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var s: JSONValue?
    @State private var confirm: ConfirmRequest?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let s { content(s) } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
                }
                .padding(.bottom, 40)
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(L.t("來源詳情", "Source")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close")) }
            }
            .confirmDialog($confirm)
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
        .task { await open() }
    }

    @ViewBuilder private func content(_ s: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Sec.label(s["group"]?.string ?? group)).font(.system(size: 20, weight: .bold, design: .monospaced)).foregroundStyle(DP.text).textSelection(.enabled)
            Text(Sec.flag(s["country"]?.string) + " " + { let p = Sec.place(s); return p.isEmpty ? L.t("地區不明", "Unknown place") : p }())
                .font(.system(size: 13)).foregroundStyle(DP.grey)
        }
        .padding(.horizontal, DP.hInset).padding(.top, 20)
        SecStats(items: [
            (s["fails"]?.int ?? 0, L.t("失敗", "Failed"), Sec.red),
            (s["ok"]?.int ?? 0, L.t("成功", "Succeeded"), nil),
            (s["usernames"]?.array?.count ?? 0, L.t("試過的帳號", "Users tried"), nil),
        ])
        .padding(.horizontal, 8).padding(.vertical, 14)
        .dpCard(DP.radiusCard)
        .padding(.horizontal, 25).padding(.top, 20)
        if let signs = s["signs"]?.array, !signs.isEmpty {
            SSection(title: L.t("判斷", "Signs")) {
                ForEach(signs, id: \.self) { x in
                    let high = x["level"]?.string == "high"
                    SecRow(title: Sec.signTitle(x), footer: Sec.signFooter(x)) { EmptyView() } trailing: {
                        SecTag(text: high ? L.t("高", "High") : L.t("中", "Medium"), tone: high ? Sec.red : Sec.orange)
                    }
                }
            }
        }
        SSection(title: L.t("時間軸", "Timeline")) {
            ForEach(Array((s["events"]?.array ?? []).enumerated()), id: \.offset) { _, e in
                let tag = Sec.eventTag(e)
                let ua = e["ua"]?.string ?? ""
                SecRow(title: Sec.eventTitle(e), footer: Sec.timeText(e["ts"]?.string) + (ua.isEmpty ? "" : " · " + String(ua.prefix(60)))) { EmptyView() } trailing: {
                    SecTag(text: tag.0, tone: tag.1)
                }
            }
        }
        Group {
            if let b = s["blocked"], b.object != nil {
                bigButton(L.t("解除封鎖", "Unblock"), text: Sec.blue, fill: DP.card) { unblock() }
            } else if s["mine"]?.bool != true {
                bigButton(L.t("封鎖這個 IP 24 小時", "Block this IP for 24 hours"), text: Sec.red, fill: Sec.red.opacity(0.15)) { block() }
            } else {
                Text(L.t("這是你目前使用的網路，不能封鎖。", "This is the network you are using; it cannot be blocked."))
                    .font(.system(size: 13)).foregroundStyle(DP.grey)
            }
        }
        .padding(.horizontal, 25).padding(.top, 30)
    }

    private func bigButton(_ title: String, text: Color, fill: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(text)
                .frame(maxWidth: .infinity, minHeight: 50).background(Capsule().fill(fill))
        }
        .buttonStyle(.plain)
    }

    private func open() async {
        do { s = try await app.client.get("admin/security/source", query: ["group": group], as: JSONValue.self) }
        catch {
            // Nothing to show: the message, then the page goes.
            if s == nil { confirm = ConfirmRequest(title: "CC Agent", text: errorText(error), ok: { dismiss() }) } else { alert(errorText(error)) }
        }
    }

    private func unblock() {
        confirm = ConfirmRequest(title: L.t("解除封鎖", "Unblock"), text: L.t("這個 IP 可以再用密碼登入。", "This IP can sign in with a password again."), action: L.t("好", "OK")) {
            Task {
                do { try await app.client.call("DELETE", "admin/security/blocks", query: ["group": group]); await changed(); await open() }
                catch { alert(errorText(error)) }
            }
        }
    }

    private func block() {
        confirm = ConfirmRequest(title: L.t("封鎖這個 IP 24 小時", "Block this IP for 24 hours"), text: L.t("24 小時內這個 IP 不能用密碼登入。", "For 24 hours this IP cannot sign in with a password."), action: L.t("好", "OK")) {
            Task {
                do { try await app.client.call("POST", "admin/security/blocks", json: JSONBody(["ip": group, "hours": 24])); await changed(); await open() }
                catch { alert(errorText(error)) }
            }
        }
    }

    private func alert(_ t: String) {
        Task { try? await Task.sleep(for: .milliseconds(400)); confirm = ConfirmRequest(title: "CC Agent", text: t) }
    }
}

// MARK: - Conversation buttons

/// agentPreferences.js: the buttons a computer shows, and a phone's own order.
private enum NavKeys {
    static let all = ["usage", "checklist", "files", "search", "terminal", "transcript", "profile"]
    static let phone = ["terminal", "checklist", "usage", "search", "files", "profile"]
    static let names: [String: (String, String)] = [
        "usage": ("用量統計", "Usage stats"), "checklist": ("待辦事項", "To-do list"), "files": ("檔案清單", "File list"),
        "search": ("搜尋對話", "Search chat"), "terminal": ("Claude 終端機", "Claude terminal"), "transcript": ("Transcript 檢視", "Transcript inspector"), "profile": ("Agent Profile", "Agent Profile"),
    ]
    static let icons = ["usage": "gauge", "checklist": "checkmark_square", "files": "folder", "search": "search", "terminal": "chevron_left_slash_chevron_right", "transcript": "ant", "profile": "info"]
    static func label(_ k: String) -> String { names[k].map { L.t($0.0, $0.1) } ?? k }
    /// A saved order with unknown keys dropped and missing ones added at the end.
    static func order(_ v: JSONValue?, _ keys: [String]) -> [String]? {
        guard let a = v?.array else { return nil }
        var out: [String] = []
        for k in a.compactMap(\.string) + keys where keys.contains(k) && !out.contains(k) { out.append(k) }
        return out
    }
}

struct NavButtonsView: View {
    @Environment(AppState.self) private var app
    @State private var view = "phone"
    @State private var navOrder = NavKeys.all
    @State private var phoneOrder = NavKeys.phone
    @State private var count = 2
    @State private var navHidden: [String] = []
    @State private var terminalSwitch = false
    @State private var transcriptSwitch = false
    @State private var confirm: ConfirmRequest?
    /// The row being dragged by its ≡ handle, the order shown while it moves, and how far
    /// the finger is from where that row now sits.
    @State private var dragging: String?
    @State private var dragOrder: [String]?
    @State private var dragOffset: CGFloat = 0

    /// Every row is one height, so a drag moves a row one place per row and gap.
    private static let rowHeight: CGFloat = 52
    private static let step: CGFloat = rowHeight + 10

    private func hidden(_ k: String) -> Bool { k == "terminal" ? !terminalSwitch : k == "transcript" ? !transcriptSwitch : navHidden.contains(k) }
    private var phoneVisible: [String] { phoneOrder.filter { !hidden($0) } }
    private func place(_ k: String) -> Int { phoneVisible.firstIndex(of: k) ?? -1 }
    /// With 「⋯」 among the count, the buttons shown are one fewer; all of them when they fit.
    private var shownCount: Int { phoneVisible.count <= count ? phoneVisible.count : count - 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                segmented.padding(.horizontal, 25).padding(.top, 8)
                if view == "phone" {
                    SRow(icon: "device_phone_portrait", title: L.t("右上按鈕數量", "Buttons at the top right"), footer: L.t("含「⋯」。", "「⋯」 included."), after: String(count)) { at in
                        app.glassMenu = .choose(at: at, [1, 2, 3].map { (value: String($0), label: String($0)) }, selected: String(count)) { v in setCount(Int(v) ?? 2) }
                    }
                    .padding(.horizontal, 25).padding(.top, 30)
                    orderTitle
                    rows(phone: true)
                    SBlockFooter(text: L.t("標「右上」的顯示在右上，其餘收進「⋯」選單。按眼睛隱藏按鈕，手機和電腦一起。沒開啟的功能不會出現，下一個會往前補。", "Rows marked Top right show there; the rest are in the 「⋯」 menu. Tap the eye to hide a button, on phones and computers alike. A feature that is off does not show, and the next one moves up."))
                } else {
                    orderTitle
                    rows(phone: false)
                    SBlockFooter(text: L.t("對話頁上方和分割畫面每一格的按鈕都照這個順序。按眼睛隱藏按鈕，手機和電腦一起。沒開啟的功能不會出現。", "The buttons at the top of a conversation and in each split-view cell follow this order. Tap the eye to hide a button, on phones and computers alike. A feature that is off does not show."))
                }
                Button(view == "phone" ? L.t("恢復手機版預設", "Restore the phone default") : L.t("恢復電腦版預設", "Restore the computer default")) { reset() }
                    .font(.system(size: 17)).foregroundStyle(DP.accent).buttonStyle(.borderless)
                    .padding(.leading, 36).padding(.top, 30).padding(.bottom, 40)
                    .accessibilityIdentifier("navButtons.reset")
            }
            .containerRelativeFrame(.horizontal, alignment: .leading)
        }
        .scrollDisabled(dragging != nil)
        .background(DP.page.ignoresSafeArea())
        .navigationTitle(L.t("對話頁按鈕", "Conversation buttons"))
        .toolbarTitleDisplayMode(.large)
        .task { await load() }
        .confirmDialog($confirm)
    }

    /// The sortable rows: each its own card with the ≡ handle inside it, as the PWA's
    /// sortable list; the handle drags the row, the others make room as it passes them.
    private func rows(phone: Bool) -> some View {
        let order = dragOrder ?? (phone ? phoneOrder : navOrder)
        return VStack(spacing: 10) {
            ForEach(order, id: \.self) { k in
                row(k, phone: phone)
                    .offset(y: dragging == k ? dragOffset : 0)
                    .zIndex(dragging == k ? 1 : 0)
                    .shadow(color: .black.opacity(dragging == k ? 0.25 : 0), radius: 8, y: 2)
            }
        }
        .padding(.horizontal, 25)
        .accessibilityElement(children: .contain)
    }

    private func handle(_ k: String, phone: Bool) -> some View {
        SortHandle()
            .frame(width: 36, height: Self.rowHeight).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { g in drag(k, phone: phone, by: g.translation.height) }
                .onEnded { _ in drop(phone: phone) })
            .accessibilityLabel(L.t("排序", "Reorder") + " " + NavKeys.label(k))
            .accessibilityAdjustableAction { dir in nudge(k, phone: phone, by: dir == .increment ? -1 : 1) }
            .accessibilityIdentifier("navButtons.handle." + k)
    }

    /// translation is from where the drag began; a row passed is swapped at once and the
    /// offset carried over, so the dragged row stays under the finger.
    @State private var passed = 0
    private func drag(_ k: String, phone: Bool, by y: CGFloat) {
        if dragging == nil { dragging = k; dragOrder = phone ? phoneOrder : navOrder; passed = 0 }
        guard var order = dragOrder, var i = order.firstIndex(of: k) else { return }
        var off = y - CGFloat(passed) * Self.step
        while off > Self.step / 2, i < order.count - 1 { order.swapAt(i, i + 1); i += 1; passed += 1; off -= Self.step }
        while off < -Self.step / 2, i > 0 { order.swapAt(i, i - 1); i -= 1; passed -= 1; off += Self.step }
        if order != dragOrder { withAnimation(.snappy(duration: 0.2)) { dragOrder = order } }
        dragOffset = off
    }

    private func drop(phone: Bool) {
        let next = dragOrder
        withAnimation(.snappy(duration: 0.2)) { dragOffset = 0; dragging = nil; dragOrder = nil }
        if let next { commit(phone: phone, next) }
    }

    private func nudge(_ k: String, phone: Bool, by d: Int) {
        var next = phone ? phoneOrder : navOrder
        guard let i = next.firstIndex(of: k), next.indices.contains(i + d) else { return }
        next.swapAt(i, i + d)
        commit(phone: phone, next)
    }

    private var orderTitle: some View {
        Text(L.t("順序", "Order")).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, DP.hInset).padding(.top, 35).padding(.bottom, 10)
    }

    /// 手機版 / 電腦版 (f7-segmented strong).
    private var segmented: some View {
        HStack(spacing: 0) {
            ForEach([("phone", L.t("手機版", "Phone")), ("desktop", L.t("電腦版", "Computer"))], id: \.0) { v in
                Button { withAnimation(.snappy) { view = v.0 } } label: {
                    Text(v.1).font(.system(size: 15, weight: view == v.0 ? .semibold : .regular))
                        .foregroundStyle(DP.text)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(Capsule().fill(view == v.0 ? DP.tabHighlight : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(view == v.0 ? .isSelected : [])
                .accessibilityIdentifier("navButtons.view." + v.0)
            }
        }
        .padding(3)
        .background(Capsule().fill(DP.card))
    }

    private func row(_ k: String, phone: Bool) -> some View {
        let off = hidden(k)
        let inMenu = phone && !off && place(k) >= shownCount
        return HStack(spacing: 0) {
            F7(NavKeys.icons[k] ?? "circle", size: 28)
            .foregroundStyle(DP.text)
            .padding(.trailing, 16)
            .opacity(off ? 0.35 : inMenu ? 0.6 : 1)
            Text(NavKeys.label(k)).font(.system(size: 17)).foregroundStyle(DP.text).lineLimit(1)
                .opacity(off ? 0.35 : inMenu ? 0.6 : 1)
            Spacer(minLength: 8)
            if phone {
                Text(off ? L.t("已隱藏", "Hidden") : place(k) < shownCount ? L.t("右上", "Top right") : L.t("「⋯」選單", "「⋯」 menu"))
                    .font(.system(size: 13)).lineLimit(1)
                    .foregroundStyle(!off && place(k) < shownCount ? DP.accentBlue : DP.rowText)
            }
            Button { toggle(k) } label: {
                F7(off ? "eye_slash" : "eye", size: 20).foregroundStyle(off ? DP.rowText : DP.accentBlue).frame(width: 36, height: 36).contentShape(Circle()).pointerTint(Color(white: 0.5).opacity(0.15))
            }
            .buttonStyle(.borderless)
            .padding(.leading, 6)
            .accessibilityLabel((off ? L.t("顯示", "Show") : L.t("隱藏", "Hide")) + " " + NavKeys.label(k))
            .accessibilityValue(off ? "0" : "1")
            .accessibilityIdentifier("navButtons.eye." + k)
            handle(k, phone: phone)
        }
        .padding(.leading, 16)
        .frame(height: Self.rowHeight)
        .dpCard(DP.radiusCard)
    }

    // MARK: loading and saving

    private func absorb(_ p: JSONValue) {
        if let o = NavKeys.order(p["navOrder"], NavKeys.all) { navOrder = o }
        if let o = NavKeys.order(p["phoneNavOrder"], NavKeys.phone) { phoneOrder = o }
        if let a = p["navHidden"]?.array { let v = a.compactMap(\.string); navHidden = NavKeys.all.filter { v.contains($0) } }
        if let n = p["phoneNavCount"]?.int, (1...3).contains(n) { count = n }
        terminalSwitch = p["terminalSwitch"]?.bool == true
        transcriptSwitch = p["transcriptSwitch"]?.bool == true
    }

    private func load() async {
        if let p: JSONValue = try? await app.client.get("preferences") { absorb(p) }
    }

    /// PATCH /preferences; a refusal puts the page back as it was.
    private func save(_ patch: [String: Any], undo: @escaping () -> Void) {
        Task {
            do {
                let r: JSONValue = try await app.client.call("PATCH", "preferences", json: JSONBody(patch))
                if r.object != nil { absorb(r) }
                app.say(L.t("設定已儲存。", "Settings saved."))
            } catch {
                undo()
                confirm = ConfirmRequest(title: "CC Agent", text: errorText(error))
            }
        }
    }

    /// A hidden button is on neither a phone nor a computer; the terminal's and the
    /// Transcript's eyes are their switches as well.
    private func toggle(_ k: String) {
        let now = NavKeys.all.filter(hidden)
        let next = hidden(k) ? now.filter { $0 != k } : NavKeys.all.filter { $0 == k || now.contains($0) }
        let was = (navHidden, terminalSwitch, transcriptSwitch)
        navHidden = next
        terminalSwitch = !next.contains("terminal")
        transcriptSwitch = !next.contains("transcript")
        save(["navHidden": next]) { (navHidden, terminalSwitch, transcriptSwitch) = was }
    }

    private func commit(phone: Bool, _ next: [String]) {
        let was = phone ? phoneOrder : navOrder
        guard next != was else { return }
        if phone { phoneOrder = next; save(["phoneNavOrder": next]) { phoneOrder = was } }
        else { navOrder = next; save(["navOrder": next]) { navOrder = was } }
    }

    private func setCount(_ n: Int) {
        guard n != count else { return }
        let was = count
        count = n
        save(["phoneNavCount": n]) { count = was }
    }

    private func reset() {
        if view == "phone" {
            guard phoneOrder != NavKeys.phone else { return }
            let was = phoneOrder
            phoneOrder = NavKeys.phone
            save(["phoneNavOrder": NavKeys.phone]) { phoneOrder = was }
        } else {
            guard navOrder != NavKeys.all else { return }
            let was = navOrder
            navOrder = NavKeys.all
            save(["navOrder": NavKeys.all]) { navOrder = was }
        }
    }
}

/// Framework7's sortable handle (its sort_ios glyph): three bars, 18 by 20 pt, in
/// --f7-sortable-handler-color.
private struct SortHandle: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in Capsule().frame(width: 18, height: 2) } }
            .foregroundStyle(scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.22))
    }
}

/// SecurityPage.vue .sec-note: 12 grey, 32 in, 8 apart (the margins of one after another fold).
struct SecNote: View {
    var text: String
    /// The first under a list: the list's 35 margin wins over the note's 8.
    var top: CGFloat = 8
    var body: some View {
        Text(text).font(.system(size: 12)).lineSpacing(2.4).foregroundStyle(DP.grey)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, top)
    }
}
