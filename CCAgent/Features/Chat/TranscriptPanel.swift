import SwiftUI

/// Transcript 檢視 (TranscriptInspector.vue), a computer's side panel for an admin's Claude
/// agent: with no bubble chosen, the subagents it started; with one, what that turn sent
/// to the model and what came back. Close at the left, back to the overview at the right.
struct TranscriptPanel: View {
    @Environment(AppState.self) private var app
    let agentId: String
    /// The bubble chosen in the chat; nil is the overview.
    let messageId: String?
    var back: () -> Void = {}
    private var dismiss = PanelDismiss()
    @State private var data: JSONValue?
    @State private var busy = false
    @State private var error: String?
    @State private var subagents: [JSONValue] = []
    @State private var openSub: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: { F7("xmark", size: 22).frame(width: 36, height: 36) }
                    .buttonStyle(.plain).accessibilityLabel(L.t("關閉 Transcript 檢視", "Close the transcript inspector"))
                Text(messageId != nil ? L.t("這一輪", "This exchange") : L.t("Transcript 檢視", "Transcript inspector"))
                    .font(.system(size: 17, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity)
                if messageId != nil {
                    Button { back() } label: { F7("arrow_uturn_left", size: 22).frame(width: 36, height: 36) }
                        .buttonStyle(.plain).accessibilityLabel(L.t("回到總覽", "Back to the overview"))
                } else { Color.clear.frame(width: 36, height: 36) }
            }
            .foregroundStyle(DP.text)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 1) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if busy { ProgressView().padding(.vertical, 24).frame(maxWidth: .infinity) }
                    else if let error { Text(error).font(.system(size: 15)).foregroundStyle(DP.red).padding(.vertical, 24) }
                    else if let d = data { turn(d) }
                    else { overview }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(DP.page.ignoresSafeArea())
        .task(id: messageId) { await load() }
        .accessibilityIdentifier("transcript.panel")
    }

    private func load() async {
        data = nil; error = nil
        guard let id = messageId else {
            busy = false
            // Still reading some in the background (loading): asked again shortly, a few times.
            for _ in 0..<10 {
                guard let r = try? await app.client.get("conversations/\(agentId)/subagents", as: JSONValue.self) else { subagents = []; return }
                subagents = r["subagents"]?.array ?? []
                if r["loading"]?.bool != true || Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(1500))
            }
            return
        }
        busy = true
        do {
            let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            data = try await app.client.get("conversations/\(agentId)/messages/\(enc)/transcript", as: JSONValue.self)
        } catch { self.error = errorText(error) }
        busy = false
    }

    // MARK: overview

    @ViewBuilder private var overview: some View {
        if !subagents.isEmpty {
            let sum = subagents.reduce(0.0) { $0 + ($1["costUSD"]?.double ?? 0) }
            HStack(alignment: .firstTextBaseline) {
                Text(L.t("子代理", "Subagents") + "（\(subagents.count)）").font(.system(size: 15, weight: .semibold))
                Spacer()
                if sum > 0 { Text(L.t("合計", "Total") + " $" + String(format: "%.2f", sum)).font(.system(size: 12)).foregroundStyle(DP.text2).monospacedDigit() }
            }
            .padding(.top, 14).padding(.bottom, 8)
            ForEach(Array(subagents.enumerated()), id: \.offset) { _, a in sub(a) }
        } else {
            Text(L.t("這個 agent 還沒有啟動過子代理。", "This agent has not started a subagent yet.")).font(.system(size: 12)).foregroundStyle(DP.text2).padding(.top, 14)
        }
        Text(L.t("點任何一則對話泡泡，這裡會顯示那一輪送給模型的內容與模型的輸出。", "Tap any message to see what that exchange sent to the model and what it sent back."))
            .font(.system(size: 12)).foregroundStyle(DP.text2).padding(.top, 16).lineSpacing(3)
    }

    private func sub(_ a: JSONValue) -> some View {
        let key = (a["generation"]?.string ?? a["generation"]?.int.map(String.init) ?? "") + ":" + (a["id"]?.string ?? "")
        let open = openSub == key
        return VStack(alignment: .leading, spacing: 5) {
            Button { openSub = open ? nil : key } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(a["type"]?.string ?? L.t("子代理", "Subagent")).font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(Color.gray.opacity(0.32)))
                        Spacer()
                        if !(a["unpriced"]?.bool == true && (a["costUSD"]?.double ?? 0) == 0) {
                            Text("$" + String(format: "%.2f", a["costUSD"]?.double ?? 0)).font(.system(size: 13)).monospacedDigit()
                        }
                        F7(open ? "chevron_up" : "chevron_down", size: 13).foregroundStyle(DP.text2)
                    }
                    if let t = a["task"]?.string, !t.isEmpty { Text(t).font(.system(size: 15)).multilineTextAlignment(.leading) }
                    Text(subLine(a)).font(.system(size: 12)).foregroundStyle(DP.text2).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(L.t("交辦內容", "Asked to do")).font(.system(size: 12)).foregroundStyle(DP.text2).padding(.top, 5)
                pre(a["prompt"]?.string ?? "")
                Text(L.t("回報", "Reported back")).font(.system(size: 12)).foregroundStyle(DP.text2).padding(.top, 4)
                pre(a["result"]?.string ?? L.t("還沒有回報", "No report yet"))
            }
        }
        .foregroundStyle(DP.text)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.gray.opacity(0.16)))
        .padding(.bottom, 10)
    }

    private func subLine(_ a: JSONValue) -> String {
        var parts: [String] = []
        if let s = ISO.date(a["startedAt"]?.string) {
            let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; parts.append(f.string(from: s))
            if let e = ISO.date(a["endedAt"]?.string), e > s { parts.append(ConversationView.duration(Int(e.timeIntervalSince(s).rounded()))) }
        }
        parts.append(L.t("工具呼叫", "Tool calls") + " " + Self.n(a["tools"]?.double))
        let models = (a["models"]?.array ?? []).compactMap(\.string).map { ModelNames.label($0) }
        if !models.isEmpty { parts.append(models.joined(separator: L.t("、", ", "))) }
        return parts.joined(separator: " · ")
    }

    // MARK: one turn

    @ViewBuilder private func turn(_ d: JSONValue) -> some View {
        let t = d["tokens"] ?? .object([:])
        let cells = Self.cells(d, t, elapsed(d))
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.0).font(.system(size: 13)).foregroundStyle(DP.text2)
                    Text(c.1).font(.system(size: 16)).monospacedDigit()
                }
            }
        }
        .padding(.top, 12).padding(.bottom, 16)
        if d["partialFile"]?.bool == true { note(L.t("這份 transcript 過大，只讀取了尾端。", "This transcript is too large to read whole; only its tail was read.")) }
        ForEach(Array((d["records"]?.array ?? []).enumerated()), id: \.offset) { i, r in record(r, i) }
        if d["truncated"]?.bool == true { note(L.t("這一輪的紀錄過多，只顯示前面的部分。", "This exchange has too many records to show them all.")) }
    }

    private static func cells(_ d: JSONValue, _ t: JSONValue, _ took: String?) -> [(String, String)] {
        var c: [(String, String)] = []
        c.append((L.t("輸入 / 輸出", "Input / output"), n(t["input"]?.double) + " / " + n(t["output"]?.double)))
        c.append((L.t("快取 讀 / 寫", "Cache read / write"), n(t["cacheRead"]?.double) + " / " + n(t["cacheWrite"]?.double)))
        var total = 0.0
        for k in ["input", "output", "cacheRead", "cacheWrite"] { total += t[k]?.double ?? 0 }
        c.append((L.t("這一輪 token", "Tokens this exchange"), n(total)))
        c.append((L.t("估算費用", "Estimated cost"), cost(d)))
        c.append((L.t("工具呼叫", "Tool calls"), n(d["tools"]?.double)))
        if let took { c.append((L.t("耗時", "Elapsed"), took)) }
        let gen: String = d["generation"]?.int.map { String($0) } ?? d["generation"]?.string ?? ""
        c.append((L.t("第幾代", "Generation"), gen))
        return c
    }

    private func record(_ r: JSONValue, _ i: Int) -> some View {
        let role = i == 0 ? L.t("送給模型的內容", "Sent to the model") : r["role"]?.string == "assistant" ? L.t("模型輸出", "Model output") : L.t("工具回傳", "Tool result")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(role).font(.system(size: 15, weight: .semibold))
                if let m = r["model"]?.string { Text(m).font(.system(size: 12)).foregroundStyle(DP.text2) }
                if let u = r["usage"], u != .null { Text(usageLine(u)).font(.system(size: 12)).foregroundStyle(DP.text2).monospacedDigit() }
            }
            .padding(.bottom, 6)
            ForEach(Array((r["blocks"]?.array ?? []).enumerated()), id: \.offset) { _, b in
                VStack(alignment: .leading, spacing: 4) {
                    if let n = b["name"]?.string { Text(n).font(.system(size: 12)).foregroundStyle(DP.text2) }
                    else if let ty = b["type"]?.string, ty != "text" { Text(["thinking": L.t("思考", "Thinking"), "tool_result": L.t("結果", "Result")][ty] ?? ty).font(.system(size: 12)).foregroundStyle(DP.text2) }
                    pre(b["text"]?.string ?? "", error: b["isError"]?.bool == true)
                    if let c = b["clipped"]?.double { note(L.t("內容過長，已截斷；原長", "Truncated; full length") + " " + Self.n(c)) }
                }
                .padding(.bottom, 8)
            }
        }
        .padding(.leading, r["sidechain"]?.bool == true ? 10 : 0)
        .overlay(alignment: .leading) { if r["sidechain"]?.bool == true { Rectangle().fill(DP.text.opacity(0.12)).frame(width: 2) } }
        .padding(.bottom, 16)
    }

    private func pre(_ s: String, error: Bool = false) -> some View {
        ScrollView {
            Text(s).font(.system(size: 13, design: .monospaced)).lineSpacing(4).textSelection(.enabled)
                .foregroundStyle(error ? DP.red : DP.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(DP.agentBubble))
    }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 12)).foregroundStyle(DP.text2).padding(.top, 6) }

    private func usageLine(_ u: JSONValue) -> String {
        var p = [L.t("輸入", "in") + " " + Self.n(u["input"]?.double), L.t("輸出", "out") + " " + Self.n(u["output"]?.double)]
        if let c = u["cacheRead"]?.double, c > 0 { p.append(L.t("快取讀", "cache read") + " " + Self.n(c)) }
        if let c = u["cacheWrite"]?.double, c > 0 { p.append(L.t("快取寫", "cache write") + " " + Self.n(c)) }
        return p.joined(separator: " · ")
    }
    private func elapsed(_ d: JSONValue) -> String? {
        guard let f = ISO.date(d["from"]?.string), let t = ISO.date(d["to"]?.string), t > f else { return nil }
        return ConversationView.duration(Int(t.timeIntervalSince(f).rounded()))
    }
    static func n(_ v: Double?) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: v ?? 0)) ?? "0"
    }
    /// usageCost.js estimatedCost.
    static func cost(_ d: JSONValue) -> String {
        let usd = d["costUSD"]?.double ?? 0, unpriced = d["unpriced"]?.double ?? 0, turns = d["turns"]?.double ?? 0
        if unpriced > 0 && unpriced == turns { return L.t("未計價", "Not priced") }
        let amount = "US$" + String(format: "%.4f", usd)
        return unpriced > 0 ? amount + " · " + L.t("部分未計價", "Partially priced") : amount
    }
}
