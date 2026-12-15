import SwiftUI

/// Deleted agents (DeletedAgentsPage.vue): when each is purged, whether its session
/// survives, restore, keep past the setting, and delete for good.
struct DeletedAgentsView: View {
    @Environment(AppState.self) private var app
    var reloadList: () async -> Void
    @State private var agents: [JSONValue] = []
    @State private var retentionDays: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var busy: String?
    @State private var restoring: JSONValue?
    @State private var purging: JSONValue?
    @State private var toast: String?
    @State private var problem: ConfirmRequest?

    var body: some View {
        List {
            // DeletedAgentsPage.vue: a block-footer (14, wrapping 5 short as on the reports
            // page), the empty note a 14 pt block (measured beside the PWA).
            SBlockFooter(text: policy).padding(.trailing, 5).padding(.top, -1.7).plainRow(leading: 0, trailing: 0, top: 0, bottom: 29)
            if loading && agents.isEmpty { ProgressView().frame(maxWidth: .infinity).plainRow(top: 20) }
            else if let error { Text(error).foregroundStyle(DP.text2).multilineTextAlignment(.center).frame(maxWidth: .infinity).plainRow(top: 20) }
            else if agents.isEmpty { Text(L.t("沒有已刪除的 Agent", "No deleted agents")).font(.system(size: 14)).foregroundStyle(DP.text2).frame(maxWidth: .infinity).plainRow(top: 20) }
            ForEach(Array(agents.enumerated()), id: \.offset) { _, a in row(a).plainRow(top: 5, bottom: 5) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(DP.page.ignoresSafeArea())
        .navigationTitle(L.t("已刪除的 Agent", "Deleted agents"))
        .toolbarTitleDisplayMode(.large)
        .task { await load() }
        .refreshable { await load() }
        .overlay(alignment: .bottom) { if let toast { ToastView(text: toast) } }
        .confirmDialog($problem)
        .alert(L.t("復原", "Restore") + "「" + (restoring?["title"]?.string ?? "") + "」", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }), presenting: restoring) { a in
            Button(L.t("取消", "Cancel"), role: .cancel) {}
            Button(L.t("好", "OK")) { Task { await restore(a) } }
        } message: { _ in Text(L.t("復原後會回到 Agents 清單，先是暫停狀態；按啟動就接回原本的 session。", "It goes back to the Agents list, paused; starting it resumes its own session.")) }
        .alert(L.t("永久刪除", "Delete permanently") + "「" + (purging?["title"]?.string ?? "") + "」", isPresented: Binding(get: { purging != nil }, set: { if !$0 { purging = nil } }), presenting: purging) { a in
            Button(L.t("取消", "Cancel"), role: .cancel) {}
            Button(L.t("好", "OK")) { Task { await purge(a) } }
        } message: { a in Text(purgeWarning(a)) }
    }

    private var policy: String {
        if let d = retentionDays {
            return L.t("目前設定：刪除 \(d) 天後永久清除，session 也可能一起刪掉。按「復原」可以把 Agent 拉回清單；關掉「到期清除」就一直保留。", "Deleted agents are purged \(d) days after deletion, their sessions possibly with them. Restore one to bring it back; turn off Purge when due to keep it.")
        }
        return L.t("目前設定：不自動清除。按「復原」可以把 Agent 拉回清單，接回原本的 session。", "Deleted agents are not purged. Restore one to bring it back to the list with its own session.")
    }

    private func row(_ a: JSONValue) -> some View {
        let id = a["id"]?.string ?? ""
        let purgeAt = a["purgeAt"]?.string
        // A media-list item (DeletedAgentsPage.vue): the picture centred at the left; the name
        // with the after block at its right (到期清除 and its switch, under them 復原 and
        // 永久刪除); the lines under both (measured beside the PWA).
        return HStack(alignment: .center, spacing: 15) {
            AvatarView(path: a["avatar"]?.string, size: 45, look: .tile(0.76))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    Text(a["title"]?.string ?? "").font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
                        .padding(.top, 2.3)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 8) {
                        if retentionDays != nil {
                            HStack(spacing: 6) {
                                Text(L.t("到期清除", "Purge when due")).font(.system(size: 12)).foregroundStyle(DP.text2)
                                Toggle(L.t("到期清除", "Purge when due"), isOn: Binding(get: { a["keep"]?.bool != true }, set: { v in Task { await keep(id, !v) } }))
                                    .labelsHidden().toggleStyle(DPToggleStyle()).disabled(busy == id)
                            }
                        }
                        HStack(spacing: 6) {
                            Button(L.t("復原", "Restore")) { restoring = a }.buttonStyle(TonalButton(small: true)).disabled(busy == id)
                            Button(L.t("永久刪除", "Delete permanently")) { purging = a }.buttonStyle(TonalButton(color: DP.red, small: true)).disabled(busy == id)
                        }
                    }
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.t("刪除於 ", "Deleted ") + ISO.full(a["archivedAt"]?.string) + ownerText(a)).font(.system(size: 15)).foregroundStyle(DP.text)
                    Text(purgeText(purgeAt)).font(.system(size: 15)).foregroundStyle(purgeAt != nil ? Color(hex: 0xFF9F0A) : DP.text2)
                    Text(a["sessionSurvives"]?.bool == true ? L.t("原本的 session 不會被清掉", "Its original session is kept") : L.t("清除時 session 一起刪掉", "Its session goes with it when purged"))
                        .font(.system(size: 12)).foregroundStyle(DP.text3).padding(.top, 4)
                }
                .padding(.top, 3)
            }
        }
        .padding(.leading, 16).padding(.trailing, 18).padding(.top, 7.1).padding(.bottom, 16.6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dpCard()
    }

    private func ownerText(_ a: JSONValue) -> String {
        guard let o = a["owner"]?.string, o != app.user?.id else { return "" }
        return " · " + L.t("帳號 ", "account ") + (a["ownerName"]?.string ?? o)
    }
    private func purgeText(_ at: String?) -> String {
        guard let at, let d = ISO.date(at) else { return L.t("不會自動清除", "Not purged automatically") }
        if d <= Date() { return L.t("已到期，6 小時內永久清除", "Due: purged within six hours") }
        return L.t("將於 \(ISO.full(at)) 永久清除", "Purged on \(ISO.full(at))")
    }
    private func purgeWarning(_ a: JSONValue) -> String {
        let s = a["sessionSurvives"]?.bool == true
        let gen = a["generation"]?.int ?? 1
        let what = L.t("會立刻刪掉它在平台上的聊天紀錄、工作資料夾、附件和圖像", "Its chat history here, work folder, attachments and picture go now") +
            (!s ? L.t("，連同它的 Claude session。", ", with its Claude session.") : gen > 1 ? L.t("；原本的 session 不會被刪，但換代後的 session 會一起刪掉。", "; its original session stays, but those of later generations go.") : L.t("；原本的 session 不會被刪。", "; its original session stays."))
        return what + "\n" + L.t("刪了就無法復原。", "This cannot be undone.")
    }

    private func absorb(_ r: JSONValue) { agents = r["agents"]?.array ?? []; retentionDays = r["retentionDays"]?.int }
    private func load() async {
        loading = true
        defer { loading = false }
        do { absorb(try await app.client.get("archived-agents")); error = nil }
        catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }
    private func keep(_ id: String, _ keep: Bool) async {
        busy = id
        defer { busy = nil }
        do { absorb(try await app.client.call("POST", "archived-agents/\(id)/keep", json: ["keep": keep])) }
        catch { let e = error; await load(); problem = ConfirmRequest(title: "CC Agent", text: (e as? APIError)?.message ?? e.localizedDescription) }
    }
    private func purge(_ a: JSONValue) async {
        let id = a["id"]?.string ?? ""
        busy = id
        defer { busy = nil }
        do { absorb(try await app.client.call("POST", "archived-agents/\(id)/purge")); show(L.t("已永久刪除「", "Deleted permanently「") + (a["title"]?.string ?? "") + "」") }
        catch { let e = error; await load(); problem = ConfirmRequest(title: "CC Agent", text: (e as? APIError)?.message ?? e.localizedDescription) }
    }
    private func restore(_ a: JSONValue) async {
        let id = a["id"]?.string ?? ""
        busy = id
        defer { busy = nil }
        do { _ = try await app.client.call("POST", "archived-agents/\(id)/restore"); show(L.t("已復原「", "Restored「") + (a["title"]?.string ?? "") + "」"); await reloadList(); await load() }
        catch { problem = ConfirmRequest(title: "CC Agent", text: (error as? APIError)?.message ?? error.localizedDescription) }
    }
    private func show(_ t: String) {
        withAnimation { toast = t }
        Task { try? await Task.sleep(for: .seconds(2.2)); withAnimation { toast = nil } }
    }
}

/// f7 small tonal button.
struct TonalButton: ButtonStyle {
    var color: Color = DP.text
    /// f7-button small (the deleted agents' row): 26 tall, 15 at each side.
    var small = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, small ? 15 : 12).frame(height: small ? 26 : 30)
            .background(Capsule().fill(color.opacity(0.14)))
            .foregroundStyle(color.opacity(enabled ? 1 : 0.4))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
