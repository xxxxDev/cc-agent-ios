import SwiftUI

/// The Schedules tab, as SchedulesPage.vue on a phone: large title with + for an admin,
/// proposals waiting under 待核准 with their count, then one block per agent; each
/// schedule its own card with the kind's icon, a moon for quiet hours, the switch, the
/// frequency and next run, what it is and how the last run went. A swipe edits or deletes.
struct SchedulesView: View {
    @Environment(AppState.self) private var app
    @State private var schedules: [Schedule] = []
    @State private var agents: [ScheduleAgent] = []
    @State private var checks: [ScheduleCheck] = []
    @State private var canEdit = false
    @State private var loaded = false
    @State private var error: String?
    @State private var alert: (title: String, text: String)?
    @State private var openSwipe: String?
    @State private var sheet: ScheduleSheetTarget?
    @State private var confirmDelete: Schedule?
    @State private var path = NavigationPath()

    private struct Reply: Decodable {
        @Lenient var schedules: [Schedule]?
        @Lenient var agents: [ScheduleAgent]?
        @Lenient var checks: [ScheduleCheck]?
        @Lenient var canEdit: Bool?
    }

    private func agentTitle(_ id: String?) -> String { agents.first { $0.id == id }?.title ?? "" }
    private var pending: [Schedule] { schedules.filter(\.isPending) }
    /// One block per agent, in the order the server lists its agents.
    private var blocks: [(id: String, title: String, items: [Schedule])] {
        var out: [(id: String, title: String, items: [Schedule])] = []
        for s in schedules where !s.isPending {
            let id = s.conversationId ?? ""
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].items.append(s) }
            else { out.append((id, agentTitle(id).isEmpty ? (s.agentTitle ?? "") : agentTitle(id), [s])) }
        }
        let order = agents.map(\.id)
        return out.sorted { (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !loaded && error == nil {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 140).plainRow()
                } else if !loaded, let error {
                    Text(error).font(.system(size: 17)).foregroundStyle(Color(hex: 0xFF453A)).frame(maxWidth: .infinity, minHeight: 140).plainRow()
                } else if schedules.isEmpty {
                    Text(canEdit ? L.t("還沒有排程。你可以按 + 新增，或在對話中同意 Agent 建議的排程，它會出現在這裡。", "No schedules yet. Add one with +, or agree to one an agent suggests in its conversation and it shows here.")
                                 : L.t("還沒有排程。在對話中同意 Agent 建議的排程後，它會出現在這裡。", "No schedules yet. Agree to one an agent suggests in its conversation and it shows here."))
                        .font(.system(size: 17)).lineSpacing(10).multilineTextAlignment(.center).foregroundStyle(DP.text).opacity(0.6)
                        .frame(maxWidth: .infinity).plainRow(top: 35)
                } else {
                    if !pending.isEmpty {
                        HStack(spacing: 8) {
                            blockTitle(L.t("待核准", "Awaiting approval"))
                            Text("\(pending.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(Capsule().fill(Color(hex: 0xFF9500)))
                        }
                        .plainRow(leading: 36, top: 28.8, bottom: 10)
                        VStack(spacing: 0) {
                            ForEach(Array(pending.enumerated()), id: \.element.id) { i, s in
                                if i > 0 { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 0.5).padding(.leading, 16) }
                                Button { open(s) } label: { pendingRow(s) }.buttonStyle(CardPress())
                                    .accessibilityIdentifier("schedule.row." + (s.name ?? ""))
                            }
                        }
                        .dpCard()
                        .plainRow()
                    }
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { n, b in
                        // After a block the last card's own 10 below counts too (measured beside the PWA).
                        blockTitle(b.title).plainRow(leading: 36, top: n > 0 ? 25 : pending.isEmpty ? 33 : 35, bottom: 10)
                        ForEach(b.items) { s in row(s).plainRow(bottom: 10) }
                    }
                }
                Color.clear.frame(height: 20).plainRow()
            }
            .listStyle(.plain)
            .scrollsToTop("schedules")
            .desktopColumn()
            .scrollContentBackground(.hidden)
            .background(DP.page.ignoresSafeArea())
            .largeTitle(L.t("排程", "Schedules"))
            .toolbar {
                if canEdit {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { sheet = ScheduleSheetTarget(schedule: nil) } label: { F7("plus") }.buttonStyle(NavFaceStyle())
                            .accessibilityLabel(L.t("新增排程", "New schedule"))
                            .accessibilityIdentifier("schedules.new")
                    }.ownFace()
                }
            }
            .navigationDestination(for: ChatRoute.self) { r in ConversationView(agentId: r.id, jumpTo: r.messageId) }
            .refreshable { await load() }
            .task(id: app.changeTick) { await load() }
            .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(20)); await load() } }
            .pushSheet(item: $sheet) { t in
                ScheduleSheet(schedule: t.schedule, agents: agents, checks: checks, canEdit: canEdit,
                              reload: { await load(); return schedules },
                              openRun: { conv, msg in sheet = nil; path.append(ChatRoute(id: conv, messageId: msg)) },
                              done: { sheet = nil; await load() })
            }
            .alert(L.t("刪除排程", "Delete schedule"), isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), presenting: confirmDelete) { s in
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { Task { await remove(s) } }
            } message: { _ in Text(L.t("刪除這個排程？之後不會再送出。", "Delete this schedule? It will not be sent again.")) }
            .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
                Button(L.t("好", "OK"), role: .cancel) {}
            } message: { Text(alert?.text ?? "") }
        }
        .keepsPages("schedules", $path, empty: path.isEmpty)
        .onChange(of: app.retap) { _, t in if t?.tab == "schedules" { if !path.isEmpty { path.removeLast() } else { app.toTop = t } } }
        .tint(DP.accent)
    }

    private func blockTitle(_ t: String) -> some View {
        Text(t).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
    }

    private func titleLine(_ s: Schedule) -> some View {
        HStack(spacing: 0) {
            F7(Sched.kindIcon(s), size: 16).foregroundStyle(DP.text).opacity(0.6).padding(.trailing, 6)
            Text(s.name ?? "").font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
            if s.quiet != nil && s.quiet != .null {
                F7("moon_fill", size: 13).foregroundStyle(DP.text).opacity(0.55).padding(.leading, 6)
                    .accessibilityLabel(Sched.quietText(s.quiet))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func pendingRow(_ s: Schedule) -> some View {
        let agent = s.agentTitle ?? agentTitle(s.conversationId)
        let kind = Sched.kindName(s.kind)
        let sub = [agent, kind, Sched.frequencyText(s.frequency), Sched.untilText(s.until)].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            titleLine(s).frame(minHeight: 24)
            Text(sub).font(.system(size: 15)).foregroundStyle(DP.text).lineLimit(1).frame(minHeight: 21)
            if let r = s.reason, !r.isEmpty {
                Text(r).font(.system(size: 15)).lineSpacing(3).foregroundStyle(DP.rowText).lineLimit(2).multilineTextAlignment(.leading).padding(.vertical, 1.8)
            }
        }
        .padding(.trailing, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        // On the title's line, as in the PWA.
        .overlay(alignment: .topTrailing) { ListChevron().frame(height: 24) }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func row(_ s: Schedule) -> some View {
        let card = ScheduleCard(schedule: s, canEdit: canEdit, toggle: { on in Task { await toggle(s, on) } },
                                lastRun: { showRun(s) })
        if canEdit {
            SwipeRow(id: s.id, open: $openSwipe, buttons: [
                SwipeButton(icon: "pencil", color: Color(hex: 0x8E8E93), label: L.t("編輯", "Edit") + " " + (s.name ?? "")) { open(s) },
                SwipeButton(icon: "trash_fill", color: DP.red, label: L.t("刪除", "Delete") + " " + (s.name ?? "")) { confirmDelete = s },
            ]) {
                Button { if openSwipe != nil { withAnimation(.snappy) { openSwipe = nil } } else { open(s) } } label: { card }
                    .buttonStyle(CardPress())
                    .accessibilityIdentifier("schedule.row." + (s.name ?? ""))
            }
        } else {
            Button { open(s) } label: { card }.buttonStyle(CardPress())
        }
    }

    private func open(_ s: Schedule) { sheet = ScheduleSheetTarget(schedule: s) }

    private func showRun(_ s: Schedule) {
        let r = s.lastRun
        alert = (Sched.outcome(r?["outcome"]?.string), [Sched.shortTime(r?["at"]?.string), r?["detail"]?.string ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private func load() async {
        do {
            let r: Reply = try await app.client.get("schedules")
            schedules = r.schedules ?? []; agents = r.agents ?? []; checks = r.checks ?? []; canEdit = r.canEdit ?? false
            loaded = true; error = nil
        }
        catch let e as APIError where e.isSignedOut { app.sessionEnded() }
        // A refresh that fails keeps what is on screen; only the first load says so.
        catch { if !loaded { self.error = (error as? APIError)?.message ?? error.localizedDescription } }
    }

    private func toggle(_ s: Schedule, _ on: Bool) async {
        guard let i = schedules.firstIndex(where: { $0.id == s.id }) else { return }
        let before = schedules[i].status
        schedules[i].status = on ? "active" : "off"
        do {
            struct One: Decodable { @Lenient var schedule: Schedule? }
            let r: One = try await app.client.call("PATCH", "schedules/\(s.id)", json: ["enabled": on])
            if let n = r.schedule, let j = schedules.firstIndex(where: { $0.id == n.id }) { schedules[j] = n }
        } catch {
            if let j = schedules.firstIndex(where: { $0.id == s.id }) { schedules[j].status = before }
            alert = ("", (error as? APIError)?.message ?? error.localizedDescription)
        }
    }

    private func remove(_ s: Schedule) async {
        do { let _: JSONValue = try await app.client.call("DELETE", "schedules/\(s.id)"); schedules.removeAll { $0.id == s.id }; await load() }
        catch { alert = ("", (error as? APIError)?.message ?? error.localizedDescription) }
    }
}

struct ScheduleSheetTarget: Identifiable { let id = UUID(); let schedule: Schedule? }

/// One schedule's own card: the name line with its switch, the frequency with the next
/// run, then what it is and how the last run went (two lines at most).
struct ScheduleCard: View {
    let schedule: Schedule
    let canEdit: Bool
    let toggle: (Bool) -> Void
    let lastRun: () -> Void

    private var s: Schedule { schedule }
    private var subtitle: Text {
        var parts = [Sched.frequencyText(s.frequency)]
        let u = Sched.untilText(s.until); if !u.isEmpty { parts.append(u) }
        // Running in the accent colour (SchedulesPage.vue .run-state.running).
        if s.running == true { return Text(parts.joined(separator: " · ") + " · ") + Text(L.t("執行中", "Running")).foregroundStyle(DP.accent) }
        if s.status == "active", s.nextAt != nil { parts.append(L.t("下次", "Next") + " " + Sched.shortTime(s.nextAt)) }
        else if s.status == "off" { parts.append(L.t("已停用", "Off")) }
        return Text(parts.joined(separator: " · "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 0) {
                    F7(Sched.kindIcon(s), size: 16).foregroundStyle(DP.text).opacity(0.6).padding(.trailing, 6)
                    Text(s.name ?? "").font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
                    if s.quiet != nil && s.quiet != .null {
                        F7("moon_fill", size: 13).foregroundStyle(DP.text).opacity(0.55).padding(.leading, 6)
                            .accessibilityLabel(Sched.quietText(s.quiet))
                    }
                }
                .opacity(s.status == "off" ? 0.55 : 1)
                Spacer(minLength: 0)
                if canEdit {
                    Toggle("", isOn: Binding(get: { s.isOn }, set: { toggle($0) })).toggleStyle(DPToggleStyle())
                        .accessibilityLabel(L.t("啟用", "On") + " " + (s.name ?? ""))
                }
            }
            .frame(minHeight: 28)
            subtitle.font(.system(size: 15)).foregroundStyle(DP.text).frame(minHeight: 21, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                if !Sched.kindName(s.kind).isEmpty {
                    Text(Sched.kindLine(s)).foregroundStyle(s.check?["missing"]?.bool == true ? Color(hex: 0xFF453A) : DP.rowText).lineLimit(1)
                        .frame(minHeight: 21)
                }
                if let r = s.lastRun, r != .null {
                    let o = r["outcome"]?.string
                    Button(action: lastRun) {
                        Text(L.t("上次", "Last") + " " + Sched.shortTime(r["at"]?.string) + " · " + Sched.outcome(o))
                            .foregroundStyle(Sched.outcomeColor(o) ?? DP.rowText).lineLimit(1)
                            .frame(minHeight: 21)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(L.t("尚未執行", "Not run yet")).foregroundStyle(DP.rowText).frame(minHeight: 21)
                }
            }
            .font(.system(size: 15)).lineSpacing(3)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DP.radiusCard, style: .continuous).fill(DP.card))
        .contentShape(RoundedRectangle(cornerRadius: DP.radiusCard))
    }
}
