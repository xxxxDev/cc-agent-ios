import SwiftUI

/// SchedulesPage.vue's schedule sheet: new, edit or approve. A script, check or feed shows
/// what it will do first; then the fields, the script itself (read only), how it runs, the
/// frequency, a last day and quiet hours, what happens when the agent is not running, a
/// trial run, the run history and the actions. ✕ asks first about unsaved changes.
struct ScheduleSheet: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    let schedule: Schedule?
    let agents: [ScheduleAgent]
    let checks: [ScheduleCheck]
    let canEdit: Bool
    var reload: () async -> [Schedule]
    var openRun: (String, String) -> Void
    var done: () async -> Void

    enum Mode { case new, edit, approve }
    private var mode: Mode { schedule == nil ? .new : schedule!.isPending ? .approve : .edit }
    private var editable: Bool { canEdit }

    @State private var kind = "agent"
    @State private var conversationId = ""
    @State private var name = ""
    @State private var prompt = ""
    @State private var whenPaused = "start"
    @State private var freq = EditableFrequency()
    @State private var checkId = ""
    @State private var feedUrl = ""
    @State private var onResult = "push"
    @State private var domainsText = ""
    @State private var timeout = "60"
    @State private var until = ""
    @State private var quietOn = false
    @State private var quietFrom = "22:00"
    @State private var quietTo = "07:00"
    @State private var runs: [JSONValue] = []
    @State private var waiting = false
    @State private var running = false
    @State private var opened = ""
    @State private var saving = false
    @State private var testing = false
    @State private var trial: JSONValue?
    @State private var trialJSON: String?
    @State private var openOutputs: Set<Int> = []
    @State private var askClose = false
    @State private var askReject = false
    @State private var askDelete = false
    @State private var alert: String?
    @State private var toast: String?
    @State private var following: Task<Void, Never>?

    private var isScript: Bool { kind == "script" }
    private var isCheck: Bool { kind == "check" }
    private var isFeed: Bool { kind == "feed" }
    private var runsAlone: Bool { isScript || isCheck || isFeed }
    private var script: JSONValue? { schedule?.script }
    private var checkInfo: ScheduleCheck? { isCheck ? checks.first { $0.id == checkId } : nil }
    private var feedOk: Bool { let u = URL(string: feedUrl.trimmingCharacters(in: .whitespaces)); return ["http", "https"].contains(u?.scheme ?? "") && u?.host != nil }
    private var domains: (domains: [String], bad: [String]) { Sched.parseDomains(isScript ? domainsText : "") }
    private var domainError: String {
        if !domains.bad.isEmpty { return L.t("不是網站名稱：", "Not a site name: ") + domains.bad.joined(separator: L.t("、", ", ")) }
        return domains.domains.count > Sched.maxDomains ? L.t("最多 10 個網站", "Up to 10 sites") : ""
    }
    private var checkMissing: Bool { isCheck && (schedule?.check?["missing"]?.bool == true || (!checkId.isEmpty && !checks.isEmpty && checkInfo == nil)) }
    private var checkCommand: String {
        let cmd = schedule?.check?["command"]?.array?.compactMap(\.string) ?? checkInfo?.command ?? []
        return cmd.map(Self.shown).joined(separator: " ")
    }
    /// One argument as the admin reads it: with a space or a quote in it as JSON.stringify writes
    /// it, so it cannot pass for two arguments or hide a line.
    static func shown(_ a: String) -> String {
        guard a.range(of: "[\\s'\"]", options: .regularExpression) != nil,
              let d = try? JSONSerialization.data(withJSONObject: a, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return a }
        return String(decoding: d, as: UTF8.self)
    }
    private var runTimeout: Int? { isScript ? (Sched.timeoutFor(timeout) ?? script?["timeoutSeconds"]?.int) : checkInfo?.timeoutSeconds }

    private var ready: Bool {
        guard !conversationId.isEmpty, !name.trimmingCharacters(in: .whitespaces).isEmpty, freq.value != nil else { return false }
        if !until.isEmpty && !Sched.validDate(until) { return false }
        if quietOn && (!Sched.validTime(quietFrom) || !Sched.validTime(quietTo) || quietFrom == quietTo) { return false }
        if isScript { return domainError.isEmpty && Sched.timeoutFor(timeout) != nil }
        if isCheck { return !checkId.isEmpty }
        if isFeed { return feedOk }
        return !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var state: String {
        [conversationId, name, prompt, whenPaused, "\(freq)", kind, checkId, feedUrl, onResult, domainsText, timeout, until, String(quietOn), quietFrom, quietTo].joined(separator: "\u{1}")
    }
    private var dirty: Bool { editable && !opened.isEmpty && state != opened }

    private var title: String {
        switch mode {
        case .new: return L.t("新增排程", "New schedule")
        case .approve: return L.t("核准排程", "Approve schedule")
        case .edit: return editable ? L.t("編輯排程", "Edit schedule") : L.t("排程", "Schedule")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if runsAlone { impact }
                    if mode == .approve, let r = schedule?.reason, !r.isEmpty {
                        blockTitle(L.t("Agent 的理由", "The agent's reason"), first: !runsAlone)
                        Text(r).font(.system(size: 14)).lineSpacing(5).foregroundStyle(DP.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 17.3)
                            .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.cardSolid))
                            .padding(.horizontal, 16)
                    }
                    fields.padding(.top, runsAlone || (mode == .approve && !(schedule?.reason ?? "").isEmpty) ? 35 : 33)
                    if isScript { scriptBlock }
                    if runsAlone { runSettings }
                    frequencyBlock
                    limitsBlock
                    if !runsAlone || onResult == "agent" { pausedBlock }
                    if runsAlone && editable && schedule != nil { trialBlock }
                    if !runs.isEmpty { runsBlock }
                    actions
                }
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .softTopEdge()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { if dirty { askClose = true } else { dismiss() } } label: { F7("xmark") }
                        .buttonStyle(NavFaceStyle())
                        .accessibilityLabel(L.t("關閉", "Close"))
                        .accessibilityIdentifier("schedule.close")
                }.ownFace()
                if editable {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Task { await save() } } label: { Text(mode == .approve ? L.t("核准", "Approve") : L.t("保存", "Save")).font(.system(size: 17)).fixedSize() }
                            .buttonStyle(NavFaceStyle(words: true))
                            .disabled(!ready || saving)
                            .accessibilityIdentifier("schedule.save")
                    }.ownFace()
                }
            }
            .pushDismissDisabled(dirty) { askClose = true }  // a pull does not drop unsaved changes
            .alert(L.t("有未保存的修改，要放棄嗎？", "There are unsaved changes. Discard them?"), isPresented: $askClose) {
                Button(L.t("繼續編輯", "Keep editing"), role: .cancel) {}
                Button(L.t("放棄修改", "Discard"), role: .destructive) { dismiss() }
            }
            .alert(L.t("拒絕", "Deny"), isPresented: $askReject) {
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await reject() } }
            } message: { Text(L.t("拒絕這個排程建議？它會被移除。", "Reject this suggested schedule? It will be removed.")) }
            .alert(L.t("刪除排程", "Delete schedule"), isPresented: $askDelete) {
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await remove() } }
            } message: { Text(L.t("刪除這個排程？之後不會再送出。", "Delete this schedule? It will not be sent again.")) }
            .alert("", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
                Button(L.t("好", "OK"), role: .cancel) {}
            } message: { Text(alert ?? "") }
            .overlay(alignment: .bottom) { if let toast { ToastView(text: toast) } }
        }
        .tint(DP.accent)
        .interactiveDismissDisabled(dirty)
        .presentationDragIndicator(.visible)
        .task { start() }
        .onDisappear { following?.cancel() }
    }

    // MARK: Blocks

    private func blockTitle(_ t: String, first: Bool = false) -> some View {
        Text(t).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .padding(.horizontal, DP.hInset).padding(.top, first ? 33.7 : 35).padding(.bottom, 10)
    }

    private func footer(_ t: String) -> some View {
        Text(t).font(.system(size: 14)).lineSpacing(5.6).foregroundStyle(DP.text2)
            .padding(.horizontal, DP.hInset).padding(.top, 10)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// One field card of the sheet: 64 pt with the 12 pt label over the value, or 44 pt
    /// for a plain row.
    private func card<C: View>(_ content: C) -> some View {
        content
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dpCard()
            .padding(.horizontal, DP.hInset)
    }

    private func labeled<C: View>(_ label: String, error: String? = nil, @ViewBuilder _ value: () -> C) -> some View {
        card(VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 12)).foregroundStyle(DP.text).frame(height: 16).padding(.top, 8)
            value().font(.system(size: 16)).foregroundStyle(DP.text).frame(minHeight: 40, alignment: .leading)
            if let error, !error.isEmpty { Text(error).font(.system(size: 12)).foregroundStyle(Color(hex: 0xFF453A)).padding(.bottom, 8) }
        })
    }

    private func plain<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        card(HStack(spacing: 0) { content() }.font(.system(size: 17)).foregroundStyle(DP.text).frame(minHeight: 44))
    }

    /// A select row (f7 list-input type=select): the chosen option and a small triangle.
    private func picker(_ label: String, _ value: Binding<String>, _ options: [(String, String)], disabled: Bool = false, id: String) -> some View {
        labeled(label) {
            Menu {
                ForEach(options, id: \.0) { o in Button(o.1) { value.wrappedValue = o.0 } }
            } label: {
                HStack {
                    Text(options.first { $0.0 == value.wrappedValue }?.1 ?? "").foregroundStyle(DP.text)
                    Spacer()
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 6)).foregroundStyle(DP.text2)
                }
                .contentShape(Rectangle())
            }
            .disabled(disabled || !editable)
            .accessibilityIdentifier(id)
        }
    }

    private var impact: some View {
        VStack(alignment: .leading, spacing: 10) {
            blockTitle(isCheck ? L.t("這個檢查會", "This check will") : isFeed ? L.t("這個訂閱會", "This feed will") : L.t("這個腳本會", "This script will"), first: true)
                .padding(.bottom, -10)
            if isCheck {
                impactRow("checkmark_shield", L.t("執行：內建檢查「\(checkInfo?.name ?? schedule?.check?["name"]?.string ?? checkId)」（由你在本機設定，不在沙盒內）", "Runs: the built-in check \"\(checkInfo?.name ?? schedule?.check?["name"]?.string ?? checkId)\" (set up by you on this machine, not in the sandbox)"))
                if !checkCommand.isEmpty { impactRow("chevron_left_slash_chevron_right", checkCommand, mono: true) }
                if schedule?.check?["changed"]?.bool == true { impactRow("exclamationmark_triangle_fill", L.t("這個檢查的指令在核准後改過，排程已停止執行；重新存檔即以現在的指令核准。", "This check's command changed after approval, so the schedule has stopped; saving again approves the current command."), danger: true) }
                if checkMissing { impactRow("exclamationmark_triangle_fill", L.t("你的本機設定裡已經沒有這個檢查，時間到時不會執行。", "This check is no longer in your local settings; it will not run when due."), danger: true) }
            }
            if isFeed {
                impactRow("globe", feedOk ? L.t("會讀取：", "Read: ") + Sched.host(feedUrl.trimmingCharacters(in: .whitespaces)) : L.t("填好 RSS 網址後才會讀取", "Reads the feed once its URL is filled in"))
                impactRow("sparkles", L.t("只把沒看過的新文章交給 Agent，第一次交最新 3 篇", "Hand only unseen entries to the agent; the newest 3 the first time"))
            }
            if isScript {
                impactRow("globe", domains.domains.isEmpty ? L.t("不會連網", "Not use the network") : L.t("會連線：", "Connect to: ") + domains.domains.joined(separator: L.t("、", ", ")))
            }
            impactRow(onResult == "agent" ? "bubble_left" : "bell", onResult == "agent" ? L.t("結果：交給 Agent 處理", "Result: handed to the agent") : L.t("結果：推播給你", "Result: sent to you as a notification"))
            if onResult != "agent" { impactRow("moon_zzz", L.t("不會叫醒 Agent", "Not wake the agent")) }
            if let t = runTimeout { impactRow("timer", L.t("時間上限：", "Time limit: ") + Sched.seconds(Double(t))) }
        }
    }

    private func impactRow(_ icon: String, _ text: String, mono: Bool = false, danger: Bool = false) -> some View {
        card(HStack(spacing: 16) {
            F7(icon, size: 20).foregroundStyle(danger ? Color(hex: 0xFF453A) : DP.accent).frame(width: 20)
            Text(text).font(mono ? .system(size: 12, design: .monospaced) : .system(size: 17)).lineSpacing(mono ? 2 : 0)
                .foregroundStyle(danger ? Color(hex: 0xFF453A) : DP.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
        }
        .frame(minHeight: 44))
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mode == .new {
                picker(L.t("種類", "Kind"), $kind, [("agent", L.t("傳訊息給 Agent", "Message the agent")), ("feed", L.t("RSS 訂閱", "RSS feed"))] + (checks.isEmpty ? [] : [("check", L.t("內建檢查", "Built-in check"))]), id: "schedule.kind")
                    .onChange(of: kind) { _, k in
                        if k == "feed" { onResult = "agent" } else if k == "check" && onResult == "agent" { onResult = "push" }
                    }
                picker("Agent", $conversationId, [("", L.t("選擇 Agent", "Choose an agent"))].filter { _ in conversationId.isEmpty } + agents.map { ($0.id, $0.title ?? "") }, id: "schedule.agent")
            } else {
                plain {
                    Text("Agent")
                    Spacer(minLength: 12)
                    Text(agents.first { $0.id == conversationId }?.title ?? schedule?.agentTitle ?? "").foregroundStyle(DP.text2).lineLimit(1)
                }
            }
            labeled(L.t("名稱", "Name")) {
                TextField("", text: $name, prompt: inputPrompt(L.t("例如：每天早上整理信件", "e.g. Sort the mail every morning")))
                    .disabled(!editable)
                    .onChange(of: name) { _, v in if v.count > 80 { name = String(v.prefix(80)) } }
                    .accessibilityIdentifier("schedule.name")
            }
            if !runsAlone {
                labeled(L.t("指示", "Instruction")) {
                    TextField("", text: $prompt, prompt: inputPrompt(L.t("時間到時送進這個 Agent 對話的文字", "The text sent into this agent's conversation when it is due")), axis: .vertical)
                        .lineLimit(2...12).lineSpacing(6.4).padding(.vertical, 9)
                        .disabled(!editable)
                        .onChange(of: prompt) { _, v in if v.count > 8000 { prompt = String(v.prefix(8000)) } }
                        .accessibilityIdentifier("schedule.prompt")
                }
            }
        }
    }

    @ViewBuilder private var scriptBlock: some View {
        let source = script?["source"]?.string ?? ""
        let lines = source.components(separatedBy: "\n")
        let digits = String(lines.count).count
        blockTitle(L.t("腳本", "Script"))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(Sched.interpreters[script?["interpreter"]?.string ?? ""] ?? script?["interpreter"]?.string ?? "").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button { UIPasteboard.general.string = source; flash(L.t("已複製", "Copied")) } label: {
                    HStack(spacing: 4) { F7("doc_on_doc", size: 17); Text(L.t("複製", "Copy")).font(.system(size: 15)) }
                }
                .buttonStyle(.plain)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(i + 1)").foregroundStyle(DP.text3).frame(width: CGFloat(digits) * 7.6, alignment: .trailing)
                            Text(line.isEmpty ? " " : line).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }
                        .lineSpacing(6)
                    }
                }
                .font(.system(size: 12.5, design: .monospaced))
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 10).fill(DP.text.opacity(0.07)))
            Text(L.t("指紋", "Fingerprint") + " " + Sched.shortHash(script?["hash"]?.string))
                .font(.system(size: 13, design: .monospaced)).foregroundStyle(DP.text2)
        }
        .foregroundStyle(DP.text)
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
        .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.cardSolid))
        .padding(.horizontal, 16)
        footer(L.t("腳本內容不能在這裡修改；要改請讓 Agent 重新提議。", "The script cannot be changed here; to change it, ask the agent to propose it again."))
    }

    @ViewBuilder private var runSettings: some View {
        blockTitle(L.t("執行方式", "How it runs"))
        VStack(alignment: .leading, spacing: 10) {
            if isCheck && mode == .new {
                picker(L.t("內建檢查", "Built-in check"), $checkId, [("", L.t("選擇檢查", "Choose a check"))].filter { _ in checkId.isEmpty } + checks.map { ($0.id, $0.name ?? $0.id) }, id: "schedule.check")
                    .onChange(of: checkId) { was, id in
                        let old = checks.first { $0.id == was }?.name
                        if let n = checks.first(where: { $0.id == id })?.name, name.trimmingCharacters(in: .whitespaces).isEmpty || name == old { name = n }
                    }
                if let d = checkInfo?.description, !d.isEmpty { footer(d).padding(.top, -10) }
            }
            if isScript {
                labeled(L.t("允許連線的網站", "Sites it may reach"), error: domainError) {
                    TextField("", text: $domainsText, prompt: inputPrompt(L.t("一行一個，例如 feeds.example.com；留空就不連網", "One per line, e.g. feeds.example.com; leave empty for no network")), axis: .vertical)
                        .lineLimit(1...10).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!editable)
                }
                labeled(L.t("時間上限（秒）", "Time limit (seconds)"), error: Sched.timeoutFor(timeout) == nil ? L.t("須為 5–600 秒", "Must be 5–600 seconds") : nil) {
                    TextField("60", text: $timeout).keyboardType(.numberPad).disabled(!editable).numberArrows($timeout, 5...600, shown: editable)
                }
            }
            if isFeed {
                labeled(L.t("RSS 網址", "Feed URL"), error: !feedUrl.trimmingCharacters(in: .whitespaces).isEmpty && !feedOk ? L.t("要是 http 或 https 的網址", "Must be an http or https URL") : nil) {
                    TextField("https://example.com/feed.xml", text: $feedUrl).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!editable)
                        .accessibilityIdentifier("schedule.feed")
                }
            }
            if !isFeed {
                picker(L.t("結果", "Result"), $onResult, [("push", L.t("推播給你", "Notify you")), ("agent", L.t("交給 Agent", "Hand to the agent"))], id: "schedule.result")
            }
            if onResult == "agent" {
                labeled(L.t("交給 Agent 時的指示", "Instruction for the agent")) {
                    TextField("", text: $prompt, prompt: inputPrompt(isFeed ? L.t("留空就是：整理新文章的重點告訴我", "Empty means: sum up the new entries for me") : L.t("Agent 收到結果後要做什麼", "What the agent should do with the result")), axis: .vertical)
                        .lineLimit(2...10).lineSpacing(6.4).padding(.vertical, 4).disabled(!editable)
                        .onChange(of: prompt) { _, v in if v.count > 4000 { prompt = String(v.prefix(4000)) } }
                }
            }
        }
    }

    @ViewBuilder private var frequencyBlock: some View {
        blockTitle(L.t("頻率", "Frequency"))
        VStack(alignment: .leading, spacing: 10) {
            picker(L.t("頻率", "Frequency"), Binding(get: { freq.type }, set: { t in
                if t == "weekly" && freq.type == "weekdays" { freq.days = Sched.weekdays }
                freq.type = t
            }), [("daily", L.t("每天", "Daily")), ("weekdays", L.t("週一到週五", "Monday to Friday")), ("weekly", L.t("每週", "Weekly")), ("monthly", L.t("每月", "Monthly")), ("interval", L.t("每隔幾小時", "Every few hours")), ("dates", L.t("指定日期", "Set dates"))], id: "schedule.type")
            if freq.type == "dates" {
                ForEach(freq.dates.indices, id: \.self) { i in
                    labeled(i == 0 ? L.t("日期", "Date") : L.t("日期", "Date") + " \(i + 1)") {
                        HStack {
                            DayField(value: Binding(get: { freq.dates.indices.contains(i) ? freq.dates[i] : "" }, set: { if freq.dates.indices.contains(i) { freq.dates[i] = $0 } }), editable: editable)
                            if editable && freq.dates.count > 1 { removeButton(L.t("移除這個日期", "Remove this date")) { freq.dates.remove(at: i) } }
                        }
                    }
                }
                if editable && freq.dates.count < Sched.maxDates { addRow(L.t("再加一個日期", "Add another date")) { freq.dates.append("") } }
            }
            if freq.type == "weekly" {
                card(HStack(spacing: 4) {
                    ForEach(Sched.weekOrder, id: \.self) { d in
                        let on = freq.days.contains(d)
                        Button { if on { freq.days.removeAll { $0 == d } } else { freq.days.append(d) } } label: {
                            Text(Sched.weekdayLabel(d)).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(on ? DP.onAccent : DP.accent)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(Capsule().fill(on ? DP.accent : Color.clear))
                                .overlay(Capsule().stroke(DP.accent, lineWidth: on ? 0 : 2))
                        }
                        .buttonStyle(.plain).disabled(!editable)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 10))
            }
            if freq.type == "monthly" {
                picker(L.t("每月幾號", "Day of the month"), Binding(get: { String(freq.day) }, set: { freq.day = Int($0) ?? 1 }), (1...31).map { (String($0), L.english ? String($0) : "\($0) 日") }, id: "schedule.day")
            }
            if freq.type != "interval" {
                ForEach(freq.times.indices, id: \.self) { i in
                    labeled(i == 0 ? L.t("時間", "Time") : L.t("時間", "Time") + " \(i + 1)") {
                        HStack {
                            TimeField(value: Binding(get: { freq.times.indices.contains(i) ? freq.times[i] : "" }, set: { if freq.times.indices.contains(i) { freq.times[i] = $0 } }), editable: editable)
                            if editable && freq.times.count > 1 { removeButton(L.t("移除這個時間", "Remove this time")) { freq.times.remove(at: i) } }
                        }
                    }
                }
                if editable && freq.times.count < 6 { addRow(L.t("再加一個時間", "Add another time")) { freq.times.append(freq.times.last ?? "09:00") } }
            } else {
                labeled(L.t("每隔幾小時", "Every few hours")) {
                    TextField("6", text: $freq.hours).keyboardType(.numberPad).disabled(!editable).numberArrows($freq.hours, 1...168, shown: editable)
                }
            }
        }
    }

    private func removeButton(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { F7("minus_circle_fill", size: 20).foregroundStyle(Color(hex: 0xFF453A)) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func addRow(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            plain { HStack(spacing: 6) { F7("plus_circle", size: 18); Text(label) }; Spacer() }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var limitsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeled(L.t("到期日", "Last day"), error: !until.isEmpty && !Sched.validDate(until) ? L.t("日期不正確", "Not a valid date") : nil) {
                DayField(value: $until, editable: editable)
            }
            plain {
                Text(L.t("安靜時段", "Quiet hours"))
                Spacer()
                Toggle("", isOn: $quietOn).toggleStyle(DPToggleStyle()).disabled(!editable)
                    .accessibilityLabel(L.t("安靜時段", "Quiet hours"))
            }
            if quietOn {
                labeled(L.t("從", "From")) { TimeField(value: $quietFrom, editable: editable) }
                labeled(L.t("到", "To"), error: quietFrom == quietTo ? L.t("開始與結束要不同", "Start and end must differ") : nil) { TimeField(value: $quietTo, editable: editable) }
            }
        }
        .padding(.top, 35)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(until.isEmpty ? L.t("到期日留空就不會到期。", "Leave the last day empty to keep it running.") : L.t("到期日當天之後就不再執行。", "It stops running after its last day."))
            if !until.isEmpty && editable { Button(L.t("改成不到期", "Remove the last day")) { until = "" }.foregroundStyle(DP.accentBlue) }
        }
        .font(.system(size: 14)).foregroundStyle(DP.text2)
        .padding(.horizontal, DP.hInset).padding(.top, 10)
        if quietOn { footer(L.t("這段時間的推播會等到時段結束才送。", "Notifications during these hours wait until they end.")).padding(.top, -6) }
    }

    @ViewBuilder private var pausedBlock: some View {
        picker(L.t("Agent 沒在執行時", "When the agent is not running"), $whenPaused, [("start", L.t("先啟動再送", "Start it, then send")), ("wait", L.t("等它上線再送", "Wait until it is back")), ("skip", L.t("跳過這次", "Skip this time"))], id: "schedule.paused")
            .padding(.top, 35)
        footer(L.t("你手動暫停的 Agent 不會被排程叫醒，會等它上線再送。", "An agent you paused yourself is never started by a schedule; the run waits until it is back."))
    }

    private var trialStale: Bool {
        guard isScript else { return false }
        let saved = script?["domains"]?.array?.compactMap(\.string) ?? []
        let now = domains.domains
        return Sched.timeoutFor(timeout) != script?["timeoutSeconds"]?.int || now.count != saved.count || now.contains { !saved.contains($0) }
    }

    @ViewBuilder private var trialBlock: some View {
        blockTitle(L.t("試跑", "Try it"))
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("試跑用空白的狀態，不會推播，也不會交給 Agent。", "A trial runs from an empty state; it notifies no one and hands nothing to the agent.") + (trialStale ? " " + L.t("網站與時間上限用已保存的設定，不含剛才的修改。", "It uses the saved sites and time limit, not the changes just made.") : ""))
                .font(.system(size: 14)).foregroundStyle(DP.text2)
            Button { Task { await runTrial() } } label: {
                HStack(spacing: 8) {
                    if testing { ProgressView().controlSize(.small) }
                    Text(testing ? L.t("試跑中…", "Trying…") : L.t("試跑", "Try it"))
                }
                .font(.system(size: 17, weight: .medium)).foregroundStyle(DP.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Capsule().fill(DP.text.opacity(0.15)))
            }
            .buttonStyle(CardPress()).disabled(testing || saving)
        }
        .padding(.horizontal, DP.hInset).padding(.top, 8)
        if let r = trial {
            let ok = r["ok"]?.bool == true
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    F7(ok ? "checkmark_circle_fill" : "xmark_circle_fill", size: 20).foregroundStyle(ok ? Color(hex: 0x30D158) : Color(hex: 0xFF453A))
                    Text(trialStatus(r, ok))
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(ok ? DP.text : Color(hex: 0xFF453A))
                }
                if ok, let j = r["json"], j != .null {
                    pre(trialJSON ?? j.pretty)
                } else {
                    if let e = r["error"]?.string, !e.isEmpty { Text(e).font(.system(size: 15)) }
                    if let t = [r["stderrTail"]?.string, r["stdoutTail"]?.string].compactMap({ $0 }).first(where: { !$0.isEmpty }) { pre(t) }
                }
            }
            .foregroundStyle(DP.text)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.cardSolid))
            .padding(.horizontal, 16).padding(.top, 16)
        }
    }

    private func trialStatus(_ r: JSONValue, _ ok: Bool) -> String {
        var t = ok ? L.t("成功", "Succeeded") : r["timedOut"]?.bool == true ? L.t("逾時", "Timed out") : L.t("失敗", "Failed")
        if let ms = r["durationMs"]?.double { t += " · " + Sched.seconds(ms / 1000) }
        if !ok, let c = r["exitCode"]?.int { t += " · " + L.t("結束碼", "exit code") + " \(c)" }
        return t
    }

    private func pre(_ t: String) -> some View {
        ScrollView([.horizontal, .vertical]) {
            Text(t).font(.system(size: 12.5, design: .monospaced)).lineSpacing(6).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 10)
        }
        .frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 10).fill(DP.text.opacity(0.07)))
    }

    @ViewBuilder private var runsBlock: some View {
        blockTitle(L.t("執行紀錄", "Runs"))
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(runs.enumerated()), id: \.offset) { i, run in
                let o = run["outcome"]?.string
                let tint = Sched.outcomeColor(o)
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        if let m = run["messageId"]?.string, !m.isEmpty { openRun(conversationId, m) }
                    } label: {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(Sched.shortTime(run["at"]?.string) + (run["manual"]?.bool == true ? " · " + L.t("手動", "manual") : ""))
                                    .font(.system(size: 17)).foregroundStyle(tint ?? DP.text)
                                if let d = run["detail"]?.string, !d.isEmpty {
                                    Text(d).font(.system(size: 12)).foregroundStyle(DP.text3).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 12)
                            Text(Sched.outcome(o)).font(.system(size: 17)).foregroundStyle(tint ?? (o == "nothing" ? DP.text2 : DP.text2))
                            if let m = run["messageId"]?.string, !m.isEmpty { ListChevron().padding(.leading, 8) }
                        }
                        .padding(.vertical, 8).frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if let out = run["output"]?.string, !out.isEmpty {
                        Text(out).font(.system(size: 12, design: .monospaced)).lineSpacing(6).foregroundStyle(DP.text)
                            .lineLimit(openOutputs.contains(i) ? nil : 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(DP.text.opacity(0.07)))
                            .padding(.bottom, 10).padding(.top, -4)
                            .onTapGesture { if openOutputs.contains(i) { openOutputs.remove(i) } else { openOutputs.insert(i) } }
                    }
                }
                .padding(.horizontal, 16)
                .dpCard()
                .padding(.horizontal, DP.hInset)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if editable && schedule != nil {
            VStack(spacing: 12) {
                if mode == .edit {
                    Button { Task { await runNow() } } label: {
                        Text(running ? L.t("執行中", "Running") : waiting ? L.t("等待執行中", "Waiting to run") : L.t("立即執行", "Run now"))
                            .font(.system(size: 17, weight: .medium)).foregroundStyle(DP.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(DP.text.opacity(0.15)))
                    }
                    .buttonStyle(CardPress()).disabled(saving || waiting || running)
                    .accessibilityIdentifier("schedule.runNow")
                    .padding(.bottom, 23)
                    Button(L.t("刪除排程", "Delete schedule")) { askDelete = true }
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(DP.red).frame(minHeight: 28)
                        .disabled(saving)
                } else {
                    Button { Task { await save() } } label: {
                        Text(L.t("核准", "Approve")).font(.system(size: 17, weight: .medium)).foregroundStyle(DP.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(DP.accent))
                    }
                    .buttonStyle(CardPress()).disabled(!ready || saving).opacity(!ready || saving ? 0.55 : 1)
                    Button(L.t("拒絕", "Deny")) { askReject = true }
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(DP.red).frame(minHeight: 28)
                        .disabled(saving)
                }
            }
            .padding(.horizontal, DP.hInset).padding(.top, 35)
        }
    }

    // MARK: Actions

    private func start() {
        guard opened.isEmpty else { return }
        if let s = schedule {
            conversationId = s.conversationId ?? ""
            name = s.name ?? ""; prompt = s.prompt ?? ""; whenPaused = s.whenPaused ?? "start"
            freq = EditableFrequency(s.frequency)
            runs = s.runs ?? (s.lastRun.map { [$0] } ?? [])
            waiting = s.waiting == true; running = s.running == true
            until = s.until ?? ""
            if let q = s.quiet, q != .null { quietOn = true; quietFrom = q["from"]?.string ?? "22:00"; quietTo = q["to"]?.string ?? "07:00" }
            if s.kind == "feed", let f = s.feed { kind = "feed"; feedUrl = f["url"]?.string ?? ""; onResult = "agent" }
            if s.kind == "check", let c = s.check { kind = "check"; checkId = c["id"]?.string ?? ""; onResult = s.onResult ?? "push" }
            if s.kind == "script", let sc = s.script {
                kind = "script"; onResult = s.onResult ?? "push"
                domainsText = (sc["domains"]?.array?.compactMap(\.string) ?? []).joined(separator: "\n")
                timeout = String(sc["timeoutSeconds"]?.int ?? 60)
            }
        } else if agents.count == 1 {
            conversationId = agents[0].id
        }
        opened = state
        follow()
    }

    private func save() async {
        guard ready, !saving, let f = freq.value else { return }
        var fields: [String: Any] = ["name": name.trimmingCharacters(in: .whitespaces), "prompt": prompt, "frequency": f, "whenPaused": whenPaused]
        if isScript { fields["onResult"] = onResult; fields["script"] = ["domains": domains.domains, "timeoutSeconds": Sched.timeoutFor(timeout) ?? 60] as [String: Any] }
        if isCheck { fields["onResult"] = onResult; if mode == .new || schedule?.check?["changed"]?.bool == true { fields["check"] = checkId } }
        if isFeed { fields["feed"] = ["url": feedUrl.trimmingCharacters(in: .whitespaces)] }
        // The last day and quiet hours only when they changed.
        let savedUntil = schedule?.until ?? ""
        if until != savedUntil { fields["until"] = until.isEmpty ? NSNull() : until }
        let savedQuiet = schedule?.quiet.flatMap { $0 == .null ? nil : $0 }
        let quietNow: [String: String]? = quietOn ? ["from": quietFrom, "to": quietTo] : nil
        if quietNow?["from"] != savedQuiet?["from"]?.string || quietNow?["to"] != savedQuiet?["to"]?.string || (quietNow == nil) != (savedQuiet == nil) {
            fields["quiet"] = quietNow.map { $0 as Any } ?? NSNull()
        }
        saving = true
        defer { saving = false }
        do {
            switch mode {
            case .new: fields["conversationId"] = conversationId; let _: JSONValue = try await app.client.call("POST", "schedules", json: JSONBody(fields))
            case .approve: let _: JSONValue = try await app.client.call("POST", "schedules/\(schedule!.id)/approve", json: JSONBody(fields))
            case .edit: let _: JSONValue = try await app.client.call("PATCH", "schedules/\(schedule!.id)", json: JSONBody(fields))
            }
            opened = state
            app.say(mode == .approve ? L.t("排程已核准", "Schedule approved") : L.t("排程已保存", "Schedule saved"))
            await done()
        } catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func reject() async {
        guard let s = schedule else { return }
        saving = true; defer { saving = false }
        do { let _: JSONValue = try await app.client.call("POST", "schedules/\(s.id)/reject"); opened = state; await done() }
        catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func remove() async {
        guard let s = schedule else { return }
        saving = true; defer { saving = false }
        do { let _: JSONValue = try await app.client.call("DELETE", "schedules/\(s.id)"); opened = state; await done() }
        catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func runNow() async {
        guard let s = schedule else { return }
        saving = true; defer { saving = false }
        do {
            struct One: Decodable { @Lenient var schedule: Schedule? }
            let r: One = try await app.client.call("POST", "schedules/\(s.id)/run", json: [:])
            if let n = r.schedule { take(n) }
            follow()
        } catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func take(_ n: Schedule) {
        runs = n.runs ?? (n.lastRun.map { [$0] } ?? []); waiting = n.waiting == true; running = n.running == true
    }

    /// A script or check started now runs up to its time limit: reload every 2 s until it
    /// has ended, so its run shows in the history.
    private func follow() {
        following?.cancel()
        guard let s = schedule, isScript || isCheck, waiting || running else { return }
        let limit = script?["timeoutSeconds"]?.int ?? checkInfo?.timeoutSeconds ?? 120
        let end = Date().addingTimeInterval(Double(limit + 30))
        following = Task {
            while !Task.isCancelled && Date() < end {
                try? await Task.sleep(for: .seconds(2))
                guard let n = await reload().first(where: { $0.id == s.id }) else { return }
                take(n)
                if !waiting && !running { return }
            }
        }
    }

    private func runTrial() async {
        guard let s = schedule, !testing else { return }
        testing = true; trial = nil; trialJSON = nil
        defer { testing = false }
        do {
            let (d, _) = try await app.client.send(app.client.makeRequest("POST", "schedules/\(s.id)/test", body: Data("{}".utf8)))
            let r: JSONValue = try app.client.decode(d)
            trialJSON = JSONText.pretty(d, at: ["result", "json"])
            trial = r["result"] ?? .object(["ok": .bool(false), "error": .string(L.t("沒有結果", "No result"))])
        } catch { alert = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func flash(_ t: String) {
        withAnimation { toast = t }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { withAnimation { if toast == t { toast = nil } } }
    }
}

/// How iOS Safari draws a date or time input in the home-screen PWA: the value in the
/// device's own words (2026年12月1日, 上午9:00), centred; an empty one blank (seen beside the
/// PWA).
enum NativeInputText {
    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = .current; f.setLocalizedDateFormatFromTemplate("yMMMd"); return f }()
    private static let time: DateFormatter = { let f = DateFormatter(); f.locale = .current; f.setLocalizedDateFormatFromTemplate("jmm"); return f }()
    /// Safari writes Chinese dates and times without the spaces Foundation puts in.
    private static func tidy(_ s: String) -> String {
        // Chinese by what was written, not by Locale.current (the app may run in zh-TW on an
        // English device).
        guard s.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return s }
        return s.filter { !$0.isWhitespace }
    }
    static func day(_ d: Date) -> String { tidy(day.string(from: d)) }
    static func time(_ d: Date) -> String { tidy(time.string(from: d)) }
}

/// A date input: the system's date picker on a tap.
struct DayField: View {
    @Binding var value: String
    var editable = true
    var body: some View {
        let date = Sched.dayFormat.date(from: value)
        Text(date.map { NativeInputText.day($0) } ?? " ").foregroundStyle(DP.text)
            .frame(maxWidth: .infinity, alignment: .center)
            .overlay {
                if editable {
                    DatePicker("", selection: Binding(get: { date ?? Date() }, set: { value = Sched.dayFormat.string(from: $0) }), displayedComponents: .date)
                        .labelsHidden().colorMultiply(.clear).opacity(0.011).frame(maxWidth: .infinity)
                }
            }
    }
}

/// A time input: the system's time picker on a tap.
struct TimeField: View {
    @Binding var value: String
    var editable = true
    var body: some View {
        let t = Sched.timeFormat.date(from: value)
        Text(t.map { NativeInputText.time($0) } ?? " ").foregroundStyle(DP.text)
            .frame(maxWidth: .infinity, alignment: .center)
            .overlay {
                if editable {
                    DatePicker("", selection: Binding(get: { t ?? Sched.timeFormat.date(from: "09:00")! }, set: { value = Sched.timeFormat.string(from: $0) }), displayedComponents: .hourAndMinute)
                        .labelsHidden().colorMultiply(.clear).opacity(0.011).frame(maxWidth: .infinity)
                }
            }
    }
}
