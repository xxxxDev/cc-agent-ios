import SwiftUI

/// The usage colours (UsageRing.vue levelOf): green, orange from 70 %, red from 90 %.
enum UsageLevel {
    static func color(_ percent: Double) -> Color { percent >= 90 ? Color(hex: 0xFF453A) : percent >= 70 ? Color(hex: 0xFF9F0A) : Color(hex: 0x34C759) }
    static let track = Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.24)

    /// agent-i18n.js tokenAmount: 171.1K or 1.2M.
    static func tokens(_ n: Double?) -> String {
        guard let n, n.isFinite else { return "–" }
        let one = { (v: Double) in String(format: "%g", (v * 10).rounded() / 10) }
        return n >= 1e6 ? one(n / 1e6) + "M" : n >= 1000 ? one(n / 1000) + "K" : String(Int(n))
    }
    /// agent-i18n.js contextLimitLine.
    static func limitLine(_ limit: Double?, _ source: String?) -> String {
        guard let limit, limit > 0 else { return "" }
        let one = { (v: Double) in String(format: "%g", (v * 10).rounded() / 10) }
        let amount = L.isZH ? one(limit / 10000) + " 萬" : one(limit / 1000) + "k"
        return source == "autoCompact" ? L.t("自動壓縮於 ", "Auto-compacts at ") + amount : L.t("模型上限 ", "Model window ") + amount
    }
    /// agent-i18n.js autoCompactLabel / autoCompactFollow.
    static func autoCompact(_ n: Double?) -> String {
        guard let n, n > 0 else { return L.t("Claude Code 預設", "Claude Code default") }
        return L.isZH ? "\(fmt(n / 10000)) 萬 token" : "\(fmt(n / 1000))k tokens"
    }
    static func autoCompactFollow(_ n: Double?) -> String {
        let v = n.flatMap { $0 > 0 ? $0 : nil }.map { L.isZH ? "\(fmt($0 / 10000)) 萬" : "\(fmt($0 / 1000))k" } ?? L.t("預設", "default")
        return L.isZH ? "跟隨管理設定（\(v)）" : "Follow the Admin setting (\(v))"
    }
    static func fmt(_ v: Double) -> String { String(format: "%g", v) }
    /// Claude Code names the long-context variant with [1m] after the id.
    static func modelText(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "" }
        let bare = id.replacingOccurrences(of: "\\[[^\\]]*\\]$", with: "", options: .regularExpression)
        return ModelNames.label(bare) + (id.lowercased().hasSuffix("[1m]") ? " (1M)" : "")
    }
}

/// The 6 pt bar of the usage view (ContextUsagePanel.vue .cu-bar).
struct UsageBar: View {
    var percent: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(UsageLevel.track)
                Capsule().fill(UsageLevel.color(percent)).frame(width: g.size.width * min(1, max(0, percent) / 100))
            }
        }
        .frame(height: 6)
        .padding(.vertical, 6)
        .accessibilityElement()
        .accessibilityValue("\(Int(percent))%")
    }
}

/// How full the main context is, in the navbar (ContextRing.vue): the usage ring at an
/// icon's size with the percentage in the middle.
struct ContextRing: View {
    var usage: JSONValue?
    var body: some View {
        let pct = usage?["main"]?["percent"]?.double
        ZStack {
            Circle().stroke(DP.text.opacity(0.12), lineWidth: 2.8)
            if let pct {
                Circle().trim(from: 0, to: min(1, max(0, pct) / 100))
                    .stroke(UsageLevel.color(pct), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(pct))").font(.system(size: 11, weight: .semibold)).tracking(-0.2).foregroundStyle(DP.text)
            }
        }
        .padding(1.5)
        .frame(width: 32, height: 32)
        .opacity(usage?["main"]?["stale"]?.bool == true ? 0.55 : 1)
    }
}

/// 用量統計 (ContextUsagePanel.vue in AgentOverlays' usage popup): the context, the plan's
/// limits, what this agent used in all its generations, and its auto-compact setting.
struct UsageSheet: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    @Environment(\.scenePhase) private var phase
    let model: ConversationModel
    /// An admin's tap on 自動壓縮時機: Agent Profile opens at that choice.
    var openAutoCompact: () -> Void
    @State private var expanded = false
    @State private var claude: JSONValue?
    @State private var refreshing = false

    private var isAdmin: Bool { app.user?.isAdmin == true }
    private var usage: JSONValue? { model.detail?.contextUsage }
    private var raw: JSONValue? { model.detail?.raw }

    var body: some View {
        PanelStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    title("Context", first: true)
                    contextCard
                    let groups = planGroups
                    if !groups.isEmpty {
                        title(L.t("所有模型", "All models"))
                        planCard(groups)
                    }
                    if let u = model.detail?.usage, u["tokens"] != nil {
                        title(L.t("累計", "Totals"))
                        totalsCard(u)
                        SBlockFooter(text: L.t("依各模型的 token 與 API 參考價格估算，不是實際帳單；未知價格不計入金額。", "Estimated from each model's tokens and API reference prices, not an actual bill. Unknown prices are excluded.") + " " + L.t("含這個 Agent 的所有世代。", "Covers every generation of this agent."))
                            .padding(.top, -2)
                    }
                    if raw?["autoCompactApply"]?.bool == true {
                        title(L.t("自動壓縮", "Auto-compact"))
                        SRow(title: L.t("自動壓縮時機", "Auto-compact timing"), footer: L.t("只套用到這個 agent", "Applies to this agent only"), after: autoCompactText, chevron: isAdmin,
                             tap: isAdmin ? { _ in dismiss(); openAutoCompact() } : nil)
                            .padding(.horizontal, 20)
                            .accessibilityIdentifier("usage.autoCompact")
                    }
                }
                .padding(.bottom, 24)
            }
            .background(DP.page.ignoresSafeArea())
            .sheetBar(L.t("用量統計", "Usage stats")) {
                Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉用量", "Close usage"))
            } trailing: {
                Button { Task { await refresh() } } label: {
                    F7("arrow_clockwise").rotationEffect(.degrees(refreshing ? 360 : 0))
                        .animation(refreshing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: refreshing)
                }
                .accessibilityLabel(L.t("重新整理用量", "Refresh usage"))
                .accessibilityIdentifier("usage.refresh")
            }
            .task {
                // Every five minutes while it is open, and on coming back to the app (usage.js).
                while !Task.isCancelled { await loadPlan(fresh: false); try? await Task.sleep(for: .seconds(300)) }
            }
            .onChange(of: phase) { _, p in if p == .active { Task { await loadPlan(fresh: false) } } }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
    }

    private func title(_ t: String, first: Bool = false) -> some View {
        Text(t).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .padding(.horizontal, DP.hInset).padding(.top, first ? 15 : 20).padding(.bottom, 10)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { c() }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dpCard()
            .padding(.horizontal, 20)  // the PWA's inset lists sit 20 in on a phone (skin.css)
    }

    private func used(_ p: Double?) -> String { p.map { L.isZH ? "已用 \(Int($0))%" : "\(Int($0))% used" } ?? "" }
    // Lines as tall as the PWA's (F7's line height 1.4: 16.8 for 12, 19.6 for 14, 22.4 for 16; a
    // line or note right under a bar loses its 4, as the CSS margins fold into the bar's 6; measured
    // beside the home-screen PWA).
    private func note(_ t: String, color: Color = DP.text2) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(color).frame(minHeight: 16.8).padding(.top, 4).fixedSize(horizontal: false, vertical: true) }
    private func line(_ t: String) -> some View { Text(t).font(.system(size: 14)).foregroundStyle(DP.text).frame(minHeight: 19.6).padding(.top, 4) }
    private func divider() -> some View { Rectangle().fill(UsageLevel.track).frame(height: 1).padding(.vertical, 12) }

    // MARK: Context

    private var contextCard: some View {
        let main = usage?["main"].flatMap { $0.isNull ? nil : $0 }
        let subs = usage?["subagents"]?.array ?? []
        return card {
            Button { withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Text("Context window").font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
                    Spacer(minLength: 0)
                    if let p = main?["percent"]?.double { Text(used(p)).font(.system(size: 13)).foregroundStyle(DP.text2) }
                    F7("chevron_down", size: 14).foregroundStyle(DP.text3).rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .frame(minHeight: 22.4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.t(expanded ? "收起子代理" : "展開子代理", expanded ? "Fold subagents" : "Unfold subagents"))
            .accessibilityIdentifier("usage.context")
            .padding(.bottom, 2)
            if let main {
                UsageBar(percent: main["percent"]?.double ?? 0)
                // main.limit alone, as ContextUsagePanel.vue: "–" when Claude Code reported none.
                line("\(UsageLevel.tokens(main["used"]?.double)) / \(UsageLevel.tokens(main["limit"]?.double)) tokens").padding(.top, -4)
                let a = model.agent
                let m = [UsageLevel.modelText(main["model"]?.string ?? a?.sessionModel ?? a?.model), effortLabel(main["effort"]?.string ?? a?.sessionEffort ?? "")].filter { !$0.isEmpty }.joined(separator: " · ")
                if !m.isEmpty { line(m) }
                let src = main["limitSource"]?.string
                let lim = UsageLevel.limitLine(main["limit"]?.double, src)
                    + (src == "autoCompact" && main["window"]?.double != nil ? " · " + UsageLevel.limitLine(main["window"]?.double, "model") : "")
                if !lim.isEmpty { note(lim) }
                if main["stale"]?.bool == true { note(L.t("Agent 不在線，這是它上次回報的數字。", "The agent is offline; these are the numbers it last reported."), color: DP.orange) }
            } else if usage?["ownStatusLine"]?.bool == true {
                note(L.t("這個 agent 用了自己的狀態列，用量無法顯示", "This agent uses its own status line, so its usage cannot be shown"))
            } else {
                note(L.t("還沒有數字：agent 啟動並回覆後，Claude Code 會回報。", "No numbers yet: Claude Code reports them once the agent has started and answered."))
            }
            if !expanded && !subs.isEmpty {
                note(L.isZH ? "\(subs.count) 個子代理執行中" : "\(subs.count) subagent\(subs.count == 1 ? "" : "s") running")
            }
            if expanded {
                divider()
                VStack(alignment: .leading, spacing: 14) {
                    Text(L.t("子代理", "Subagents")).font(.system(size: 13, weight: .semibold)).foregroundStyle(DP.text2)
                    if subs.isEmpty { note(L.t("目前沒有執行中的子代理。", "No subagents running.")).padding(.top, -4) }
                    ForEach(Array(subs.enumerated()), id: \.offset) { _, s in
                        VStack(alignment: .leading, spacing: 0) {
                            let name = s["label"]?.string ?? s["type"]?.string ?? s["id"]?.string ?? ""
                            HStack(spacing: 8) {
                                Text(name).font(.system(size: 14)).foregroundStyle(DP.text).lineLimit(1)
                                Spacer(minLength: 0)
                                if let p = s["percent"]?.double { Text(used(p)).font(.system(size: 13)).foregroundStyle(DP.text2) }
                            }
                            UsageBar(percent: s["percent"]?.double ?? 0)
                            line("\(UsageLevel.tokens(s["used"]?.double)) / \(UsageLevel.tokens(s["window"]?.double)) tokens").padding(.top, -4)
                            let info = [s["type"]?.string ?? "", s["model"]?.string.map { UsageLevel.modelText($0) } ?? "", s["effort"]?.string.map(effortLabel) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !info.isEmpty { note(info) }
                        }
                    }
                }
            }
        }
    }

    private func effortLabel(_ e: String) -> String { ModelNames.effortLabel(e) }

    // MARK: All models (usage.js usageGroups; admin only)

    private struct Meter { let key: String; let label: String; let percent: Double; let resets: String; let stale: String }
    private struct Group { let key: String; let name: String; let note: String; let meters: [Meter] }

    private var planGroups: [Group] {
        guard isAdmin else { return [] }
        return [("claude", "Claude", claude)].compactMap { key, name, u -> Group? in
            guard let u, u.object != nil else { return nil }
            if let e = u["error"]?.string { return Group(key: key, name: name, note: UsageText.error(e, key), meters: []) }
            let meters = [("fiveHour", L.t("5 小時額度", "5-hour limit")), ("sevenDay", L.t("每週額度", "Weekly limit"))].compactMap { k, label -> Meter? in
                guard let m = u[k], let p = m["percent"]?.double else { return nil }
                return Meter(key: k, label: label, percent: p, resets: when(m["resetsAt"]?.string), stale: UsageText.stale(u, m, key))
            }
            return Group(key: key, name: name, note: "", meters: meters)
        }
    }

    /// usage.js when: the time today, else month/day and time.
    private func when(_ iso: String?) -> String {
        guard let iso, let d = ISO.date(iso) else { return "" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }

    private func planCard(_ groups: [Group]) -> some View {
        let many = groups.count > 1
        return card {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.offset) { gi, g in
                    if !g.note.isEmpty {
                        if gi > 0 { divider() }
                        note((many ? g.name + " · " : "") + g.note).padding(.top, -4)
                    }
                    ForEach(Array(g.meters.enumerated()), id: \.offset) { mi, m in
                        if gi > 0 || mi > 0 || !g.note.isEmpty { divider() }
                        HStack(spacing: 8) {
                            Text((many ? g.name + " · " : "") + m.label).font(.system(size: 14, weight: .medium)).foregroundStyle(DP.text)
                            Spacer(minLength: 0)
                            Text(used(m.percent)).font(.system(size: 13)).foregroundStyle(DP.text2)
                        }
                        .frame(minHeight: 19.6)
                        UsageBar(percent: m.percent)
                        if !m.resets.isEmpty { note(L.isZH ? "\(m.resets) 重置" : "Resets \(m.resets)").padding(.top, -4) }
                        if !m.stale.isEmpty { note(m.stale, color: DP.orange) }
                    }
                }
            }
        }
    }

    // MARK: Totals (agentOperation.js usageRows)

    private func totalsCard(_ u: JSONValue) -> some View {
        let t = u["tokens"]
        func n(_ v: JSONValue?) -> String { (v?.double ?? 0).formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0))) }
        let cost: String = {
            let unpriced = u["unpriced"]?.double ?? 0, turns = u["turns"]?.double ?? 0, usd = u["costUSD"]?.double ?? 0
            if unpriced > 0 && unpriced == turns { return L.t("未計價", "Not priced") }
            let amount = "US$" + String(format: usd < 1 ? "%.4f" : "%.2f", usd)
            return unpriced > 0 ? amount + " · " + L.t("部分未計價", "Partially priced") : amount
        }()
        let rows = [(L.t("累計 token", "Total tokens"), n(t?["total"])), (L.t("輸入 / 輸出", "Input / output"), n(t?["input"]) + " / " + n(t?["output"])),
                    (L.t("快取 讀 / 寫", "Cache read / write"), n(t?["cacheRead"]) + " / " + n(t?["cacheWrite"])), (L.t("回合數", "Model turns"), n(u["turns"])), (L.t("估算費用", "Estimated cost"), cost)]
        return card {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                if i > 0 { divider() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(r.0).font(.system(size: 16)).foregroundStyle(DP.text)
                    Spacer(minLength: 0)
                    Text(r.1).font(.system(size: 13)).monospacedDigit().foregroundStyle(DP.text2).multilineTextAlignment(.trailing)
                }
                .frame(minHeight: 22.4)
            }
        }
    }

    /// As Agent Profile's row says it: its own, or following the admin page, and whether a
    /// restart is still owed.
    private var autoCompactText: String {
        let r = raw
        let own = r?["autoCompactOwn"]?.bool == true
        return (own ? UsageLevel.autoCompact(r?["autoCompact"]?.double) : UsageLevel.autoCompactFollow(r?["autoCompactDefault"]?.double))
            + (r?["autoCompactPending"]?.bool == true ? L.t("（重新啟動後套用）", " (applies after a restart)") : "")
    }

    private func loadPlan(fresh: Bool) async {
        guard isAdmin else { return }
        let q: [String: String?] = fresh ? ["fresh": "1"] : [:]
        // A read that failed keeps the numbers there are.
        if let c = try? await app.client.get("claude-usage", query: q, as: JSONValue.self) { claude = c }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        async let a: Void = model.load(app)
        async let b: Void = loadPlan(fresh: true)
        _ = await (a, b)
    }
}
