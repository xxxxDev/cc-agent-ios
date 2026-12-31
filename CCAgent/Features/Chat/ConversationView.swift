import SwiftUI

/// One agent's chat (ConversationPage.vue on a phone): name and light in the middle of
/// the navbar, the buttons an admin chose at the right with the rest under ⋯, the
/// bubbles, the cards that ask, and the floating composer; no tab bar.
struct ConversationView: View {
    @Environment(AppState.self) private var app
    let agentId: String
    var jumpTo: String?
    @State private var model: ConversationModel
    @State private var replyTo: Message?
    @State private var showChecklist = false
    @State private var showFiles = false
    @State private var showProfile = false
    @State private var showUsage = false
    /// Agent Profile opened from the usage view at 自動壓縮時機.
    @State private var profileAutoCompact = false
    @State private var reportsFor: ReportsTarget?
    @State private var editor = ProfileEditor()
    @State private var showSearch = false
    @State private var atBottom = true
    @State private var ends = Ends()
    /// Which end is near (1 the top, 2 the bottom), and whether a page is being put in there.
    @MainActor private final class Ends { var near = 0; var feeding = false }
    /// Set once the first load has landed at the bottom: until then nothing scrolls animated, or
    /// the thinking bubble slides down from the top as the messages come in.
    @State private var landed = false
    @State private var interrupting = false
    @State private var prefs: AgentListPrefs?
    @State private var foundId: String?
    @State private var foundRun = 0
    @State private var liftedId: String?
    /// Where the composer starts on screen: the long-press menu keeps above it.
    /// Where the box starts, for the long press alone: moving draws nothing again.
    @State private var box = BoxPlace()
    @State private var selecting: String?
    /// The Claude terminal in place of the chat (ConversationPage.vue terminalOpen, a phone).
    @State private var terminalOpen = false
    @State private var terminalSwitch = false
    @State private var navReady = false
    @State private var dropped: [URL] = []
    @State private var reportCard: Message?
    @Environment(\.tabOnScreen) private var tabOnScreen
    @State private var shown = true
    @State private var dragged: Int?
    @State private var terminalDragged: Int?
    @State private var arrivals = Arrivals()
    @State private var pageStarts = PageStarts()
    @State private var quotesKept = Kept<String, [String: [QuoteItem]]>()
    @State private var cellToken = SplitView.Store.Token()
    // The computer layout: the side panel open (one at a time), the terminal's share of the
    // width beside the chat, the chat given up to the terminal, the buttons' computer order.
    @State private var side: String?
    @State private var terminalShare: Double = 0.5
    /// A split cell keeps its own share of its width (agent-chat.js TERMINAL_SHARE_KEY).
    private var shareKey: String { cell == nil ? "cc-terminal-share" : "cc-terminal-share-cell" }
    @State private var chatHidden = false
    @State private var navOrder: [String] = ConversationView.navAll
    @State private var transcriptSwitch = false
    /// What the operation shield shows, nil when it is down.
    @State private var shielded: String?
    /// The bubble whose turn Transcript 檢視 shows.
    @State private var inspectId: String?
    @Environment(\.closeDetail) private var closeDetail
    static let navAll = ["usage", "checklist", "files", "search", "terminal", "transcript", "profile"]
    /// What the last chat read, shown while this one's own answers come.
    @MainActor static var lastPrefs: AgentListPrefs?
    @MainActor static var lastSwitch = false

    /// A cell of the split view (SplitView.vue): its own bar in place of the navbar, the
    /// agent picker and 單獨打開 from the split view.
    struct Cell { let picker: AnyView; let openAlone: () -> Void; var index = 0 }
    var cell: Cell?
    @State private var cellWidth: CGFloat = 0

    init(agentId: String, jumpTo: String? = nil, cell: Cell? = nil, model: ConversationModel? = nil) {
        self.agentId = agentId
        self.jumpTo = jumpTo
        self.cell = cell
        _model = State(initialValue: model ?? ConversationModel(id: agentId))
    }

    private var isAdmin: Bool { app.user?.isAdmin == true }
    @State private var mentionAgents: [Agent] = []
    @State private var mentionGroups: [ChatGroup] = []
    @State private var mentionLists: [ListGroup] = []

    /// "@" for an admin (agent-chat.js mention): the group chats, the other agents, and the
    /// agents on another computer this one is linked to.
    private var mentionOptions: [MentionOption] {
        guard isAdmin else { return [] }
        var out = mentionGroups.map { MentionOption(id: $0.id, title: $0.name ?? "", section: L.t("群聊", "Group chats"), group: true) }
        for (label, agents) in AgentSource.sections(mentionAgents.filter { $0.id != agentId }, mentionLists) {
            out += agents.map { MentionOption(id: $0.id, title: $0.title ?? "", avatar: $0.avatar, section: label) }
        }
        for t in model.detail?.raw["peerLink"]?["targets"]?.array ?? [] {
            guard let pair = t["pairId"]?.string, let a = t["agentId"]?.string else { continue }
            out.append(MentionOption(id: "peer:" + pair + ":" + a, title: t["to"]?.string ?? a, avatar: t["icon"]?.string, section: L.t("另一台電腦", "Another machine")))
        }
        return out
    }

    /// The Claude terminal: in place of the chat on a phone, beside it on a computer.
    @ViewBuilder private var terminalView: some View {
        if let a = model.agent {
            TerminalTabs(conversationId: agentId,
                         acceptFiles: terminalTakes,
                         avatar: a.avatar, agentState: a.activity || a.phase == "busy" && a.connected == true ? "working" : a.connected == true ? "online" : "offline")
                .id(model.detail?.raw["sessionId"]?.string ?? "")
                .ignoresSafeArea(.container, edges: .bottom)
        }
    }
    private var terminalTakes: Bool { app.user?.isAdmin == true && model.agent?.mode == "claude" && model.detail?.raw["terminalFiles"]?["ok"]?.bool == true }
    /// Files dragged are shown by part (not in a split cell: SplitCell.vue has the one picture).
    private var dropSplit: Bool { terminalSide && cell == nil && app.user?.isAdmin == true }
    /// terminalSide (agent-chat.js): the terminal as a column beside the chat.
    private var terminalSide: Bool { terminalOpen && canTerminal && app.wide }

    var body: some View {
        Group {
            if terminalSide {
                GeometryReader { g in
                    let w = g.size.width
                    // The terminal's share of the width; the chat keeps 360 and the terminal 320.
                    let tw = chatHidden ? w : max(320, min(terminalShare * w, w - 360))
                    HStack(spacing: 0) {
                        if !chatHidden { chatColumn.overlay { operationShield }.frame(width: max(0, w - tw - 1)) }
                        Rectangle().fill(DP.text.opacity(0.12)).frame(width: 1)
                            .overlay {
                                Color.clear.frame(width: 12).contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("chatPage"))
                                        .onChanged { v in
                                            let width = w - v.location.x
                                            if w - width < 360 { chatHidden = true; return }
                                            chatHidden = false; terminalShare = max(320, width) / w
                                        }
                                        .onEnded { _ in UserDefaults.standard.set(terminalShare, forKey: shareKey) })
                                    .onTapGesture(count: 2) { chatHidden = false; terminalShare = 0.5; UserDefaults.standard.removeObject(forKey: shareKey) }
                                    .accessibilityIdentifier("terminal.resize")
                            }
                            .zIndex(1)
                        terminalView
                            .environment(\.terminalDrag, dropSplit ? $terminalDragged : nil)
                            // One that cannot take files leaves them to the chat.
                            .onDrop(of: dropSplit && !terminalTakes ? [.item] : [], delegate: ChatFileDrop(count: $terminalDragged) { dropped += $0 })
                            .overlay {
                                if dropSplit, let n = terminalDragged ?? dragged {
                                    FileDropOverlay(zone: .terminal, on: terminalDragged != nil && terminalTakes, off: !terminalTakes, count: n)
                                }
                            }
                            .animation(.easeOut(duration: 0.15), value: terminalDragged)
                            .animation(.easeOut(duration: 0.15), value: dragged)
                            .frame(width: chatHidden ? w - 1 : tw)
                    }
                    .coordinateSpace(name: "chatPage")
                }
            } else {
                // A computer's side panel: one at a time, beside the chat, the composer narrower.
                HStack(spacing: 0) {
                    chatColumn.overlay { operationShield }.overlay { if terminalOpen, canTerminal { terminalView } }
                    if let k = side, app.wide {
                        SidePanel(width: panelWidth) {
                            panel(k).id(k).environment(\.closePanel) { side = nil; inspectId = nil }
                        }
                    }
                }
                .animation(.easeOut(duration: 0.2), value: side)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { if cell != nil { cellBar } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cellWidth = $0 }
        .ignoresSafeArea(KeyboardWatch.ignored, edges: .bottom)
        .background(DP.page.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .coversTabBar(app)
        .softTopEdge()
        .toolbar {
            // Beside the list: back closes the chat and the list has the page again.
            if let closeDetail {
                ToolbarItem(placement: .topBarLeading) {
                    Button { closeDetail() } label: { F7("chevron_left").navFace() }.buttonStyle(.plain)
                        .accessibilityLabel(L.t("返回", "Back")).accessibilityIdentifier("chat.back")
                }.ownFace()
            }
            // A computer's navbar has the name at the left, by back (the row of buttons leaves the middle no room).
            // In the middle as in the PWA, unless a narrow chat beside the list leaves it no room.
            if app.wide && chatRoom < 800 { ToolbarItem(placement: .topBarLeading) { header.fixedSize() } }
            else { ToolbarItem(placement: .principal) { header } }
            // Each its own round button, 16 apart (skin.css .chat-page .navbar .right gap).
            ToolbarItem(placement: .topBarTrailing) { HStack(spacing: 16) { navButtons }.buttonStyle(.plain).foregroundStyle(DP.text) }.ownFace()
        }
        .onChange(of: app.wide) { _, wide in if !wide { side = nil; inspectId = nil } }
        .onChange(of: terminalOpen) { _, open in if !open { chatHidden = false } }
        // A keyboard: ⌘F searches this chat (not in the terminal), Esc lets go of a reply.
        .background {
            Group {
                Button("") {
                    if terminalSide && chatHidden { return }
                    if app.wide && !terminalSide { side = "search" } else { showSearch = true }
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!tabOnScreen)
                // Not from a tab behind: it would stop a reply out of sight. In a split it is the cell last
                // touched; with a terminal beside the chat, or a side panel in a cell, it is theirs.
                if tabOnScreen, !(terminalOpen && canTerminal), cell == nil || side == nil, replyTo != nil || canInterrupt {
                    EscapeKey(cell: cell?.index) { if replyTo != nil { replyTo = nil } else { stopTurn() } }
                }
            }
            .opacity(0).accessibilityHidden(true)
        }
        .task {
            watch()
            // The navbar's buttons wait for the agent, the button order and the terminal
            // switch together, so they appear once in their places instead of trading icons
            // as each answer lands.
            async let listPrefs: AgentListPrefs? = try? app.client.get("agent-list")
            async let prefsJSON: JSONValue? = isAdmin ? (try? await app.client.get("preferences", as: JSONValue.self)) : nil
            model.place = { [pageStarts] in pageStarts.place($0) }
            if let jumpTo { await model.jump(app, to: jumpTo) } else { await model.load(app) }
            let (p, pj) = await (listPrefs, prefsJSON)
            prefs = p ?? Self.lastPrefs; if let p { Self.lastPrefs = p }
            if let n = p?.uploadMaxBytes, n > 0 { app.uploadMaxBytes = n }
            let t: Bool? = isAdmin ? pj?["terminalSwitch"]?.bool : false
            terminalSwitch = t ?? Self.lastSwitch; Self.lastSwitch = terminalSwitch
            transcriptSwitch = pj?["transcriptSwitch"]?.bool == true
            // agentPreferences.js takeNavOrder: the admin's order, the rest after it.
            if let o = pj?["navOrder"]?.array?.compactMap(\.string) ?? p?.navOrder {
                navOrder = Array(NSOrderedSet(array: o.filter { Self.navAll.contains($0) } + Self.navAll)) as? [String] ?? Self.navAll
            }
            // On a computer each agent's terminal stays as it was left (cc-agent-terminal-open).
            // Agents open on their terminal when an admin set them to (the Admin page).
            if cell == nil, canTerminal, terminalSwitch, jumpTo == nil || app.wide,
               pj?["openView"]?.string == "terminal" || (app.wide && Self.terminalsOpen().contains(agentId)) { terminalOpen = true }
            let n = UserDefaults.standard.double(forKey: shareKey); if n > 0 && n < 1 { terminalShare = n }
            navReady = true
            if isAdmin { await model.loadCommands(app) }
            if isAdmin {
                async let ga: GroupsView.Reply? = try? app.client.get("groups")
                async let aa: ConversationsReply? = try? app.client.get("conversations")
                async let la: AgentListPrefs? = try? app.client.get("agent-list")
                mentionGroups = (await ga)?.groups ?? []; mentionLists = (await la)?.groups ?? []; mentionAgents = (await aa)?.conversations ?? []
            }
        }
        .onAppear {
            shown = true; watch()
            if let i = cell?.index { SplitView.Store.shared.register(i, cellToken) { go in editor.askDiscard(go) } }
        }
        .onDisappear {
            shown = false; watch()
            if let i = cell?.index { SplitView.Store.shared.unregister(i, cellToken) }
        }
        .onChange(of: tabOnScreen) { _, _ in watch() }
        .onChange(of: app.changeTick) { _, _ in Task { await model.load(app) } }
        .sheet(isPresented: Binding(get: { selecting != nil }, set: { if !$0 { selecting = nil } })) {
            NavigationStack {
                SelectableText(text: selecting ?? "")
                    .navigationTitle(L.t("選取文字", "Select text")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L.t("完成", "Done")) { selecting = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
        .pushSheet(isPresented: $showChecklist) { ChecklistSheet(model: model) }
        .pushSheet(isPresented: $showFiles) {
            FilesSheet(agentId: agentId, title: model.agent?.title ?? "agent", archived: model.detail?.raw["archived"]?.bool == true,
                       changeKey: (model.messages.last?.id ?? "") + "|\(model.messages.reduce(0) { $0 + $1.files.count })") { id in Task { await model.jump(app, to: id) } }
                
        }
        .pushSheet(isPresented: $showProfile, onDismiss: {
            // Opened from the usage page: back to it (agent-chat.js profileFromUsage).
            let back = profileAutoCompact && model.operation == nil
            profileAutoCompact = false
            if back { showUsage = true }
        }) {
            AgentProfileSheet(model: model, editor: editor, autoCompactFirst: profileAutoCompact) { id, title in
                Task { try? await Task.sleep(for: .milliseconds(450)); reportsFor = ReportsTarget(id: id, title: title) }
            }
            
        }
        .pushSheet(isPresented: $showUsage) {
            UsageSheet(model: model) {
                Task { try? await Task.sleep(for: .milliseconds(450)); profileAutoCompact = true; showProfile = true }
            }
            
        }
        .pushSheet(item: $reportsFor) { t in
            NavigationStack {
                AccessReportsView(agentId: t.id, agentTitle: t.title)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button { reportsFor = nil } label: { F7("xmark") }.buttonStyle(NavFaceStyle()).accessibilityLabel(L.t("關閉", "Close")) }.ownFace() }
            }
            
        }
        .pushSheet(isPresented: $showSearch) {
            ChatSearchSheet(agentId: agentId) { id in Task { await model.jump(app, to: id) } }
        }
        .confirmDialog($editor.pageConfirm)
        .reportPopup($reportCard) { Task { await model.load(app) } }
        // A sheet over the page says it itself.
        .problemDialog(model, when: !showProfile && !showChecklist)
        // Starting, compacting… show over the chat: the profile and the terminal make way
        // (agent-chat.js runAgentOperation).
        .onChange(of: model.operation) { _, op in
            guard op != nil else { return }
            showProfile = false; terminalOpen = false
            if side == "profile" { side = nil }
        }
        .onChange(of: app.handOff[agentId], initial: true) { _, _ in takeHandOff() }
    }

    private var chatColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not a lazy stack: it guesses the height of rows not drawn yet, and scrolled to the end of a
                // guess too tall (the keyboard coming up, a reply landing) it can show nothing at all.
                // See MessagePages.
                Column {
                    // An agent stuck in an error says so, with 重新連線 (ConversationPage.vue lastError).
                    if let e = model.detail?.raw["lastError"]?.string, !e.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(e).font(.system(size: 15)).foregroundStyle(DP.text).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button { Task { await model.operate(app, "restart") } } label: {
                                Text(L.t("重新連線", "Reconnect")).font(.system(size: 15, weight: .semibold)).foregroundStyle(DP.onAccent)
                                    .frame(maxWidth: .infinity).frame(height: 36).background(Capsule().fill(DP.accent))
                            }
                            .buttonStyle(.plain).disabled(model.operation != nil)
                            .accessibilityIdentifier("chat.reconnect")
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DP.red.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DP.red.opacity(0.45), lineWidth: 1))
                        .padding(.horizontal, 12).padding(.top, 8)
                    }
                    permissionCards
                    if model.hasOlder {
                        Button { Task { await model.loadOlder(app); feed() } } label: {
                            if model.loadingOlder { ProgressView() } else { Text(L.t("載入更早的對話", "Load earlier turns")).font(.system(size: 14)).foregroundStyle(DP.accentBlue) }
                        }
                        // As tall either way: what is read does not move.
                        .frame(height: 20)
                        .buttonStyle(.plain).padding(.top, 6)
                    }
                    if model.messages.isEmpty && model.detail != nil {
                        Text(L.t("說明你的目標、背景，或想釐清的問題。", "Describe your goal, context, or question.")).font(.system(size: 12)).foregroundStyle(DP.text2).padding(.top, 20)
                    }
                    MessagePages(messages: model.messages, quotes: quotesKept.value("\(model.version)|\(model.agent?.avatar ?? "")|\(L.english)|\(app.agentAvatars ? "" : model.agent?.name ?? "-")") { quoteMap },
                                 look: rowLook, starts: pageStarts, arrivals: arrivals) { m, quote, look in row(m, quote: quote, look: look) }
                    ForEach(model.pending) { p in PendingBubble(pending: p, retry: { Task { await model.retry(app, p) } }, discard: { model.discard(p) }).padding(.top, 28) }
                    if model.hasNewer {
                        Button(L.t("載入較新的訊息", "Load newer messages")) { Task { await model.loadNewer(app); feed() } }
                            .font(.system(size: 14)).foregroundStyle(DP.accentBlue).buttonStyle(.plain)
                    }
                    // conversationStatus.js, read again every second: the background work, then the turn.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(spacing: 28) {
                            if !backgroundText.isEmpty { TypingBubble(avatar: model.agent?.avatar, text: backgroundText) }
                            if typing {
                                TypingBubble(avatar: model.agent?.avatar, text: progressText, note: progressText.isEmpty ? "" : (raw?["progress"]?["note"]?.string ?? ""),
                                             canStop: canInterrupt, stopping: interrupting) {
                                    stopTurn()
                                }
                            }
                        }
                        .padding(.top, backgroundText.isEmpty && !typing ? 0 : 14)
                        .padding(.bottom, backgroundText.isEmpty && !typing ? 0 : 11.4)
                    }
                    cards
                    // The newest time sits 36 above the box (or the reply line), as in the PWA;
                    // "bottom" is under that room, so scrolling to it shows the room too.
                    Color.clear.frame(height: 35)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.top, 8)
                .background { KeepsPlace(ids: model.messages.map(\.id)) }
            }
            // A short conversation starts under the header, as in the PWA; a long one opens at the newest.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // Not at the end of a window read further up: the page after it would be skipped.
            .defaultScrollAnchor(model.hasNewer || model.growing ? nil : .bottom, for: .sizeChanges)
            // The bar's bottom on screen, for a lifted bubble's copy buttons.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { [box] in box.bar = $0 }
            .scrollDismissesKeyboard(.interactively)
            .tapDismissesKeyboard()
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - g.contentInsets.bottom - 80
            } action: { _, now in atBottom = now }
            .onScrollPhaseChange { _, now in if now == .idle, landed { if atBottom { model.trim() }; model.letGo() } }
            // Earlier and newer messages come by themselves within 400 of either end (agent-chat.js onScroll).
            .onScrollGeometryChange(for: Int.self) { g in
                let overflow = g.contentSize.height > g.containerSize.height - g.contentInsets.top - g.contentInsets.bottom
                guard overflow else { return 0 }
                if g.contentOffset.y + g.contentInsets.top < 400 { return 1 }
                return g.contentSize.height + g.contentInsets.bottom - g.contentOffset.y - g.containerSize.height < 400 ? 2 : 0
            } action: { _, near in
                ends.near = near
                feed()
            }
            .onChange(of: model.messages.last?.id) { old, _ in
                // The first load lands at the bottom at once: animated, the thinking bubble slid
                // down from the top as the messages came in.
                if old == nil {
                    if model.scrollTarget == nil { proxy.scrollTo("bottom", anchor: .bottom) }
                    DispatchQueue.main.async { landed = true }
                    return
                }
                if model.scrollTarget == nil, !model.hasNewer, atBottom {
                    if model.messages.count > 100 { model.trim() }
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: model.pending.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: typing) { _, on in
                guard on, atBottom, model.scrollTarget == nil else { return }
                if landed { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } } else { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            // The reply line takes room above the box: the newest message stays in sight, as in the PWA.
            .onChange(of: replyTo?.id) { _, id in
                guard id != nil else { return }
                guard atBottom else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .onChange(of: model.scrollTarget) { _, t in
                guard let t else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    withAnimation { proxy.scrollTo(t, anchor: .center) }
                    model.scrollTarget = nil
                    // The same one found again glows again, for its full time (MessageList.vue jumpTo).
                    foundId = nil; foundRun += 1
                    let run = foundRun
                    DispatchQueue.main.async {
                        foundId = t
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { if foundRun == run { foundId = nil } }
                    }
                }
            }
            // Over the messages, just above the box: a box that grows (the keyboard up, a long
            // draft) lifts it with the safe area instead of running under it.
            .overlay(alignment: .bottomTrailing) {
                if !atBottom || model.hasNewer {
                    Button {
                        if model.hasNewer { Task { await model.toLatest(app); proxy.scrollTo("bottom", anchor: .bottom) } }
                        else { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                    } label: {
                        F7("chevron_down", size: 25).foregroundStyle(DP.text)
                            .frame(width: 40, height: 40)
                            .nativeGlass(Circle(), fallback: DP.panel, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.t("回到最新", "Back to the latest"))
                    .accessibilityIdentifier("chat.toBottom")
                    .padding(.trailing, 16).padding(.bottom, 16)
                    .transition(.opacity)
                }
            }
            // A screenshot or file dragged onto the chat joins the box's drafts.
            .onDrop(of: [.item], delegate: ChatFileDrop(count: $dragged) { dropped += $0 })
            .overlay {
                if dropSplit {
                    if let n = dragged ?? terminalDragged { FileDropOverlay(zone: .chat, on: dragged != nil || !terminalTakes, name: model.agent?.name ?? "", count: n) }
                } else if let n = dragged { FileDropOverlay(name: model.agent?.name ?? "", count: n) }
            }
            .animation(.easeOut(duration: 0.15), value: dragged)
            .animation(.easeOut(duration: 0.15), value: terminalDragged)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if let n = model.notice { Banner(text: n, color: DP.accentBlue) { model.notice = nil } }
                    // ConversationPage.vue's error block sits at the page's top, under the bar, where
                    // it is not seen: no red banner over the box.
                    Composer(model: model, replyTo: $replyTo, mentionOptions: mentionOptions, quoteOf: { quoteOf($0) }, dropped: $dropped,
                             onCommandRan: { card in if canTerminal, terminalSwitch, !card { terminalOpen = true } },
                             onJump: { id in Task { await model.jump(app, to: id) } },
                             onEscape: canInterrupt && !interrupting ? { stopTurn() } : nil)
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { [box] in box.top = $0 }
                .barFade(cell == nil)
            }
        }
    }

    /// A split cell's bar (SplitView.vue split-cell-bar): the light, the agent picker, the
    /// navbar's buttons as small icons (under ⋯ when the cell is too narrow: 230 + 36 each),
    /// and 單獨打開這個 Agent.
    @ViewBuilder private var cellBar: some View {
        if let cell {
            let keys = navReady ? desktopKeys : []
            let compact = cellWidth > 0 && cellWidth < 230 + 36 * CGFloat(keys.count)
            HStack(spacing: 8) {
                if let a = model.agent { Circle().fill(presenceColor(a)).frame(width: 8, height: 8).accessibilityLabel(a.presenceLabel) }
                cell.picker
                Spacer(minLength: 4)
                if compact {
                    if keys.contains("terminal") { cellIcon("terminal") }
                    GlassMenuButton(items: { keys.filter { $0 != "terminal" }.map { k in GlassMenuItem(icon: icon(k), label: label(k)) { open(k) } } }) { F7("ellipsis", size: 20) }
                        .accessibilityLabel(L.t("更多", "More"))
                } else {
                    ForEach(keys, id: \.self) { k in cellIcon(k) }
                }
                Button(action: cell.openAlone) { F7("arrow_up_right_square", size: 20).frame(width: 28, height: 28) }
                    .buttonStyle(.plain).help(L.t("單獨打開這個 Agent", "Open this agent on its own")).accessibilityLabel(L.t("單獨打開這個 Agent", "Open this agent on its own"))
            }
            .foregroundStyle(DP.text)
            .padding(.horizontal, 10).frame(height: 40)
            .background(DP.page)
            .overlay(alignment: .bottom) { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 1) }
        }
    }

    private func cellIcon(_ k: String) -> some View {
        let on = side == k || (k == "terminal" && terminalOpen)
        return Button { open(k) } label: {
            Group { if k == "usage" { ContextRing(usage: model.detail?.contextUsage).scaleEffect(0.85) } else { F7(icon(k), size: 20) } }
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? DP.text.opacity(0.16) : .clear))
        }
        .buttonStyle(.plain).help(label(k)).accessibilityLabel(label(k)).accessibilityIdentifier("cell.nav." + k)
    }

    /// About how wide this chat's page is: the page beside the sidebar, less the list column.
    private var chatRoom: CGFloat {
        closeDetail != nil ? app.pageWidth - (app.listColumnSet ?? min(420, max(380, app.windowWidth * 0.28))) : app.pageWidth
    }

    static func terminalsOpen() -> [String] { UserDefaults.standard.stringArray(forKey: "cc-agent-terminal-open") ?? [] }

    /// The side panel's width (chatPage.css): min(500, 40vw), or min(500, 45%) beside the list.
    private var panelWidth: CGFloat {
        if cell != nil { return min(500, cellWidth * 0.45) }
        return closeDetail != nil ? min(500, (app.pageWidth - (app.listColumnSet ?? min(420, max(380, app.windowWidth * 0.28)))) * 0.45) : min(500, app.windowWidth * 0.4)
    }

    @ViewBuilder private func panel(_ k: String) -> some View {
        switch k {
        case "checklist": ChecklistSheet(model: model)
        case "search": ChatSearchSheet(agentId: agentId) { id in Task { await model.jump(app, to: id) } }
        case "files":
            FilesSheet(agentId: agentId, title: model.agent?.title ?? "agent", archived: model.detail?.raw["archived"]?.bool == true,
                       changeKey: (model.messages.last?.id ?? "") + "|\(model.messages.reduce(0) { $0 + $1.files.count })") { id in Task { await model.jump(app, to: id) } }
        case "usage": UsageSheet(model: model) { side = "profile"; profileAutoCompact = true }
        case "transcript": TranscriptPanel(agentId: agentId, messageId: inspectId) { inspectId = nil }
        default:
            AgentProfileSheet(model: model, editor: editor, autoCompactFirst: profileAutoCompact) { id, title in
                reportsFor = ReportsTarget(id: id, title: title)
            }
        }
    }

    struct ReportsTarget: Identifiable { let id: String; let title: String }

    // MARK: rows

    /// The room above a row, as MessageList.vue spaces them (.message + .message 28, a card's
    /// margin 36 above and 4 below), less the room the PWA's footer takes under the time that
    /// the bubble here does not have: measured beside the home-screen PWA as 16
    /// between bubbles, 24 from a bubble to a card, 40 between cards, 32 from a card to a bubble.
    static func gap(_ m: Message, after prev: Message?) -> CGFloat {
        let card: (Message) -> Bool = { if case .card = $0.kind { return true }; if case .login = $0.kind { return true }; return false }
        guard let prev else { return card(m) ? 36 : 0 }
        if case .title = m.kind { return 18 }
        switch (card(prev), card(m)) {
        case (true, true): return 40
        case (false, true): return 24
        case (true, false): return 32
        default: return 16
        }
    }

    private var rowLook: RowLook {
        var icons: [String: String] = [:]
        for t in model.detail?.raw["peerLink"]?["targets"]?.array ?? [] { if let p = t["pairId"]?.string, let i = t["icon"]?.string, icons[p] == nil { icons[p] = i } }
        let inspect = side == "transcript" && app.wide && operationKind == nil
        return RowLook(avatar: model.agent?.avatar, isAdmin: isAdmin, icons: icons, inspect: inspect, inspected: inspect ? inspectId : nil, found: foundId, lifted: liftedId,
                       waiting: isAdmin ? model.waitingId : nil, sendingNow: model.sendingNow)
    }

    /// Reads nothing of the agent itself: its page would be drawn again with every change there.
    @ViewBuilder private func row(_ m: Message, quote: [QuoteItem]?, look: RowLook) -> some View {
        switch m.kind {
        case .login: SignInCard(message: m, conversationId: agentId)
        case .title: SystemLine(message: m)
        case .card(let info): ChatCard(message: m, info: info, found: look.found == m.id)
        case .bubble: bubble(m, quote: quote, look: look)
        }
    }

    private func bubble(_ m: Message, quote: [QuoteItem]?, look: RowLook) -> some View {
        MessageBubble(message: m, agentId: agentId, avatar: look.avatar, isAdmin: look.isAdmin, quote: quote,
                      onReply: { replyTo = m },
                      onJump: { id in Task { await model.jump(app, to: id) } },
                      onPeerDraft: { send in Task { await model.peerDraft(app, messageId: m.id, send: send) } },
                      onMenu: { rowF, bubbleF in openBubbleMenu(m, quote: quote, row: rowF, bubble: bubbleF) },
                      hidden: look.lifted == m.id,
                      found: look.found == m.id,
                      peerIcon: m.peer?["pairId"]?.string.flatMap { look.icons[$0] },
                      onInspect: look.inspect ? { inspectId = inspectId == m.id ? nil : m.id } : nil,
                      inspected: look.inspect && look.inspected == m.id,
                      onSendNow: look.isAdmin && look.waiting == m.id ? { askSendNow() } : nil,
                      sendingNow: look.waiting == m.id && look.sendingNow)
            .equatable()
            .accessibilityAction(named: L.t("回覆", "Reply")) { replyTo = m }
            .accessibilityAction(named: L.t("複製", "Copy")) { UIPasteboard.general.string = m.text ?? "" }
    }

    /// It takes everything that waits, not this message alone, and may cut a reply off: said first.
    private func askSendNow() {
        // Asked about what waits on this server: another chosen before the answer, and nothing is sent.
        let asked = app.client
        editor.pageConfirm = ConfirmRequest(title: L.t("立即送出", "Send now"),
                                            text: L.t("會讓 Agent 現在就讀到所有等待中的訊息；正在寫的回覆可能會被切斷。", "The agent reads every waiting message now; a reply being written may be cut off."),
                                            action: L.t("立即送出", "Send now")) {
            guard asked === app.client else { return }
            // Read by itself while this was asked.
            guard model.waitingId != nil else { app.say(L.t("這則訊息已經讀到了，不用再送", "The agent has already read this message")); return }
            Task { await model.sendNow(app) }
        }
    }

    /// Held still on a bubble (bubbleGestures.js openMenu): the page dims, the bubble lifts
    /// and copy and reply float under it; a tap anywhere closes them.
    private func openBubbleMenu(_ m: Message, quote: [QuoteItem]?, row: CGRect, bubble: CGRect) {
        let copy = MessageBubble(message: m, agentId: agentId, avatar: model.agent?.avatar, isAdmin: isAdmin, quote: quote,
                                 onReply: {}, onPeerDraft: { _ in }, lifted: true, peerIcon: m.peer?["pairId"]?.string.flatMap { rowLook.icons[$0] })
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

    /// The typing bubble (conversationStatus.js awaitingReply / progressText, simplified):
    /// while a Claude agent is busy and no operation has it.
    private var raw: JSONValue? { model.detail?.raw }
    private var busyClaude: Bool { raw?["mode"]?.string == "claude" && raw?["phase"]?.string == "busy" }
    /// After a reply the turn takes a few seconds to close: 8 s of grace unless a tool runs.
    private var settling: Bool {
        guard raw?["phase"]?.string == "busy", let last = model.messages.last, last.role == "assistant",
              let t = ISO.date(last.at), Date().timeIntervalSince(t) <= 8 else { return false }
        return raw?["progress"]?["tool"]?.string == nil
    }
    /// The turn runs from the user's message until the agent's turn ends (awaitingReply).
    private var awaiting: Bool {
        guard raw?["phase"]?.string == "busy", raw?["compacting"]?.bool != true, !settling else { return false }
        guard let last = model.messages.last(where: { $0.role == "user" }) else { return false }
        return ["queued", "delivered", "completed"].contains(last.delivery ?? "")
    }
    private var typing: Bool { operationKind == nil && (awaiting || !progressText.isEmpty) }
    private var canInterrupt: Bool { busyClaude && raw?["catching"]?.bool != true && raw?["compacting"]?.bool != true && !settling }

    /// conversationStatus.js progressText + progressLine: what it runs, the tool count,
    /// the step's time and the turn's. Only while a Claude agent is at work.
    private var progressText: String {
        guard busyClaude, operationKind == nil, !settling else { return "" }
        let p = raw?["progress"] ?? .object([:])
        let zh = !L.english
        let tool = p["detail"]?.string.map { "subagent：" + $0 } ?? p["tool"]?.string.map { String($0.replacingOccurrences(of: "^mcp__", with: "", options: .regularExpression).components(separatedBy: "__").last ?? $0) } ?? ""
        var parts = [tool.isEmpty ? L.t("思考中", "Thinking") : tool]
        if let n = p["tools"]?.int, n > 0 { parts.append(zh ? "本輪第 \(n) 個工具" : "step \(n)") }
        let lastAt = model.messages.last?.at
        let thinking = [lastAt, p["turnSince"]?.string].compactMap { ISO.date($0) }.max()
        let stepStart = ISO.date(p["since"]?.string) ?? thinking
        let secs = stepStart.map { max(0, Int(Date().timeIntervalSince($0))) }
        if let secs { parts.append(Self.duration(secs)) }
        if let t = ISO.date(p["turnSince"]?.string) {
            let total = max(0, Int(Date().timeIntervalSince(t)))
            if total > (secs ?? -1) { parts.append(zh ? "本輪共 " + Self.duration(total) : "turn " + Self.duration(total)) }
        }
        return parts.joined(separator: " · ")
    }

    /// backgroundText: subagents and background commands that outlive the turn.
    private var backgroundText: String {
        guard let r = raw, r["mode"]?.string == "claude", r["connected"]?.bool == true, ["ready", "busy"].contains(r["phase"]?.string ?? ""), operationKind == nil else { return "" }
        let all = r["progress"]?["background"]?.array ?? []
        // A command gone with no notice is not working; one with no new output for a while is quiet.
        let jobs = all.filter { $0["health"]?.string != "gone" }
        let quietFrom = jobs.filter { $0["health"]?.string == "quiet" }.compactMap { ISO.date($0["quietSince"]?.string) }
        let gone = all.count - jobs.count
        let subs = jobs.filter { $0["kind"]?.string == "subagent" }, cmds = jobs.filter { $0["kind"]?.string != "subagent" }
        let zh = !L.english
        var parts: [String] = []
        if !subs.isEmpty {
            let task = subs.count == 1 ? (subs[0]["description"]?.string ?? "") : ""
            parts.append(zh ? "\(subs.count) 個 subagent 工作中" + (task.isEmpty ? "" : "（\(task)）") : "\(subs.count) subagent\(subs.count == 1 ? "" : "s") working" + (task.isEmpty ? "" : " (\(task))"))
        }
        if !cmds.isEmpty {
            let c = cmds.count == 1 ? (cmds[0]["description"]?.string ?? "") : ""
            parts.append(zh ? "\(cmds.count) 個背景指令執行中" + (c.isEmpty ? "" : "（\(c)）") : "\(cmds.count) background command\(cmds.count == 1 ? "" : "s") running" + (c.isEmpty ? "" : " (\(c))"))
        }
        var after: [String] = []
        if let q = quietFrom.max() {
            let n = quietFrom.count, d = Self.duration(max(0, Int(Date().timeIntervalSince(q))))
            after.append(zh ? (n > 1 ? "\(n) 個" : "") + "已 \(d)沒有新輸出，可能卡住" : (n > 1 ? "\(n) with no" : "No") + " new output for \(d), possibly stuck")
        }
        if gone > 0 { after.append(zh ? "\(gone) 個背景指令已結束，但沒有收到完成通知" : "\(gone) background command\(gone == 1 ? "" : "s") ended with no completion notice") }
        guard !parts.isEmpty || !after.isEmpty else { return "" }
        let line = (zh ? "背景：" : "Background: ") + (parts.isEmpty ? after : parts).joined(separator: zh ? "、" : ", ")
        guard !parts.isEmpty else { return line }
        let first = jobs.compactMap { ISO.date($0["since"]?.string) }.min()
        let timed = first.map { line + " · " + Self.duration(max(0, Int(Date().timeIntervalSince($0)))) } ?? line
        return after.isEmpty ? timed : timed + (zh ? "。" : ". ") + after.joined(separator: zh ? "；" : "; ")
    }

    static func duration(_ s: Int) -> String {
        let zh = !L.english
        if s < 60 { return zh ? "\(s) 秒" : "\(s)s" }
        let m = s / 60, r = s % 60
        return zh ? (r > 0 ? "\(m) 分 \(r) 秒" : "\(m) 分") : (r > 0 ? "\(m)m \(r)s" : "\(m)m")
    }

    /// What the operation card shows: one the app started, or one the server reports.
    private var operationKind: String? {
        if let op = model.operation {
            if model.agent?.pendingRotation == true || (model.operationGeneration.map { (model.agent?.generation ?? 0) > $0 } ?? false) { return "rotate" }
            return op == "restart" ? "start" : op
        }
        guard let a = model.agent else { return nil }
        if a.compacting == true { return "compact" }
        if a.pendingRotation == true || a.phase == "handing-off" { return "rotate" }
        if a.phase == "starting" || (a.phase == "ready" && a.connected == false) { return "start" }
        return nil
    }

    // MARK: quotes (MessageList.vue quotes)

    private func senderName(_ m: Message) -> String {
        if let p = m.peer { return p["title"]?.string ?? p["machine"]?.string ?? "" }
        if m.role == "relay" { return m.relay?["peerName"]?.string ?? "" }
        if m.role == "assistant" { return m.speaker?["label"]?.string ?? model.agent?.name ?? "Agent" }
        if let c = m.card { return c.name }
        return ""
    }

    func quoteOf(_ m: Message) -> QuoteItem {
        // Without the pictures it gives the agent's name, as it does for the others.
        let avatar: String? = app.agentAvatars && m.role == "assistant" ? (m.speaker?["avatar"]?.string ?? model.agent?.avatar ?? "") : nil
        var text = Self.firstWords(m.text ?? "")
        if text.isEmpty { text = m.files.compactMap(\.name).joined(separator: ", ") }
        return QuoteItem(id: m.id, who: avatar == nil ? senderName(m) : "", avatar: avatar, text: text)
    }

    /// Pages come while an end is near: one reached while a page is put in asks again after it.
    private func feed() {
        guard !ends.feeding else { return }
        ends.feeding = true
        Task {
            defer { ends.feeding = false }
            while landed, model.scrollTarget == nil {
                let was = [model.messages.first?.id, model.messages.last?.id]
                if ends.near == 1, model.hasOlder { await model.loadOlder(app) }
                else if ends.near == 2, model.hasNewer { await model.loadNewer(app) }
                else { return }
                guard was != [model.messages.first?.id, model.messages.last?.id] else { return }
                // What is read is put back in its place first.
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }

    /// The quote line shows words, not Markdown marks (MessageList.vue plainPreview).
    private static func firstWords(_ s: String) -> String {
        if let kept = words.object(forKey: s as NSString) { return kept as String }
        let t = plainText(s).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        words.setObject(t as NSString, forKey: s as NSString)
        return t
    }
    private static let words: NSCache<NSString, NSString> = { let c = NSCache<NSString, NSString>(); c.countLimit = 300; return c }()
    private static func plainText(_ s: String) -> String {
        var t = s
        for (p, r) in [("```[\\s\\S]*?```", " "), ("!\\[([^\\]]*)\\]\\([^)]*\\)", "$1"), ("\\[([^\\]]*)\\]\\([^)]*\\)", "$1"), ("(\\*\\*|__|~~|`)", ""), ("(?m)^\\s{0,3}(#{1,6}|>|[-*+]|\\d+\\.)\\s+", "")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return t
    }

    private var quoteMap: [String: [QuoteItem]] {
        let list = model.messages
        var at: [String: Int] = [:], covered: [String: [Message]] = [:], out: [String: [QuoteItem]] = [:]
        for (i, m) in list.enumerated() {
            at[m.id] = i
            if let a = m.answeredIn { covered[a, default: []].append(m) }
        }
        func isTitle(_ m: Message) -> Bool { m.role == "system" && m.kind.isLogin == false && m.card == nil }
        for (i, m) in list.enumerated() {
            if m.role == "user", let r = m.replyTo, m.card == nil {
                let q = at[r].map { quoteOf(list[$0]) } ?? QuoteItem(id: r, text: m.replyPreview ?? "")
                if !q.who.isEmpty || !q.text.isEmpty || q.avatar != nil { out[m.id] = [q] }
                continue
            }
            guard m.role == "assistant", let r = m.inReplyTo, m.card == nil else { continue }
            var answered: [Message] = []
            if let j = at[r] { answered.append(list[j]) }
            answered += covered[m.id] ?? []
            var seen = Set<String>()
            let items = answered.filter { $0.id != m.id && (at[$0.id] ?? .max) < i && seen.insert($0.id).inserted }.sorted { at[$0.id]! < at[$1.id]! }
            guard !items.isEmpty else { continue }
            var above = i - 1
            while above >= 0, isTitle(list[above]) || (list[above].role == "assistant" && list[above].inReplyTo == m.inReplyTo && list[above].agentId == m.agentId) { above -= 1 }
            if items.count == 1, above >= 0, list[above].id == items[0].id { continue }
            out[m.id] = items.map(quoteOf)
        }
        return out
    }

    // MARK: navbar

    private var header: some View {
        // The light before the name, with the pictures or without (.nav-presence).
        HStack(spacing: 7) {
            if let a = model.agent {
                Circle().fill(presenceColor(a)).frame(width: 9, height: 9).accessibilityLabel(a.presenceLabel)
            }
            Text(model.agent?.name ?? "Chat").font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
        }
    }

    private func presenceColor(_ a: Agent) -> Color {
        if a.activity { return DP.accentBlue }   // agent-chat.js presence: working, online or offline
        return a.connected == true ? DP.green : DP.grey
    }

    /// The phone's buttons (ConversationPage.vue phoneShown / phoneRest), of those the app has.
    private var navKeys: [String] {
        var built: Set<String> = ["checklist", "search", "files", "profile"]
        if canTerminal && terminalSwitch { built.insert("terminal") }
        if model.detail?.contextUsage != nil { built.insert("usage") }
        let order = prefs?.phoneNavOrder ?? ["terminal", "checklist", "usage", "search", "files", "profile"]
        // The terminal's button shows by its own switch (agentPreferences.js navShown).
        let hidden = Set(prefs?.navHidden ?? []).subtracting(["terminal"])
        return order.filter { built.contains($0) && !hidden.contains($0) }
    }
    /// An admin's Claude agent has its terminal (agent-chat.js showViewSwitch).
    private var canTerminal: Bool { isAdmin && model.agent?.mode == "claude"
    }
    private var shownKeys: [String] {
        let n = max(1, prefs?.phoneNavCount ?? 2)
        return navKeys.count <= n ? navKeys : Array(navKeys.prefix(n - 1))
    }

    /// The computer's row (ConversationPage.vue navPlace / navShown): every button the agent
    /// has, in the admin's order, no ⋯.
    private var desktopKeys: [String] {
        var built: Set<String> = ["checklist", "search", "files", "profile"]
        if canTerminal && terminalSwitch { built.insert("terminal") }
        if canTerminal && transcriptSwitch { built.insert("transcript") }
        if model.detail?.contextUsage != nil { built.insert("usage") }
        let hidden = Set(prefs?.navHidden ?? []).subtracting(["terminal", "transcript"])
        return navOrder.filter { built.contains($0) && !hidden.contains($0) }
    }

    @ViewBuilder private var navButtons: some View {
        if app.wide {
            ForEach(navReady ? desktopKeys : [], id: \.self) { k in
                Button { open(k) } label: {
                    Group { if k == "usage" { ContextRing(usage: model.detail?.contextUsage) } else { F7(icon(k)) } }.navFace()
                }
                .help(label(k))
                .accessibilityLabel(label(k))
                .accessibilityIdentifier("chat.nav." + k)
                .accessibilityAddTraits(side == k || (k == "terminal" && terminalOpen) ? .isSelected : [])
            }
        } else {
            phoneButtons
        }
    }

    @ViewBuilder private var phoneButtons: some View {
        ForEach(navReady ? shownKeys : [], id: \.self) { k in
            Button { open(k) } label: {
                Group { if k == "usage" { ContextRing(usage: model.detail?.contextUsage) } else { F7(icon(k)) } }.navFace()
            }.accessibilityLabel(label(k))
                .accessibilityIdentifier("chat.nav." + k)
        }
        GlassMenuButton(items: { moreItems }) { F7("ellipsis").navFace() }
            .accessibilityLabel(L.t("更多", "More"))
    }

    /// The ⋯ menu (ConversationPage.vue moreItems): the phone's other buttons.
    private var moreItems: [GlassMenuItem] {
        navKeys.filter { !shownKeys.contains($0) }.map { k in GlassMenuItem(icon: icon(k), label: label(k)) { open(k) } }
    }

    private func icon(_ k: String) -> String {
        switch k {
        case "checklist": return "checkmark_square"
        case "search": return "search"
        case "files": return "folder"
        case "usage": return "gauge"
        case "terminal": return terminalOpen ? "bubble_left_bubble_right" : "chevron_left_slash_chevron_right"
        case "transcript": return "ant"
        default: return "info"
        }
    }
    private func label(_ k: String) -> String {
        switch k {
        case "checklist": return L.t("待辦事項", "To-do list")
        case "search": return L.t("搜尋對話", "Search chat")
        case "files": return L.t("檔案清單", "File list")
        case "usage": return L.t("用量統計", "Usage stats")
        case "terminal": return terminalOpen ? (app.wide ? L.t("關閉 Claude 終端機", "Close the Claude terminal") : L.t("回到聊天室", "Back to chat")) : L.t("開啟 Claude 終端機", "Open terminal")
        case "transcript": return L.t("Transcript 檢視", "Transcript inspector")
        default: return "Agent Profile"
        }
    }
    /// A report handed over on another page goes into the box as a file, to be sent from here.
    private func takeHandOff() {
        guard app.handOff[agentId] != nil else { return }
        // Once the box is there to take it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let urls = app.handOff.removeValue(forKey: agentId) { dropped += urls }
        }
    }
    private func open(_ k: String) {
        if k == "terminal" {
            terminalOpen.toggle()
            if app.wide {
                if terminalOpen { side = nil }
                if cell != nil { return }
                var ids = Self.terminalsOpen().filter { $0 != agentId }
                if terminalOpen { ids.append(agentId) }
                UserDefaults.standard.set(Array(ids.suffix(200)), forKey: "cc-agent-terminal-open")
            }
            return
        }
        // A computer with the terminal closed: beside the chat, one at a time.
        if app.wide && !terminalSide {
            let next = side == k ? nil : k
            if side == "profile" { editor.askDiscard { side = next } } else { side = next }
            if next != "transcript" { inspectId = nil }
            return
        }
        switch k {
        case "checklist": showChecklist = true
        case "search": showSearch = true
        case "files": showFiles = true
        case "usage": showUsage = true
        case "transcript": break
        default: showProfile = true
        }
    }

    // MARK: cards that ask

    /// Permission requests sit above the messages, as on the web page.
    @ViewBuilder private var permissionCards: some View {
        ForEach(Array((model.agent?.permissions ?? []).enumerated()), id: \.offset) { _, p in
            PermissionCard(request: p) { allow in Task { await model.answerPermission(app, p, allow: allow) } }
        }
    }

    private var operationShield: some View {
        OperationShield(kind: operationKind, agent: model.agent, since: ISO.date(raw?["compactingSince"]?.string), startedAt: model.operationGeneration,
                        choice: answerable.map { AnyView(choiceCard($0)) }, showing: $shielded)
    }

    /// The terminal menu waiting for an answer, for an admin: it holds a start up until someone
    /// answers it, so the waking shield shows its card itself, above what it covers.
    private var answerable: TerminalPrompt? {
        guard isAdmin, let tp = model.agent?.terminalPrompt, tp.key?.isEmpty == false else { return nil }
        return tp
    }
    private func choiceCard(_ tp: TerminalPrompt) -> some View {
        let key = tp.key ?? ""
        return TerminalChoiceCard(prompt: tp, busy: model.choosing == key, choose: { idx in await model.chooseTerminal(app, key: key, index: idx) },
                                  openTerminal: canTerminal && terminalSwitch ? { terminalOpen = true } : nil)
            .id(key)  // another menu is another card: a press begun on the one before does not land on it
    }

    /// Watched only while it is the page showing: a chat left open in another tab marks nothing read.
    private func watch() {
        let on = shown && tabOnScreen
        guard on != model.onScreen || (on && app.currentView != agentId) else { return }
        model.onScreen = on
        if on { app.viewing(agentId) } else if app.currentView == agentId { app.viewing(nil) }
    }

    private func stopTurn() {
        guard canInterrupt, !interrupting else { return }
        interrupting = true
        Task { await model.interrupt(app); interrupting = false }
    }

    @ViewBuilder private var cards: some View {
        if let tp = answerable, shielded != "start" { choiceCard(tp).padding(.top, 28) }
    }
}

/// A found bubble glows for a moment around its own shape (blue-accent.css accent-message-found:
/// drop-shadow 2 and 6 in accent blue on .message-content, held to 40 % of 2.6 s, then gone).
/// Drawn behind the bubble, in its shape, so only the bubble's edge shows it.
struct FoundGlow<S: Shape>: View {
    var shape: S
    @State private var glow = 1.0
    var body: some View {
        ZStack {
            shape.fill(DP.accentBlue).blur(radius: 6)
            shape.fill(DP.accentBlue).blur(radius: 2)
        }
        .opacity(glow).allowsHitTesting(false)
        .onAppear { withAnimation(.easeOut(duration: 1.56).delay(1.04)) { glow = 0 } }
    }
}

struct Banner: View {
    let text: String
    let color: Color
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)) }.buttonStyle(.plain)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color.opacity(0.12)))
        .padding(.horizontal, 12)
    }
}

/// The operation over the chat (agent-operation-card + OperationSteps.vue): what is being done
/// now, a bar, how far along. When a wake ends connected its steps tick before it goes.
struct OperationShield: View {
    let kind: String?
    let agent: Agent?
    var since: Date?
    /// The generation the chat's own operation began at.
    var startedAt: Int?
    /// The terminal menu's card: usable while the agent starts, the rest stays covered.
    var choice: AnyView?
    /// What is shown now, the end of a wake included.
    var showing: Binding<String?> = .constant(nil)
    /// After a wake: 1 the first step ticked, 2 both (useWakeDone).
    @State private var wake = 0
    @State private var ticked = false
    @State private var timer: Task<Void, Never>?

    private var shown: String? { kind ?? (wake > 0 ? "start" : nil) }

    var body: some View {
        ZStack {
            if let k = shown {
                Color.black.opacity(0.25).ignoresSafeArea()
                if k == "start", let choice {
                    GeometryReader { g in
                        ScrollView {
                            VStack(spacing: 20) {
                                progress(k)
                                choice.background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DP.panel).padding(.horizontal, 16))
                                    .frame(maxWidth: 560)
                            }
                            .padding(.vertical, 16)
                            .frame(maxWidth: .infinity, minHeight: g.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                } else { progress(k) }
            }
        }
        .onChange(of: shown, initial: true) { _, k in showing.wrappedValue = k }
        .onChange(of: agent?.id) { _, _ in timer?.cancel(); wake = 0; ticked = false }
        .onChange(of: agent?.phase) { _, p in if kind == "start", p == "ready" { ticked = true } }
        .onChange(of: kind) { was, now in
            if ["start", "restart"].contains(now ?? "") {
                timer?.cancel(); wake = 0; ticked = agent?.phase == "ready"
                return
            }
            guard ["start", "restart"].contains(was ?? ""), now == nil, agent?.connected == true, ["ready", "busy"].contains(agent?.phase ?? "") else { return }
            let shown = ticked
            ticked = false
            timer?.cancel()
            timer = Task {
                if !shown { wake = 1; try? await Task.sleep(for: .milliseconds(450)); if Task.isCancelled { return } }
                wake = 2
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { wake = 0 }
            }
        }
    }

    /// Compacting says how long it has run, every second.
    private func progress(_ k: String) -> some View { TimelineView(.periodic(from: .now, by: 1)) { _ in card(k) } }

    private func card(_ k: String) -> some View {
        VStack(spacing: 12) {
            if k == "compact", let p = agent?.compactPercent {
                VStack(spacing: 6) {
                    ProgressView(value: p, total: 100).tint(DP.accentBlue).frame(width: 180)
                    Text("\(Int(p))%").font(.system(size: 13).monospacedDigit()).foregroundStyle(DP.text2)
                }
            } else {
                ProgressView().controlSize(.large)
            }
            Text(title(k)).font(.system(size: 17, weight: .semibold)).foregroundStyle(DP.text)
            if k == "compact" {
                if let since { Text(L.t("已進行", "Running for") + " " + ConversationView.duration(max(0, Int(Date().timeIntervalSince(since))))).font(.system(size: 15)).foregroundStyle(DP.text2) }
            } else { steps(k) }
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(width: 270)
        .nativeGlass(RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: DP.panel)
        .accessibilityElement(children: .combine)
    }

    private func steps(_ k: String) -> some View {
        let names: [String], done: Int, active: Bool
        if k == "rotate" {
            names = [L.t("正在整理並保存交接資料", "Saving the handoff"), L.t("正在啟動新的 session", "Starting the new session"), L.t("正在載入交接內容並確認連線", "Loading the handoff and connecting")]
            let started = startedAt.map { (agent?.generation ?? 0) > $0 } ?? (agent?.phase == "starting")
            done = started ? 2 : 0; active = true
        } else {
            names = [L.t("正在啟動 Claude", "Starting Claude"), L.t("正在確認連線", "Confirming the connection")]
            done = wake > 0 ? wake : agent?.phase == "ready" ? 1 : 0
            active = done < names.count
        }
        let n = names.count
        return VStack(spacing: 10) {
            Text(done < n ? names[done] : L.t("已連線", "Connected")).font(.system(size: 15)).foregroundStyle(DP.text2).multilineTextAlignment(.center)
            Capsule().fill(DP.text2.opacity(0.18)).frame(width: 180, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(DP.accentBlue).frame(width: 180 * min(1, (Double(done) + (active ? 0.5 : 0)) / Double(n)), height: 4) }
                .animation(.easeInOut(duration: 0.4), value: done)
            Text("\(min(done + 1, n)) / \(n)").font(.system(size: 13).monospacedDigit()).foregroundStyle(DP.text2)
        }
    }

    private func title(_ k: String) -> String {
        switch k {
        case "compact": return L.t("正在整理對話記憶", "Compacting conversation")
        case "rotate": return L.t("正在接續新 session", "Continuing in the new session")
        default: return L.t("Agent 喚醒中", "Waking agent")
        }
    }
}

/// Search in this chat (the phone's popup): every word must match; a tap jumps there.
struct ChatSearchSheet: View {
    @Environment(AppState.self) private var app
    /// Beside the chat on a computer: it stays when a result is chosen.
    @Environment(\.closePanel) private var closePanel
    private var dismiss = PanelDismiss()
    let agentId: String
    /// A group room searches its own words (POST /groups/:id/search).
    var groupId: String? = nil
    var jump: (String) -> Void
    @State private var q = ""
    @State private var found = MessageSearch()
    @FocusState private var focused: Bool
    /// Each chat's search words stay while the app runs (agent-chat.js searchTexts).
    @MainActor private static var kept: [String: String] = [:]
    private var keepKey: String { groupId.map { "g:" + $0 } ?? agentId }

    var body: some View {
        PanelStack {
            List {
                // An inset list's one input, as the PWA's popup has it: no glass, no icon, 35 below
                // the bar (measured beside the home-screen PWA).
                TextField(groupId == nil ? L.t("搜尋聊天記錄", "Search the chat") : L.t("搜尋群組對話", "Search the group"), text: $q).focused($focused)
                    .textInputAutocapitalization(.never)  // the keyboard keeps its suggestions, as Safari's
                    .padding(.horizontal, 16).frame(height: 44)
                    .background(Capsule().fill(DP.card))
                    .plainRow(top: 33, bottom: 10)
                MessageHits(search: found, query: q, when: { ISO.bubble($0) }) { h in
                    if closePanel == nil { dismiss() }
                    if let id = h.messageId { jump(id) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(DP.page.ignoresSafeArea())
            .sheetBar(groupId == nil ? L.t("搜尋對話", "Search chat") : L.t("搜尋這個群組", "Search this group")) {
                Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close"))
            }
            .onChange(of: q) { _, v in search(v) }
            .onAppear { focused = true; if q.isEmpty, let k = Self.kept[keepKey], !k.isEmpty { q = k } }
        }
        .tint(DP.accent)
    }

    private func search(_ v: String) {
        Self.kept[keepKey] = v
        let client = app.client, group = groupId, agent = agentId
        found.run(v) { q in
            if let group { return try await client.call("POST", "groups/\(group)/search", json: ["q": q], as: SearchReply.self) }
            return try await client.call("POST", "conversations/search", json: ["q": q, "conversationId": agent], as: SearchReply.self)
        }
    }
}

/// Esc, not under an open sheet. A view of its own: it alone is drawn again when a sheet opens
/// (read in the chat's body, the whole chat was, inside the sheet's animation).
private struct EscapeKey: View {
    var cell: Int?
    let run: () -> Void
    @State private var stack = PushSheetStack.shared
    var body: some View {
        if stack.open == 0, cell == nil || SplitView.Store.shared.active == cell {
            Button("") { if !Typing.composing, cell == nil || !Typing.on { run() } }.keyboardShortcut(.escape, modifiers: [])
        }
    }
}

/// Where the keyboard is: a box of text (it has its own Esc), a word still being composed in it.
@MainActor enum Typing {
    private static weak var found: UIResponder?
    private static var first: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.ccaReportFirst), to: nil, from: nil, for: nil)
        return found
    }
    static var on: Bool { first is UITextInput }
    static var composing: Bool { (first as? UITextInput)?.markedTextRange != nil }
    fileprivate static func report(_ r: UIResponder) { found = r }
}
extension UIResponder {
    @objc fileprivate func ccaReportFirst() { Typing.report(self) }
}

@MainActor final class BoxPlace { var top: CGFloat?; var bar: CGFloat = 0 }
