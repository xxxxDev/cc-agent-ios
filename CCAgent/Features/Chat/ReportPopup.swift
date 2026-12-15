import SwiftUI

extension EnvironmentValues {
    /// Opens a chat's scope-report card over the chat.
    @Entry var openReport: (Message) -> Void = { _ in }
}

extension View {
    /// The report popup of this chat or room (AccessReportPopup.vue).
    func reportPopup(_ card: Binding<Message?>, closed: @escaping () -> Void) -> some View {
        environment(\.openReport) { card.wrappedValue = $0 }
            .pushSheet(item: card, onDismiss: closed) { ReportPopup(card: $0) }
    }
}

/// A scope-report card, opened: an admin sees the report itself and its actions, a member, or
/// a report no longer kept, the card's own summary. Several in one card: one at a time.
struct ReportPopup: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    let card: Message
    @State private var pick = ""

    init(card: Message) { self.card = card }

    private var items: [JSONValue] { card.reports?.array ?? [] }
    private var current: JSONValue? { items.first { $0["id"]?.string == pick } ?? items.first }
    private var isAdmin: Bool { app.user?.isAdmin == true }
    private func tool(_ x: JSONValue) -> String { let t = AR.plain(x["tool"]); return t.isEmpty ? AR.unknownTool : t }

    static func state(_ x: JSONValue) -> String {
        if x["status"]?.string == "resolved" { return x["resolution"]?.string == "granted" ? L.t("已開通", "Granted") : L.t("已略過", "Dismissed") }
        return x["explanation"]?["stillNeeded"]?.bool == false ? L.t("Agent 說不需要", "The agent says it is not needed") : ""
    }
    private func kind(_ x: JSONValue) -> String {
        switch x["kind"]?.string {
        case "permission": return L.t("權限請求被拒", "Permission prompt refused")
        case "classifier": return L.t("自動判斷擋下", "Blocked by the safety check")
        default:
            let refused = L.t("被範圍擋下", "Refused by its access")
            return x["exact"]?.bool == false ? refused + " · " + L.t("依文字判斷", "matched by wording") : refused
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if items.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, x in
                                let on = x["id"]?.string == current?["id"]?.string
                                Button { pick = x["id"]?.string ?? "" } label: {
                                    Text(tool(x)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                        .foregroundStyle(on ? DP.onAccent : DP.text)
                                        .padding(.horizontal, 12).frame(height: 28)
                                        .background(Capsule().fill(on ? DP.accent : DP.text.opacity(0.12)))
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden).padding(.top, 12)
                }
                if let c = current, isAdmin, c["status"]?.string != "gone", let id = c["id"]?.string {
                    AccessReportDetailView(id: id).id(id)
                } else if let c = current {
                    ScrollView { summary(c).padding(16) }
                }
                if let more = card.more, more > 0 {
                    Text(AdminText.labelled(L.t("同一輪另有", "More in the same turn"), "\(more) \(AR.times)"))
                        .font(.system(size: 13)).foregroundStyle(DP.text.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12)
                }
                Spacer(minLength: 0)
            }
            .background(DP.page.ignoresSafeArea())
            .navigationTitle(L.t("報告單", "Report"))
            .navigationBarTitleDisplayMode(.inline)
            .softTopEdge()
            .navigationDestination(for: AdminReportRoute.self) { r in if case .scope(let owner) = r { ReportOwnerEditView(userId: owner) } }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { F7("xmark") }.buttonStyle(NavFaceStyle())
                        .accessibilityLabel(L.t("關閉報告單", "Close the report")).accessibilityIdentifier("report.close")
                }.ownFace()
            }
        }
        .tint(DP.accent)
    }

    private func summary(_ c: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            box {
                let s = Self.state(c)
                Text(kind(c) + (s.isEmpty ? "" : " · " + s)).font(.system(size: 13)).foregroundStyle(DP.text.opacity(0.7))
                Text(tool(c)).font(.system(size: 20, weight: .bold)).padding(.vertical, 6)
                if !AR.plain(c["line"]).isEmpty { Text(AR.plain(c["line"])).font(.system(size: 12.5, design: .monospaced)).lineSpacing(4).textSelection(.enabled) }
            }
            if let e = c["explanation"], e.object != nil {
                box {
                    let n = c["explanationCount"]?.int ?? 0
                    (Text(L.t("Agent 說明", "Agent's explanation")).font(.system(size: 15, weight: .bold))
                     + Text(n > 1 ? " · " + L.t("共", "in all") + " \(n) " + AR.times : "").font(.system(size: 12)))
                        .padding(.bottom, 6)
                    Text(AR.plain(e["why"])).lineSpacing(4)
                    if !AR.plain(e["instead"]).isEmpty { Text(AdminText.labelled(L.t("改用", "Instead"), AR.plain(e["instead"]))).lineSpacing(4) }
                }
            } else if !AR.plain(c["agentWords"]).isEmpty {
                box {
                    Text(L.t("Agent 當時寫的", "What the agent wrote then")).font(.system(size: 15, weight: .bold)).padding(.bottom, 6)
                    Text(AR.plain(c["agentWords"])).lineSpacing(4)
                }
            }
            if !isAdmin {
                Text(c["notified"]?.bool == true ? L.t("已通知管理員", "The admins have been told") : L.t("已記錄", "Recorded"))
                    .font(.system(size: 13)).foregroundStyle(DP.text.opacity(0.6))
            }
        }
        .foregroundStyle(DP.text)
    }

    private func box<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .dpCard(20)
    }
}
