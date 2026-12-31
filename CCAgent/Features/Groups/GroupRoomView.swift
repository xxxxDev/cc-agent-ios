import SwiftUI

/// One group chat (GroupRoomPage.vue on a phone): the name in the middle, checklists,
/// search and the group's settings at the right; each member's bubbles under its name and
/// picture, the owner's with to whom they went, the composer with "@" for the members.
struct GroupRoomView: View {
    @Environment(AppState.self) private var app
    let groupId: String
    @State private var detail: GroupDetail?
    @State private var messages: [Message] = []
    @State private var hasOlder = false
    @State private var olderBusy = false
    /// When the room was first shown: the list is laid out at its bottom only a moment later.
    @State private var firstShown = Date.distantFuture
    @State private var replyTo: Message?
    @State private var error: String?
    @State private var showChecklist = false
    @State private var showSearch = false
    /// A computer's side panel: checklist or search, one at a time (GroupRoomPage.vue).
    @State private var side: String?
    @Environment(\.closeDetail) private var closeDetail
    @State private var showSettings = false
    @State private var opened = false
    @State private var atBottom = true
    @State private var foundId: String?
    @State private var foundRun = 0
    @State private var scrollTarget: String?
    @State private var liftedId: String?
    /// Where the composer starts on screen: the long-press menu keeps above it.
    /// Where the box starts, for the long press alone: moving draws nothing again.
    @State private var box = BoxPlace()
    @State private var selecting: String?
    @State private var dummy: ConversationModel
    @State private var arrivals = Arrivals()
    @State private var pageStarts = PageStarts()
    @Environment(\.tabOnScreen) private var tabOnScreen
    @State private var shown = true
    @State private var onScreen = true

    init(groupId: String) {
        self.groupId = groupId
        _dummy = State(initialValue: ConversationModel(id: groupId))
    }

    private var group: ChatGroup? { detail?.group }
    private var members: [GroupMember] { group?.members ?? [] }
    private var isAdmin: Bool { app.user?.isAdmin == true }
    @State private var terminalFor: GroupMember?
    @State private var problem: ConfirmRequest?
    /// The unsure send's dialog waiting for its answer: closed without one, it is Close.
    @State private var unsure: Once?

    private func member(_ id: String?) -> GroupMember? { members.first { $0.id == id } }
    private func titleOf(_ id: String?, _ fallback: String?) -> String {
        member(id)?.title ?? fallback ?? others.first { $0.id == id }?.title ?? L.t("已離開的成員", "Former member")
    }

    /// GroupRoomPage.vue bubbles: each member's under its name and picture, relays marked
    /// as such, the owner's with to whom they went.
    private var bubbles: [Message] {
        messages.map { m in
            var b = m
            if m.role == "user" {
                let targets = m.targets ?? []
                let to = targets.map { t in titleOf(t, nil) + (m.deliveries?[t]?["status"]?.string == "failed" ? L.t("（未送達）", " (not delivered)") : "") }
                if !to.isEmpty { b.footnote = L.t("給 ", "To ") + to.joined(separator: L.t("、", ", ")) }
                return b
            }
            if m.role == "system" { return b }
            let avatar = member(m.agentId)?.avatar.map(JSONValue.string) ?? .null
            if m.role == "relay" {
                b.role = "assistant"
                b.speaker = .object(["label": .string(titleOf(m.agentId, m.agentTitle) + " → " + titleOf(m.to, m.toTitle)), "to": .bool(true), "avatar": avatar])
            } else {
                b.speaker = .object(["label": .string(titleOf(m.agentId, m.agentTitle) + (m.agentId == group?.lead ? " · " + L.t("主負責", "Lead") : "")), "avatar": avatar])
            }
            return b
        }
    }

    private var working: String {
        let busy = members.filter { $0.busy == true }.compactMap(\.title)
        return busy.isEmpty ? "" : busy.joined(separator: L.t("、", ", ")) + " " + L.t("正在處理", "working")
    }

    @State private var others: [Agent] = []

    /// "@" offers @All, the members with the lead first, then the other agents greyed out.
    private var mentionOptions: [MentionOption] {
        let lead = group?.lead
        var out: [MentionOption] = []
        if members.count > 1 { out.append(MentionOption(id: "all", title: "All", note: L.t("所有成員", "Everyone"), everyone: true)) }
        // Two members of one name are told apart in the menu by the start of their ids.
        let shared = { (t: String?) in members.filter { $0.title == t }.count > 1 }
        for m in members.sorted(by: { ($0.id == lead ? 0 : 1) < ($1.id == lead ? 0 : 1) }) {
            let note = (m.id == lead ? L.t("主負責", "Lead") : L.t("成員", "Member")) + (shared(m.title) ? " · " + String(m.id.prefix(6)) : "")
            out.append(MentionOption(id: m.id, title: m.title ?? "", avatar: m.avatar, note: note))
        }
        for a in others where !members.contains(where: { $0.id == a.id }) {
            out.append(MentionOption(id: a.id, title: a.title ?? "", avatar: a.avatar, note: L.t("不在群組", "Not in the group"), disabled: true))
        }
        return out
    }

    var body: some View {
        content.confirmDialog($problem)
            .onChange(of: problem?.id) { _, now in if let u = unsure, u.dialog != now { u.resume(returning: .close); unsure = nil } }
    }
    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not a lazy stack, as ConversationView's.
                Column {
                    // GroupRoomPage.vue: <f7-block role="alert"> at the top of the messages, plain text (no red).
                    if let error { Text(error).font(.system(size: 17)).foregroundStyle(DP.text).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 19) }
                    if hasOlder {
                        Group {
                            if olderBusy { ProgressView().controlSize(.small) }
                            else {
                                Button { Task { await loadOlder() } } label: {
                                    Text(L.t("載入更早的對話", "Load earlier turns")).font(.system(size: 14)).foregroundStyle(DP.accentBlue)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 6)
                    }
                    if detail != nil && messages.isEmpty {
                        Text(L.t("@ 點名成員，或直接說話交給主負責。", "@ a member, or just write and the lead answers."))
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(DP.text2).padding(.top, 20)
                    }
                    if detail == nil && error == nil { ProgressView().padding(.top, 30) }
                    // The same MessageList as a chat: the gaps between rows as ConversationView's.
                    let list = bubbles
                    MessagePages(messages: list, quotes: quotes(list), look: RowLook(isAdmin: isAdmin, found: foundId, lifted: liftedId),
                                 starts: pageStarts, arrivals: arrivals) { m, quote, look in row(m, quote: quote, look: look) }
                    if !working.isEmpty { TypingBubble(avatar: members.first { $0.busy == true }?.avatar, text: working).padding(.top, 14) }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.top, 16)
                .background { KeepsPlace(ids: messages.map(\.id)) }
            }
            // A short conversation starts under the header, as in the PWA; a long one opens at the newest.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            // The bar's bottom on screen, for a lifted bubble's copy buttons.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { [box] in box.bar = $0 }
            .scrollDismissesKeyboard(.interactively)
            .tapDismissesKeyboard()
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - g.contentInsets.bottom - 80
            } action: { _, now in atBottom = now }
            // Near the top, the page before comes by itself (GroupRoomPage.vue onScroll).
            .onScrollGeometryChange(for: CGFloat.self) { g in g.contentSize.height > g.containerSize.height ? g.contentOffset.y + g.contentInsets.top : .infinity } action: { _, y in if y < 300, Date().timeIntervalSince(firstShown) > 1 { Task { await loadOlder() } } }
            .onChange(of: messages.last?.id) { _, _ in if atBottom { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } } }
            .onChange(of: scrollTarget) { _, t in
                guard let t else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    withAnimation { proxy.scrollTo(t, anchor: .center) }
                    scrollTarget = nil
                    // The same one found again glows again, for its full time (MessageList.vue jumpTo).
                    foundId = nil; foundRun += 1
                    let run = foundRun
                    DispatchQueue.main.async {
                        foundId = t
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { if foundRun == run { foundId = nil } }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if detail != nil {
                        Composer(model: dummy, replyTo: $replyTo,
                                 onSend: { t, _, reply, named in await send(t, reply: reply, mentions: named) },
                                 placeholder: L.t("輸入訊息，@ 點名成員…", "Message, @ to call on a member…"),
                                 attach: false, mentionOptions: mentionOptions,
                                 quoteOf: { quoteOf($0) },
                                 onMemberCommand: isAdmin ? { member, command, text, picks in await runCommand(member, command, text: text, picks: picks) } : nil,
                                 onJump: { id in Task { await found(id) } })
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { [box] in box.top = $0 }
                .barFade()
            }
        }
        // A computer's side panel: checklist or search beside the room.
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if let k = side, app.wide {
                SidePanel(width: closeDetail != nil ? min(500, (app.pageWidth - (app.listColumnSet ?? min(420, max(380, app.windowWidth * 0.28)))) * 0.45) : min(500, app.windowWidth * 0.4)) {
                    Group { if k == "search" { searchView } else { checklistView } }.id(k).environment(\.closePanel) { side = nil }
                }
            }
        }
        .ignoresSafeArea(KeyboardWatch.ignored, edges: .bottom)
        .background(DP.page.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .coversTabBar(app)
        .softTopEdge()
        .toolbar {
            if let closeDetail {
                ToolbarItem(placement: .topBarLeading) {
                    Button { closeDetail() } label: { F7("chevron_left").navFace() }.buttonStyle(.plain)
                        .accessibilityLabel(L.t("返回", "Back")).accessibilityIdentifier("group.back")
                }.ownFace()
            }
            // A phone's navbar has the name at the left, by back (GroupRoomPage.vue max-width 480);
            // a wider one in the middle with the members and the lead under it.
            if app.wide {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(group?.name ?? L.t("群組", "Group")).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        if let g = group {
                            Text("\(g.members?.count ?? 0) " + L.t("位成員", "members") + " · " + L.t("主負責", "Lead") + " " + titleOf(g.lead, nil))
                                .font(.system(size: 12)).opacity(0.6).lineLimit(1)
                        }
                    }
                    .foregroundStyle(DP.text)
                }
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    // The room the buttons leave (four round 44s 16 apart, three without the terminal).
                    Text(group?.name ?? L.t("群組", "Group")).font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
                        // As wide as the name, at most that room; a longer one is cut short.
                        .frame(width: min(ceil(((group?.name ?? L.t("群組", "Group")) as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]).width) + 1,
                                          max(60, app.windowWidth - (isAdmin ? 360 : 300))), alignment: .leading)
                        .padding(.leading, 8)
                }.ownFace()
            }
            // Each its own round button, 16 apart, in the PWA's order: checklists, search, settings, terminal.
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 16) {
                    Button { if app.wide { side = side == "checklist" ? nil : "checklist" } else { showChecklist = true } } label: { F7("checkmark_square").navFace() }
                        .help(L.t("待辦事項", "To-do list")).accessibilityLabel(L.t("待辦事項", "To-do list")).accessibilityIdentifier("group.nav.checklist")
                    Button { if app.wide { side = side == "search" ? nil : "search" } else { showSearch = true } } label: { F7("search").navFace() }
                        .help(L.t("搜尋這個群組", "Search this group")).accessibilityLabel(L.t("搜尋這個群組", "Search this group")).accessibilityIdentifier("group.nav.search")
                    Button { showSettings = true } label: { F7("person_2").navFace() }.help(L.t("群聊設定", "Group settings")).accessibilityLabel(L.t("群聊設定", "Group settings"))
                        .accessibilityIdentifier("group.settings")
                    if isAdmin {
                        // A member's terminal, the member chosen first (GroupRoomPage.vue group-terminal, a GlassDropdown).
                        GlassMenuButton(items: {
                            members.map { m in GlassMenuItem(icon: "", label: (m.title ?? "") + (m.id == group?.lead ? " · " + L.t("主負責", "Lead") : "")) { terminalFor = m } }
                        }, lift: 0) { F7("chevron_left_slash_chevron_right").navFace() }
                        .accessibilityLabel(L.t("開啟成員的終端機", "Open a member’s terminal"))
                        .accessibilityIdentifier("group.terminal")
                    }
                }
                .buttonStyle(.plain).foregroundStyle(DP.text)
            }.ownFace()
        }
        .task { watch(); await load(); await checkUnsent() }
        .task { if let r: ConversationsReply = try? await app.client.get("conversations") { others = r.conversations ?? [] } }
        .onAppear { shown = true; watch() }
        .onDisappear { shown = false; watch() }
        .onChange(of: tabOnScreen) { _, _ in watch() }
        .onChange(of: app.changeTick) { _, _ in Task { await load() } }
        .pushSheet(isPresented: $showChecklist) { checklistView }
        .pushSheet(isPresented: $showSearch) { searchView }
        .onChange(of: app.wide) { _, w in if !w { side = nil } }
        .fullScreenCover(item: $terminalFor) { m in
            // group-terminal-popup: a round ✕ and the member's name at the left in its own bar
            // (7 lower than a system bar), the terminal under it (measured).
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button { terminalFor = nil } label: { F7("xmark").navFace() }.buttonStyle(.plain)
                        .offset(y: 3.3)
                        .accessibilityLabel(L.t("關閉終端機", "Close the terminal"))
                    Text(m.title ?? "").font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        .padding(.leading, 42)
                    Spacer(minLength: 16)
                }
                .foregroundStyle(DP.text)
                .padding(.horizontal, 20).frame(height: 44).padding(.top, 7)
                TerminalPane(client: app.client, path: "terminal/" + m.id, claude: true)
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 5.3)
                    .background(Color(hex: 0x121212), ignoresSafeAreaEdges: .bottom)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .background(DP.page.ignoresSafeArea())
        }
        .pushSheet(isPresented: $showSettings) {
            if let g = group { GroupFormSheet(group: g) { _ in showSettings = false; await load() } }
        }
        .sheet(isPresented: Binding(get: { selecting != nil }, set: { if !$0 { selecting = nil } })) {
            NavigationStack {
                SelectableText(text: selecting ?? "")
                    .navigationTitle(L.t("選取文字", "Select text")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L.t("完成", "Done")) { selecting = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private func row(_ m: Message, quote: [QuoteItem]?, look: RowLook) -> some View {
        switch m.kind {
        case .login: SignInCard(message: m, conversationId: m.agentId ?? "")
        case .title: SystemLine(message: m)
        case .card(let info): ChatCard(message: m, info: info, found: look.found == m.id)
        case .bubble:
            MessageBubble(message: m, agentId: m.agentId ?? "", avatar: nil, isAdmin: look.isAdmin, quote: quote,
                          onReply: { replyTo = m },
                          onJump: { id in Task { await found(id) } },
                          onPeerDraft: { _ in },
                          onMenu: { rowF, bubbleF in openBubbleMenu(m, row: rowF, bubble: bubbleF) },
                          hidden: look.lifted == m.id,
                          found: look.found == m.id)
                .equatable()
                .accessibilityAction(named: L.t("回覆", "Reply")) { replyTo = m }
                .accessibilityAction(named: L.t("複製", "Copy")) { UIPasteboard.general.string = m.text ?? "" }
        }
    }

    /// The owner's reply shows what it answers (MessageList.vue quotes, replyTo only).
    private func quote(_ m: Message) -> [QuoteItem]? {
        guard m.role == "user", let r = m.replyTo else { return nil }
        if let q = bubbles.first(where: { $0.id == r }) { return [quoteOf(q)] }
        return (m.replyPreview ?? "").isEmpty ? nil : [QuoteItem(id: r, text: m.replyPreview ?? "")]
    }

    private func quotes(_ list: [Message]) -> [String: [QuoteItem]] {
        var out: [String: [QuoteItem]] = [:]
        for m in list where m.role == "user" && m.replyTo != nil { out[m.id] = quote(m) }
        return out
    }

    private func quoteOf(_ m: Message) -> QuoteItem {
        let b = bubbles.first { $0.id == m.id } ?? m
        // Without the pictures it names who said it.
        let avatar: String? = app.agentAvatars && b.role == "assistant" ? (b.speaker?["avatar"]?.string ?? "") : nil
        let text = (b.text ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        // One's own words are quoted without a name (MessageList.vue quoteWho).
        let who = b.role == "assistant" && avatar == nil ? (b.speaker?["label"]?.string ?? "") : ""
        return QuoteItem(id: b.id, who: who, avatar: avatar, text: text)
    }

    private func openBubbleMenu(_ m: Message, row: CGRect, bubble: CGRect) {
        let copy = MessageBubble(message: m, agentId: m.agentId ?? "", avatar: nil, isAdmin: isAdmin, quote: quote(m),
                                 onReply: {}, onPeerDraft: { _ in }, lifted: true)
        liftedId = m.id
        let close = { app.cover = nil; liftedId = nil }
        var buttons: [(String, String, () -> Void)] = []
        if let t = m.text, !t.isEmpty {
            buttons.append(("doc_on_doc", L.t("複製這則訊息", "Copy this message"), { UIPasteboard.general.string = t }))
            buttons.append(("selection_pin_in_out", L.t("選取文字", "Select text"), { selecting = t }))
        }
        buttons.append(("arrowshape_turn_up_left", L.t("回覆", "Reply"), { replyTo = m }))
        app.cover = AnyView(BubbleMenuLayer(row: row, bubble: bubble, sent: m.isSent, content: AnyView(copy.environment(\.liftedUnder, box.bar)), buttons: buttons, floor: box.top, close: close))
    }

    private var checklistView: some View {
        ChecklistSheet(model: dummy, lists: detail?.checklists ?? []) { body in
            do { let d: GroupDetail = try await app.client.call("POST", "groups/\(groupId)/checklist", json: body); apply(d) }
            catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        }
    }
    private var searchView: some View {
        ChatSearchSheet(agentId: "", groupId: groupId) { id in Task { await found(id) } }
    }

    /// Watched only while it is the page showing.
    private func watch() {
        let on = shown && tabOnScreen
        guard on != onScreen || (on && app.currentView != groupId) else { return }
        onScreen = on
        if on { app.viewing(groupId) } else if app.currentView == groupId { app.viewing(nil) }
    }

    /// from: the window starts `pad` messages before that one and runs to the newest (groups.js loadRoom).
    @discardableResult
    private func load(from: String? = nil, pad: Int? = nil) async -> Bool {
        var q: [String: String?] = ["viewing": onScreen ? "1" : nil]
        if let from { q["from"] = from; q["pad"] = pad.map(String.init) } else { q["limit"] = String(max(50, min(200, messages.count))) }
        if !opened { q["open"] = "1" }
        do { let d: GroupDetail = try await app.client.get("groups/\(groupId)", query: q); opened = true; apply(d); error = nil; return true }
        catch let e as APIError where e.isSignedOut { app.sessionEnded() }
        catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        return false
    }

    /// An answer carries the room's newest messages: older ones already shown (paged back to, or
    /// brought in by a jump) stay in front of them, so a poll or a send does not take the reader's
    /// place away. An answer that already reaches further back is taken as it is (groups.js place).
    private func apply(_ d: GroupDetail) {
        if detail == nil { firstShown = Date() }
        detail = d
        if let first = d.messages.first, let seam = messages.firstIndex(where: { $0.id == first.id }), seam > 0 {
            messages = Array(messages[..<seam]) + d.messages
        } else {
            messages = d.messages; hasOlder = d.hasOlder
        }
    }

    /// Older messages above the reader: the room asks from its first message with a page before it.
    private func loadOlder() async {
        guard hasOlder, !olderBusy, let first = messages.first?.id else { return }
        olderBusy = true
        defer { olderBusy = false }
        await load(from: first, pad: 50)
    }

    /// A search result or a quote of a message older than those shown is brought in first, from a
    /// few before it to the newest. Not brought in (further back than a room loads, or not in
    /// this room at all): said, and the reader stays where they were (GroupRoomPage.vue found).
    private func found(_ id: String) async {
        if !messages.contains(where: { $0.id == id }) {
            let following = atBottom
            atBottom = false
            if hasOlder, !(await load(from: id, pad: 10)) { atBottom = following; return }
            if !messages.contains(where: { $0.id == id }) {
                atBottom = following
                let truncated = (group?.messageTotal ?? 0) > messages.count
                app.say(truncated ? L.t("這則訊息太舊，群聊最多往回顯示 1000 則", "This message is too old: a group chat shows at most its last 1000 messages") : L.t("這個群聊裡找不到這則訊息", "This message is not in this group chat"))
                return
            }
        }
        atBottom = false
        scrollTarget = id
    }

    /// GroupRoomPage.vue send: a message whose answer never came (no connection, a 5xx) may or may
    /// not have been stored, so its request id is kept (GroupUnsent) and the reader chooses: close
    /// (the same draft sent again is the retry), retry the same request now, or send a new
    /// message. Nothing is sent by itself. True once it is known to be stored.
    private func send(_ text: String, reply: String?, mentions picks: [MentionPick]) async -> Bool {
        guard let owner = app.user?.id else { return false }
        let seat = app.seat
        let gid = groupId, unsent = GroupUnsent.shared
        let print = GroupUnsent.print(owner: owner, group: gid, text: text, picks: picks, quote: reply)
        var key = unsent.find(owner: owner, group: gid, print: print)?.key ?? {
            let k = GroupUnsent.newKey()
            unsent.keep(.init(owner: owner, group: gid, print: print, key: k, until: Date().addingTimeInterval(GroupUnsent.keepFor)))
            return k
        }()
        while true {
            var body: [String: Any] = ["text": text, "mentions": picks.map(\.json), "requestId": key]
            if let reply { body["replyTo"] = reply }
            do {
                let d: GroupDetail = try await seat.client.call("POST", "groups/\(gid)/messages", json: JSONBody(body), still: app.still(seat))
                guard app.holds(seat) else { return false }
                unsent.drop(key)
                apply(d); atBottom = true
                return true
            } catch {
                guard app.holds(seat) else { return false }
                // Refused (4xx): not stored, so nothing to retry under this id.
                if let e = error as? APIError, (400..<500).contains(e.status) { unsent.drop(key); failed(e); return false }
                let choice = await unknownSend(error)
                guard app.holds(seat) else { return false }
                switch choice {
                case .close: return false
                case .retry:
                    guard unsent.record(key) != nil else { expiredSend(); return false }
                case .anew:
                    guard unsent.record(key) != nil else { expiredSend(); return false }
                    unsent.drop(key)
                    key = GroupUnsent.newKey()
                    unsent.keep(.init(owner: owner, group: gid, print: print, key: key, until: Date().addingTimeInterval(GroupUnsent.keepFor)))
                }
            }
        }
    }
    private enum UnsureChoice { case close, retry, anew }
    /// Not known whether it was stored: the reader chooses.
    private func unknownSend(_ e: Error) async -> UnsureChoice {
        let reason = (e as? APIError)?.message ?? e.localizedDescription
        return await withCheckedContinuation { (cont: CheckedContinuation<UnsureChoice, Never>) in
            // Answered once: a choice, or Close when the dialog goes another way (another shown over it).
            let once = Once(cont)
            let go = once
            unsure = once
            problem = ConfirmRequest(title: L.t("傳送結果不明", "Not known whether it was sent"),
                text: L.t("沒有收到伺服器的回應，這則訊息可能已經送出，也可能沒有。", "No answer came from the server: this message may or may not have been sent.") + " " + reason + " " +
                    L.t("重試原請求：從第一次送出起 10 分鐘內有效，伺服器比對這個群最近 1000 則，已收到就不會再存一則。另送新訊息：用新的請求送出，如果第一次其實已送出，群裡會有兩則。",
                        "Retry the same request: for 10 minutes from the first try, the server checks it against the group's newest 1000 messages and does not store it twice. Send as a new message: a new request; if the first did arrive, the group gets two."),
                choices: [ConfirmChoice(label: L.t("關閉", "Close"), cancel: true) { go.resume(returning: .close) },
                          ConfirmChoice(label: L.t("重試原請求", "Retry the same request")) { go.resume(returning: .retry) },
                          ConfirmChoice(label: L.t("另送新訊息（可能重複）", "Send as a new message (may make two)")) { go.resume(returning: .anew) }])
            once.dialog = problem?.id
        }
    }
    /// The unsure dialog's answer, given once.
    private final class Once {
        private var cont: CheckedContinuation<UnsureChoice, Never>?
        var dialog: UUID?
        init(_ c: CheckedContinuation<UnsureChoice, Never>) { cont = c }
        func resume(returning v: UnsureChoice) { cont?.resume(returning: v); cont = nil }
    }
    /// Past the record's ten minutes (or signed out meanwhile): neither choice can be made safely.
    private func expiredSend() {
        problem = ConfirmRequest(title: L.t("傳送結果不明", "Not known whether it was sent"),
            text: L.t("這則訊息的保留時間（第一次送出起 10 分鐘）已過，無法確定是否已送出。草稿還在：請先看群裡有沒有這則，再決定要不要重新傳送。",
                      "This message was first sent more than 10 minutes ago, so whether it was sent can no longer be checked. Your draft is kept: look in the group for it, then decide whether to send it again."))
    }
    /// Asked once, on opening the room: each message of this account and group the app is unsure of.
    /// Stored: said, and dropped. Not found: not proof it never arrived, so said as not known and kept.
    private func checkUnsent() async {
        guard let owner = app.user?.id else { return }
        let seat = app.seat, unsent = GroupUnsent.shared
        for r in unsent.kept where r.owner == owner && r.group == groupId && !unsent.checked.contains(r.key) {
            unsent.checked.insert(r.key)
            let v: JSONValue? = try? await seat.client.get("groups/\(groupId)/requests/\(r.key)")
            guard app.holds(seat) else { return }
            guard let v else { unsent.checked.remove(r.key); continue }
            let sent = v["sent"]?.bool == true
            if sent { unsent.drop(r.key) }
            problem = ConfirmRequest(title: L.t("傳送結果不明", "Not known whether it was sent"), text: sent
                ? L.t("上一則沒有收到回應的訊息其實已經送出，不用再送一次。", "The last message whose answer was lost did reach the group: no need to send it again.")
                : L.t("上一則沒有收到回應的訊息目前查不到，但無法確定沒有送出。從第一次送出起 10 分鐘內，再按一次傳送同樣內容會重試原請求，伺服器會比對這個群最近 1000 則，已收到的不會再存一則；要另送一則新的，請在失敗提示選「另送新訊息」。",
                      "The last message whose answer was lost cannot be found now, but that does not prove it was not sent. For 10 minutes from the first try, sending the same message again retries the same request, which the server checks against the group's newest 1000 messages and does not store twice; to send a new one, choose \"Send as a new message\" when the send fails."))
        }
    }

    /// A terminal command for one member runs in its terminal, which then opens (commandInGroup).
    /// The message it was written in goes with it, with its picks, which the server checks it against.
    private func runCommand(_ memberId: String, _ command: String, text: String, picks: [MentionPick]) async -> Bool {
        let seat = app.seat
        do {
            let d: GroupDetail = try await seat.client.call("POST", "groups/\(groupId)/command", json: JSONBody(["agentId": memberId, "command": command, "text": text, "mentions": picks.map(\.json)]), still: app.still(seat))
            guard app.holds(seat) else { return false }
            apply(d)
            terminalFor = members.first { $0.id == memberId }
            return true
        } catch { if app.holds(seat) { failed(error) }; return false }
    }
    private func failed(_ e: Error) {
        problem = ConfirmRequest(title: L.t("傳送失敗", "Not sent"), text: (e as? APIError)?.message ?? e.localizedDescription)
    }
}
