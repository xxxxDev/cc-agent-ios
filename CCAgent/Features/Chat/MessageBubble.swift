import SwiftUI
import QuickLook

/// What a reply line shows (ReplyQuote.vue): a tiny avatar or a name, and the first words.
struct QuoteItem: Hashable {
    let id: String
    var who: String = ""
    var avatar: String?
    var text: String
}

/// How one message is drawn (MessageList.vue): a card, a centred title, or a bubble.
enum MessageKind {
    case login, title, card(ChatCardInfo), bubble
    var isLogin: Bool { if case .login = self { return true }; return false }
}

/// The sign-in card (MessageList.vue, ClaudeLoginCard.vue).
struct SignInCard: View {
    let message: Message
    var conversationId: String
    var body: some View { LoginNoticeCard(message: message, conversationId: conversationId) }
}

struct ChatCardInfo {
    let icon: String
    let name: String
    var warn = false
    var quiet = false
    var outbound = false
}

extension Message {
    /// MessageList.vue cardOf.
    var card: ChatCardInfo? {
        if role == "user", let s = schedule { return ChatCardInfo(icon: "alarm", name: L.t("排程：", "Schedule: ") + (s["name"]?.string ?? "")) }
        if role == "user", limitResume == true { return ChatCardInfo(icon: "arrow_clockwise", name: L.t("自動喚醒", "Woken automatically"), warn: true) }
        if role == "user", loginNotice == true { return ChatCardInfo(icon: "checkmark_circle", name: L.t("已通知 Agent", "Agent told")) }
        if role == "user", wrapUp == true { return ChatCardInfo(icon: "checkmark_seal", name: L.t("收尾檢查", "Wrap-up check")) }
        // The reminder that sent messages are still unanswered: a card, not the owner's bubble.
        if role == "user", relayWait != nil { return ChatCardInfo(icon: "bell", name: L.t("自動提醒", "Reminder"), quiet: true) }
        if role == "system", notice == "limit" {
            // A passing API error is said as such, not as a usage limit.
            if let e = apiError, !e.isEmpty { return ChatCardInfo(icon: "exclamationmark_triangle", name: L.t("伺服器暫時出錯", "Server error"), warn: true) }
            return ChatCardInfo(icon: "hourglass", name: L.t("額度用完", "Usage limit reached"), warn: true)
        }
        if role == "system", notice == "blocked" {
            let r = reports?.array ?? []
            let quiet = !r.isEmpty && r.allSatisfy { $0["status"]?.string == "resolved" }
            return ChatCardInfo(icon: "hand_raised", name: L.t("已擋下", "Blocked"), warn: !quiet, quiet: quiet)
        }
        if role == "system", notice == "describe" { return ChatCardInfo(icon: "person_crop_circle", name: L.t("Agent 更新了自己的描述", "The agent updated its description")) }
        if role == "system", notice == "compact" {
            let c = compact
            func k(_ v: Double) -> String { v >= 1000 ? "\(Int((v / 1000).rounded()))K" : "\(Int(v))" }
            var parts = [L.t("整理了對話記憶", "Conversation compacted")]
            if let a = c?["preTokens"]?.double, let b = c?["postTokens"]?.double { parts.append(k(a) + " → " + k(b) + " tokens") }
            if let ms = c?["durationMs"]?.double { parts.append("\(Int((ms / 1000).rounded())) " + L.t("秒", "s")) }
            if c?["trigger"]?.string == "manual" { parts.append(L.t("手動", "manual")) }
            return ChatCardInfo(icon: "archivebox", name: parts.joined(separator: " · "))
        }
        return nil
    }

    var kind: MessageKind {
        if notice == "login" { return .login }
        if let c = card { return .card(c) }
        if role == "system" { return .title }
        return .bubble
    }

    /// The owner's own words sit on the right (isSent).
    var isSent: Bool { role == "user" && peer == nil }
}

// MARK: bubble

/// One bubble (f7-message, iOS theme, chatPage.css): the agent's on the left with its
/// picture at the foot and a tail, the owner's black on the right; the time under it.
struct MessageBubble: View {
    @Environment(AppState.self) private var app
    let message: Message
    let agentId: String
    let avatar: String?
    let isAdmin: Bool
    var quote: [QuoteItem]? = nil
    var onReply: () -> Void
    var onJump: (String) -> Void = { _ in }
    var onPeerDraft: (Bool) -> Void
    /// A long press: the row's and the bubble's frames on screen (bubbleGestures.js).
    var onMenu: ((CGRect, CGRect) -> Void)? = nil
    /// Hidden while its lifted copy shows over the dimmed page.
    var hidden = false
    /// The lifted copy itself: no gestures.
    var lifted = false
    /// Jumped to: a folded one is open while it is found (MessageList.vue folded).
    var found = false
    /// The logo of the paired machine it came from.
    var peerIcon: String? = nil
    /// The transcript inspector is open: a click on the bubble chooses its turn (onInspect),
    /// the chosen one framed in blue with its copy and reply by the time.
    var onInspect: (() -> Void)? = nil
    var inspected = false
    /// Not read yet by a busy agent, the newest such: 立即送出 stands by its time.
    var onSendNow: (() -> Void)? = nil
    var sendingNow = false
    /// What its words depend on besides: 今天 or 昨天 by the time, and the language.
    var day = MessageBubble.today
    nonisolated static var today: String { "\(L.english) \(Calendar.current.startOfDay(for: .now).timeIntervalSince1970)" }
    @State private var hovering = false
    @State private var openRelay = false
    /// Where it is on the screen, for the long press alone: kept aside, so that moving (a scroll, a
    /// sheet's scaling, rows settling) draws nothing again.
    @State private var rowAt = FrameProbe()
    @State private var bubbleAt = FrameProbe()
    /// Its own width, the sheet's scaling left out.
    @State private var rowWidth: CGFloat = 0
    @State private var pull: CGFloat = 0
    @State private var armed = false

    private var sent: Bool { message.isSent }
    /// The picture before a received bubble: an agent's, or another machine's agent's. Without one
    /// (Admin, Appearance, Agent pictures off, or a message that has none) the bubble starts at the
    /// list's edge.
    private var pictured: Bool { app.agentAvatars && (message.role == "assistant" || (message.peer != nil && peerIcon != nil)) }
    private var lead: CGFloat { pictured ? 36 : 7 }
    private var foldable: Bool { message.role == "relay" || message.speaker?["to"] != nil }

    var body: some View {
        VStack(alignment: sent ? .trailing : .leading, spacing: 4) {
            if let n = message.speaker?["label"]?.string, !sent {
                // A group's speaker (.message-name): 46 from bubble to bubble with it, as the PWA's
                // (measured beside the home-screen PWA).
                Text(n).font(.system(size: 12)).foregroundStyle(DP.text2).padding(.leading, lead + 14)
                    .padding(.top, -2.7).padding(.bottom, -3)
            }
            HStack(alignment: .bottom, spacing: 7) {
                // A sent message is at most 70 % of the row wide (Framework7 .message max-width).
                if sent { Spacer(minLength: max(40, rowWidth * 0.3 - 39)) }
                else {
                    if !pictured { Color.clear.frame(width: 0, height: 1) }
                    else if message.role == "assistant" {
                        AvatarView(path: message.speaker?["avatar"]?.string ?? avatar, size: 29, look: .bare(29 * 0.38)).offset(y: 4)
                    } else { AvatarView(path: peerIcon, size: 29, look: .bare(29 * 0.38)).offset(y: 4) }
                }
                VStack(alignment: sent ? .trailing : .leading, spacing: 4) {
                    header
                    if hasText {
                        FitContent { bubbleBody }
                            .background {
                                // A relay or agent-to-agent bubble: grey, dashed, no tail.
                                if foldable && !sent {
                                    RoundedRectangle(cornerRadius: 18).fill(Color.gray.opacity(0.12))
                                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.gray.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                                        // Without a tail it keeps the tail's 6, and its border.
                                        .padding(.leading, -6).padding(.vertical, -1)
                                } else {
                                    BubbleShape(sent: sent).fill(sent ? DP.userBubble : DP.agentBubble)
                                }
                            }
                            // Jumped to: the bubble itself glows, behind its fill (blue-accent.css).
                            .background { if found { FoundGlow(shape: BubbleShape(sent: sent)) } }
                            .overlay { if inspected { RoundedRectangle(cornerRadius: 18).stroke(DP.accentBlue, lineWidth: 2).allowsHitTesting(false) } }
                            .contentShape(BubbleShape(sent: sent))
                            .onTapGesture { if foldable { withAnimation(.snappy) { openRelay.toggle() } } }
                            .highPriorityGesture(TapGesture().onEnded { onInspect?() }, including: onInspect == nil ? .subviews : .all)
                            .background { if !lifted { FrameProbeView(probe: bubbleAt) } }
                            .gesture(LongPressAt { _ in if !lifted, let onMenu { onMenu(rowAt.frame, bubbleAt.frame) } })
                    }
                }
                .opacity(message.imported == true ? 0.82 : 1)
                // At most 90 % of the list's width with the picture (MessageList.vue message-received).
                if !sent { Spacer(minLength: max(16, (rowWidth - 32) * 0.1 - 8)) }
            }
            // The time 2 higher, as the PWA's; the rows' spacing unchanged.
            footer.padding(sent ? .trailing : .leading, sent ? 14 : lead + 13).offset(y: -2)
        }
        // A sent bubble's body ends 6 before the list's edge, its tail in between.
        .padding(.leading, 16).padding(.trailing, sent ? 22 : 16)
        .frame(maxWidth: .infinity, alignment: sent ? .trailing : .leading)
        .contentShape(Rectangle())
        .onHover { h in if !lifted { hovering = h } }
        .offset(x: -shownPull)
        .overlay(alignment: .trailing) { if pull > 0 { swipeIcon } }
        .background { if !lifted { FrameProbeView(probe: rowAt) } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .opacity(hidden ? 0 : 1)
        // Drawn left to reply (bubbleGestures.js): past 56 pt the icon lights and letting go replies.
        .gesture(SidewaysPan(changed: { x in
            guard !lifted else { return }
            pull = max(0, -x)
            let now = pull >= 56
            if now && !armed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            armed = now
        }, ended: { _, _ in
            let go = armed
            withAnimation(.easeOut(duration: 0.2)) { pull = 0; armed = false }
            if go { onReply() }
        }))
    }

    private var shownPull: CGFloat { min(96, pull <= 56 ? pull : 56 + (pull - 56) * 0.35) }

    private var swipeIcon: some View {
        let p = min(1, shownPull / 56)
        return F7("arrowshape_turn_up_left", size: 18)
            .foregroundStyle(armed ? .white : DP.text)
            .frame(width: 36, height: 36)
            .background(Circle().fill(armed ? Color(hex: 0x0A84FF) : Color(white: 0.5).opacity(0.28)))
            .scaleEffect(0.6 + 0.4 * p).opacity(p)
            .padding(.trailing, 8)
            .accessibilityHidden(true)
    }

    private var hasText: Bool { !(message.text ?? "").isEmpty }

    @ViewBuilder private var header: some View {
        if message.role == "relay" {
            let out = message.relay?["direction"]?.string == "out"
            HStack(spacing: 4) {
                Image(systemName: out ? "arrow.up.right" : "arrow.down.left")
                Text(out ? L.t("已傳給 ", "Sent to ") : L.t("來自 ", "From "))
                if let id = message.relay?["peerId"]?.string {
                    // The other agent's name opens its chat (relay-peer).
                    Button(message.relay?["peerName"]?.string ?? "") { app.openChat = id }
                        .buttonStyle(.plain).foregroundStyle(DP.quoteName)
                        .accessibilityIdentifier("relay.peer")
                } else { Text(message.relay?["peerName"]?.string ?? "") }
            }
            .font(.system(size: 12)).foregroundStyle(DP.text2)
        }
        if !message.files.isEmpty {
            AttachmentGrid(files: message.files, agentId: message.files.first?.conversationId ?? agentId, sent: sent)
                // Its pictures and files glow with the bubble (.message-content holds them both).
                .background { if found { FoundGlow(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) } }
                // The header's own inset, and the room under its files (measured).
                .padding(sent ? .trailing : .leading, 14).padding(.bottom, 7)
        }
        if let quote, !quote.isEmpty { ReplyQuoteLine(items: quote, sent: sent, onJump: onJump) }
    }

    @ViewBuilder private var bubbleBody: some View {
        let t = message.text ?? ""
        Group {
            if foldable && !openRelay && !found {
                HStack(spacing: 6) {
                    Text(CardText.preview(t)).lineLimit(1).opacity(0.75)
                    F7("chevron_down", size: 12).opacity(0.6)
                }
                .font(.system(size: 17)).padding(.vertical, 2.6)
            } else {
                // A person's words keep their emphasis marks (renderTypedMarkdown); an agent's do not.
                ChatMarkdown(text: message.role == "assistant" && message.mentionsOwner != true ? MentionTags.dropOwnerTag(t) : t, message: message, sent: sent, typed: message.role != "assistant")
            }
        }
        .foregroundStyle(sent ? DP.userBubbleText : DP.text)
        // 14 px padding around 25.5 px lines (17 px at line-height 1.5).
        .padding(.vertical, 14).padding(.horizontal, 20)
        .frame(minHeight: 32)
    }

    @ViewBuilder private var menu: some View {
        if let t = message.text, !t.isEmpty {
            Button { UIPasteboard.general.string = t } label: { Label(L.t("複製", "Copy"), systemImage: "doc.on.doc") }
        }
        Button(action: onReply) { Label(L.t("回覆", "Reply"), systemImage: "arrowshape.turn.up.left") }
    }

    /// With a pointer over the bubble, copy (the text as written, Markdown and all) and reply
    /// beside its time (MessageList.vue bubble-copy, bubble-reply; hover only).
    @ViewBuilder private var hoverButtons: some View {
        HStack(spacing: 0) {
            if let t = message.text, !t.isEmpty {
                Button { UIPasteboard.general.string = t } label: { F7("doc_on_doc", size: 15).frame(width: 24, height: 20).pointerTint(DP.text2.opacity(0.14), corner: 6) }
                    .buttonStyle(.plain).help(L.t("複製這則訊息", "Copy this message")).accessibilityLabel(L.t("複製這則訊息", "Copy this message"))
            }
            Button(action: onReply) { F7("arrowshape_turn_up_left", size: 15).frame(width: 24, height: 20).pointerTint(DP.text2.opacity(0.14), corner: 6) }
                .buttonStyle(.plain).help(L.t("回覆", "Reply")).accessibilityLabel(L.t("回覆", "Reply"))
        }
        .opacity(0.85)
    }

    /// The bubble's footer (MessageList.vue #footer): the time and where it came from.
    @ViewBuilder private var footer: some View {
        VStack(alignment: sent ? .trailing : .leading, spacing: 6) {
            HStack(spacing: 0) {
                if sent && (hovering || inspected) { hoverButtons.padding(.trailing, 4) }
                Text(footerText)
                if let onSendNow {
                    Text(" · ")
                    Button(action: onSendNow) {
                        Text(L.t("立即送出", "Send now")).fontWeight(.semibold).foregroundStyle(DP.accentBlue).opacity(sendingNow ? 0.45 : 1)
                            .contentShape(Rectangle().inset(by: -12))
                    }
                    .buttonStyle(.plain).disabled(sendingNow).accessibilityIdentifier("chat.sendNow")
                }
                if message.failed == true { Image(systemName: "exclamationmark.circle").foregroundStyle(DP.red).padding(.leading, 4) }
                if !sent && (hovering || inspected) { hoverButtons.padding(.leading, 4) }
            }
            .font(.system(size: 11)).foregroundStyle(DP.text2)
            if isAdmin, message.peerOut?["status"]?.string == "draft" {
                HStack(spacing: 6) {
                    Button(L.t("送出", "Send")) { onPeerDraft(true) }.buttonStyle(TonalButton(color: DP.accentBlue))
                    Button(L.t("不送", "Don't send")) { onPeerDraft(false) }.buttonStyle(TonalButton())
                }
            }
        }
    }

    private var footerText: String {
        var s = ISO.bubble(message.at)
        if message.imported == true { s += " · " + L.t("來自 session", "from the session") }
        if message.via == "terminal" { s += " · " + L.t("來自終端機", "from the terminal") }
        if let n = message.schedule?["name"]?.string { s += " · " + L.t("排程：", "Schedule: ") + n }
        if let n = message.group?["name"]?.string { s += " · " + L.t("群組：", "Group: ") + n }
        if let m = message.peer?["machine"]?.string { s += " · " + L.t("來自 ", "From ") + m + " · " + (message.peer?["title"]?.string ?? "") }
        else if let f = message.footnote, !f.isEmpty { s += " · " + f }
        if !relayState.isEmpty { s += " · " + relayState }
        if let p = message.peerOut { s += " · " + peerOutLine(p) }
        return s
    }

    /// MessageList.vue peerOutLine: 已傳給／回覆給 machine · agent · its state (and why).
    private func peerOutLine(_ p: JSONValue) -> String {
        let state = CardText.peerOutStatus(p["status"]?.string)
        let reason = p["reason"]?.string ?? ""
        return (p["kind"]?.string == "reply" ? L.t("回覆給", "Reply to") : L.t("已傳給", "Sent to")) + " " + (p["machine"]?.string ?? "") + " · "
            + (p["toTitle"]?.string ?? p["toAgent"]?.string ?? "") + " · " + (reason.isEmpty ? state : state + L.t("：", ": ") + reason)
    }
    /// Whether a message between agents waits for an answer (relayState).
    private var relayState: String {
        guard message.role == "relay", let r = message.relay else { return "" }
        let out = r["direction"]?.string == "out"
        if r["answers"]?.bool == true && r["expect"]?.bool != true { return "" }
        if r["expect"]?.bool == false { return out ? L.t("不用回覆", "no reply needed") : "" }
        guard r["expect"]?.bool == true else { return "" }
        if let at = r["repliedAt"]?.string { return L.t("已回覆", "answered") + " " + ISO.bubble(at) }
        return out ? L.t("等待回覆", "waiting for a reply") : L.t("對方在等你回覆", "a reply is expected")
    }
}

/// The iOS bubble with its tail at the bottom corner (framework7 messages-ios).
struct BubbleShape: Shape {
    var sent: Bool
    var radius: CGFloat = 16
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(radius, rect.height / 2)
        let w = rect.width, h = rect.height
        // Drawn for the left (received) side, then mirrored for a sent bubble.
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addArc(center: CGPoint(x: w - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addArc(center: CGPoint(x: w - r, y: h - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r, y: h))
        // The tail: out past the left edge and back up into it.
        p.addCurve(to: CGPoint(x: 4, y: h - 1), control1: CGPoint(x: 11, y: h), control2: CGPoint(x: 7, y: h - 2))
        p.addCurve(to: CGPoint(x: -5, y: h), control1: CGPoint(x: 1, y: h + 0.5), control2: CGPoint(x: -2, y: h + 0.5))
        p.addCurve(to: CGPoint(x: 0, y: h - 9), control1: CGPoint(x: -1, y: h - 2), control2: CGPoint(x: 0, y: h - 5))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        if sent { p = p.applying(CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -w, y: 0)) }
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// Who said it, then the words, in one line: the words give way before the name does, and a very
/// long name takes at most three quarters (ReplyQuote.vue). No name, no gap.
struct NameFirst: Layout {
    var gap: CGFloat = 6
    static func widths(name: CGFloat, words: CGFloat, gap: CGFloat, room: CGFloat?) -> (name: CGFloat, words: CGFloat) {
        guard let room, name + gap + words > room else { return (name, words) }
        let n = min(name, room * 0.75)
        return (n, min(words, max(0, room - n - gap)))
    }
    private func measure(_ room: CGFloat?, _ v: Subviews) -> (n: CGSize, w: CGSize, gap: CGFloat) {
        let n = v[0].sizeThatFits(.unspecified), w = v[1].sizeThatFits(.unspecified), g = n.width > 0 ? gap : 0
        let s = Self.widths(name: n.width, words: w.width, gap: g, room: room)
        return (CGSize(width: s.name, height: n.height), CGSize(width: s.words, height: w.height), g)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let m = measure(proposal.width, subviews)
        return CGSize(width: m.n.width + m.gap + m.w.width, height: max(m.n.height, m.w.height))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The width here is the one answered above, already shared out: the words end the line, and the
        // name has what is before them. Sharing it out again took the three quarters twice.
        let m = measure(b.width, subviews), full = subviews[0].sizeThatFits(.unspecified).width
        let name = min(full, max(0, b.width - m.gap - m.w.width))
        subviews[0].place(at: CGPoint(x: b.minX, y: b.midY), anchor: .leading, proposal: ProposedViewSize(width: name, height: m.n.height))
        subviews[1].place(at: CGPoint(x: b.minX + name + m.gap, y: b.midY), anchor: .leading, proposal: ProposedViewSize(m.w))
    }
}

/// The line over a reply (ReplyQuote.vue): hook, small picture or name, first words.
struct ReplyQuoteLine: View {
    @Environment(AppState.self) private var app
    let items: [QuoteItem]
    let sent: Bool
    var onJump: (String) -> Void
    @State private var expanded = false
    /// The line under the pointer.
    @State private var over: Int?

    var body: some View {
        VStack(alignment: sent ? .trailing : .leading, spacing: 2) {
            ForEach(Array(items.prefix(expanded ? items.count : 1).enumerated()), id: \.offset) { i, q in
                Button { onJump(q.id) } label: {
                    HStack(spacing: 6) {
                        if !sent { Hook(sent: false) }
                        if let a = q.avatar { AvatarView(path: a, size: 16, look: .cover(16 * 0.38)) }
                        // As wide as it may be once cut short, as a browser's.
                        NameFirst {
                            Text(q.who).fontWeight(.semibold).foregroundStyle(DP.quoteName).lineLimit(1)
                            Text(q.text).lineLimit(1).foregroundStyle(over == i ? DP.text : DP.text2)
                        }
                        if i == 0 && !expanded && items.count > 1 {
                            Button("+\(items.count - 1)") { expanded = true }
                                .font(.system(size: 11)).padding(.horizontal, 7).frame(height: 18)
                                .background(Capsule().fill(Color.gray.opacity(0.2))).buttonStyle(.plain)
                        }
                        if sent { Hook(sent: true) }
                    }
                    .font(.system(size: 12.5)).foregroundStyle(DP.text2)
                }
                .buttonStyle(.plain)
                .onHover { h in if h { over = i } else if over == i { over = nil } }
            }
        }
        .padding(.bottom, 2)
        // Its hook stands over where the words start, the bubble's 20 in.
        .padding(sent ? .trailing : .leading, 20)
    }

    /// The bent line from the quote to the bubble's edge.
    struct Hook: View {
        let sent: Bool
        var body: some View {
            Path { p in
                p.move(to: CGPoint(x: 1, y: 10))
                p.addLine(to: CGPoint(x: 1, y: 8))
                p.addQuadCurve(to: CGPoint(x: 9, y: 1), control: CGPoint(x: 1, y: 1))
                p.addLine(to: CGPoint(x: 18, y: 1))
            }
            .stroke(DP.text3, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 18, height: 10)
            .scaleEffect(x: sent ? -1 : 1)
            .alignmentGuide(VerticalAlignment.center) { d in d[.top] + 2 }
        }
    }
}

/// Drawn again only when something it shows is another: a chat is read every second or so, and
/// all its bubbles are there at once.
extension MessageBubble: @MainActor Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.message == b.message && a.quote == b.quote && a.agentId == b.agentId && a.avatar == b.avatar && a.isAdmin == b.isAdmin
            && a.hidden == b.hidden && a.lifted == b.lifted && a.found == b.found && a.peerIcon == b.peerIcon && a.day == b.day
            && a.inspected == b.inspected && (a.onInspect == nil) == (b.onInspect == nil)
            && (a.onSendNow == nil) == (b.onSendNow == nil) && a.sendingNow == b.sendingNow
    }
}

// MARK: cards and titles

/// A card in the chat (schedule-card): a coloured frame, its name and time, the
/// first words folded; a tap opens the whole text.
struct ChatCard: View {
    let message: Message
    let info: ChatCardInfo
    /// Jumped to: a 2 point accent blue ring around the card while it is found (blue-accent.css).
    var found = false
    @State private var open = false
    @Environment(\.openReport) private var openReport
    private var blocked: Bool { message.notice == "blocked" }
    /// What was refused, and how each stands now (blockedLine, blockedState).
    private var blockedLine: String {
        (message.reports?.array ?? []).map { x in
            [x["tool"]?.string, x["line"]?.string, x["exact"]?.bool == false ? "(" + L.t("依文字判斷", "matched by wording") + ")" : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var blockedState: String {
        let all = (message.reports?.array ?? []).map(ReportPopup.state).filter { !$0.isEmpty }
        return all.enumerated().filter { i, x in all.firstIndex(of: x) == i }.map(\.element).joined(separator: " · ")
    }

    private var tint: Color { info.warn ? DP.orange : info.quiet ? DP.grey : info.outbound ? DP.blue : DP.accentBlue }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                F7(info.icon, size: 15)
                (Text(info.name) + Text(blocked && !blockedLine.isEmpty ? " · " : "").fontWeight(.regular)
                 + Text(blocked ? blockedLine : "").fontWeight(.regular).foregroundColor(DP.text2))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if blocked, !blockedState.isEmpty { Text(blockedState).foregroundStyle(DP.text).fixedSize() }
                Text(ISO.bubble(message.at)).fontWeight(.regular).foregroundStyle(DP.text2)
                F7(blocked ? "chevron_right" : "chevron_down", size: 12)
                    .opacity(0.7).rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
            .frame(minHeight: 18)  // the card's 13px lines are 18 high in the PWA (measured)
            if let r = CardText.result(message) {
                VStack(alignment: .leading, spacing: 2) {
                    if !r.title.isEmpty { Text(r.title).font(.system(size: 14, weight: .semibold)) }
                    if !r.summary.isEmpty { Text(r.summary).font(.system(size: 13)).foregroundStyle(DP.text2) }
                }
                .foregroundStyle(DP.text)
            }
            // What the agent sent outside went with these files (outbound attachments).
            if message.outbound != nil, !message.files.isEmpty {
                AttachmentGrid(files: message.files, agentId: message.files.first?.conversationId ?? "", outbound: true)
            }
            if blocked {}
            else if open, let t = message.text, !t.isEmpty {
                ChatMarkdown(text: t, typed: true, size: 14)
            } else if let t = message.text, !t.isEmpty {
                Text(CardText.preview(CardText.instruction(t))).font(.system(size: 13)).foregroundStyle(DP.text2).lineLimit(1)
                    .frame(minHeight: 18)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.45), lineWidth: 1))
        .overlay { if found { RoundedRectangle(cornerRadius: 16, style: .continuous).inset(by: -1).stroke(DP.accentBlue, lineWidth: 2).allowsHitTesting(false) } }
        .contentShape(Rectangle())
        .onTapGesture { if blocked { openReport(message) } else { withAnimation(.snappy) { open.toggle() } } }
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(blocked ? "" : open ? L.t("已展開", "open") : L.t("已收合", "folded"))
        .accessibilityIdentifier(blocked ? "card.blocked" : "card")
        .padding(.horizontal, 64)
        .frame(maxWidth: .infinity)
    }
}

/// A plain line in the middle (f7-messages-title): a restart, a note.
struct SystemLine: View {
    let message: Message
    var body: some View {
        Text(message.text ?? message.notice ?? "")
            .font(.system(size: 12)).foregroundStyle(DP.text2).multilineTextAlignment(.center)
            .padding(.horizontal, 32).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
    }
}

/// The login notice (ClaudeLoginCard.vue in R3; here what it says).
/// The one Claude sign-in of the machine (js/claudeLogin.js): read while a card shows it
/// and it is under way, every 1.5 s.
@MainActor @Observable final class ClaudeLoginFlow {
    static let shared = ClaudeLoginFlow()
    var status = "idle"
    var url: String?
    var error = ""
    private var viewers = 0
    private var poll: Task<Void, Never>?

    static func live(_ s: String) -> Bool { ["starting", "waiting", "checking"].contains(s) }

    func watch(_ app: AppState) { viewers += 1; Task { await read(app) } }
    func unwatch() { viewers = max(0, viewers - 1); if viewers == 0 { poll?.cancel(); poll = nil } }

    func read(_ app: AppState) async {
        if let v = try? await app.client.call("GET", "claude-login") { take(v) }
        schedule(app)
    }
    func post(_ app: AppState, _ action: String, _ body: [String: Any]? = nil) async throws {
        take(try await app.client.call("POST", "claude-login/" + action, json: body.map { JSONBody($0) }))
        schedule(app)
    }
    private func take(_ v: JSONValue) {
        status = v["status"]?.string ?? "idle"; url = v["url"]?.string; error = v["error"]?.string ?? ""
    }
    private func schedule(_ app: AppState) {
        poll?.cancel(); poll = nil
        guard viewers > 0, Self.live(status) else { return }
        poll = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await self?.read(app)
        }
    }
}

/// ClaudeLoginCard.vue: when Claude's sign-in is gone, an admin signs it in again from the
/// chat (登入 → the login page → paste the code), then may send the unfinished turn again.
struct LoginNoticeCard: View {
    @Environment(AppState.self) private var app
    @Environment(\.openURL) private var openURL
    /// The sign-in page the server gives: opened only over https.
    private var signInURL: URL? { flow.url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil } }
    let message: Message
    var conversationId: String = ""
    @State private var flow = ClaudeLoginFlow.shared
    @State private var code = ""
    @State private var busy = false
    @State private var error = ""
    @State private var resent = false

    private var admin: Bool { app.user?.isAdmin == true }
    private var done: Bool { message.login == "done" }
    private var state: String { done ? "done" : admin && ClaudeLoginFlow.live(flow.status) ? flow.status : "ask" }
    private var resendable: Bool { !resent && !(message.retryOf ?? []).isEmpty }
    private var tint: Color { done ? DP.green : DP.orange }
    private var name: String {
        done ? L.t("已重新登入 Claude", "Signed in to Claude again") : message.failed == true ? L.t("Claude 需要重新登入", "Claude needs signing in again") : L.t("Claude 登入", "Claude sign-in")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                F7(done ? "checkmark_circle" : "lock", size: 15)
                Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(ISO.bubble(message.at)).fontWeight(.regular).foregroundStyle(DP.text2)
            }
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
            switch state {
            case "done":
                Text(resendable ? L.t("登入完成，剛才沒完成的訊息可以重送。", "Signed in. The unfinished message can be sent again.") : L.t("登入完成。", "Signed in.")).font(.system(size: 14))
                errorLine
                if resendable { action(L.t("重送剛才的訊息", "Send that message again")) { try await resend() } }
            case "starting", "checking":
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(state == "starting" ? L.t("正在準備登入網頁…", "Getting the sign-in page ready…") : L.t("正在確認代碼…", "Checking the code…")) }.font(.system(size: 14))
                cancelButton
            case "waiting":
                step(L.t("第一步：到登入網頁登入，完成後複製代碼", "Step 1: sign in on the sign-in page, then copy the code"))
                action(L.t("開啟登入網頁", "Open the sign-in page")) { if let u = signInURL { openURL(u) } }
                    .disabled(signInURL == nil)
                step(L.t("第二步：把代碼貼在這裡", "Step 2: paste the code here"))
                HStack(spacing: 8) {
                    TextField(L.t("貼上代碼", "Paste the code"), text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.send)
                        .font(.system(size: 16)).padding(.horizontal, 10).frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: 10).stroke(DP.text3, lineWidth: 1))
                        .onSubmit { submit() }
                        .accessibilityIdentifier("login.code")
                    Button(L.t("送出", "Send")) { submit() }
                        .font(.system(size: 15, weight: .semibold)).padding(.horizontal, 14).frame(height: 36)
                        .background(Capsule().fill(DP.accent)).foregroundStyle(DP.onAccent)
                        .buttonStyle(.plain).disabled(busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                errorLine
                cancelButton
            default:
                Text(message.failed == true ? L.t("Claude 的登入已失效，這一輪沒有完成。", "Claude's login has expired, so this turn did not finish.") : L.t("按下登入後，照卡片的步驟完成。", "Press Sign in, then follow the steps here.")).font(.system(size: 14))
                Text(admin ? L.t("這台電腦的 agent 共用同一個登入。", "This computer's agents share one login.") : L.t("請管理員重新登入。", "Ask an admin to sign in again.")).font(.system(size: 12)).foregroundStyle(DP.text2)
                errorLine
                if admin { action(L.t("登入", "Sign in")) { try await flow.post(app, "start") }.accessibilityIdentifier("login.start") }
            }
        }
        .foregroundStyle(DP.text)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.45), lineWidth: 1))
        .padding(.horizontal, 64)
        .frame(maxWidth: .infinity)
        .onAppear { if admin && !done { flow.watch(app) } }
        .onDisappear { if admin && !done { flow.unwatch() } }
    }

    @ViewBuilder private var errorLine: some View {
        let e = error.isEmpty ? flow.error : error
        if !e.isEmpty { Text(e).font(.system(size: 13)).foregroundStyle(DP.red) }
    }
    private func step(_ t: String) -> some View { Text(t).font(.system(size: 13)).foregroundStyle(DP.text2).padding(.top, 4) }
    private var cancelButton: some View {
        Button(L.t("取消", "Cancel")) { run { try await flow.post(app, "cancel"); code = "" } }
            .font(.system(size: 15)).foregroundStyle(DP.text2).frame(maxWidth: .infinity).frame(height: 34)
            .buttonStyle(.plain).disabled(busy)
    }
    private func action(_ label: String, _ work: @escaping () async throws -> Void) -> some View {
        Button { run(work) } label: {
            Text(label).font(.system(size: 15, weight: .semibold)).foregroundStyle(DP.onAccent)
                .frame(maxWidth: .infinity).frame(height: 36).background(Capsule().fill(DP.accent))
        }
        .buttonStyle(.plain).disabled(busy).opacity(busy ? 0.5 : 1).padding(.top, 4)
    }
    private func run(_ work: @escaping () async throws -> Void) {
        busy = true; error = ""
        Task { do { try await work() } catch { self.error = errorText(error) }; busy = false }
    }
    /// Good for one sign-in: cleared as soon as it is sent.
    private func submit() {
        let v = code; guard !v.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        code = ""
        run { try await flow.post(app, "code", ["code": v]) }
    }
    private func resend() async throws {
        _ = try await app.client.call("POST", "conversations/\(conversationId)/login-resend", json: JSONBody(["card": message.id]))
        resent = true
    }
}

/// What a card says under its title (MessageList.vue scheduleResult, peerOutLine).
enum CardText {
    static func peerOutStatus(_ s: String?) -> String {
        switch s {
        case "queued": return L.t("排隊中", "Queued")
        case "draft": return L.t("草稿，等你送出", "Draft, waiting for you to send")
        case "delivered": return L.t("已送達", "Delivered")
        case "expired": return L.t("已過期", "Expired")
        case "refused": return L.t("被拒", "Refused")
        case "unsent": return L.t("未送出", "Not sent")
        default: return s ?? ""
        }
    }
    /// MessageList.vue preview: a folded card's one line, Markdown marks and list numbers gone.
    static func preview(_ text: String) -> String {
        var t = text
        for (p, w) in [("```[^\\n]*", ""), ("(?m)^[ \\t]*(#{1,6}|>|[-*+]|\\d+\\.)[ \\t]+", ""), ("\\*\\*|__|`", ""), ("\\s+", " ")] {
            t = t.replacingOccurrences(of: p, with: w, options: .regularExpression)
        }
        return String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    }
    /// A schedule's instruction without the script result after it.
    static func instruction(_ t: String) -> String { t.components(separatedBy: "\n\n腳本結果").first ?? t }
    static func result(_ m: Message) -> (title: String, summary: String)? {
        if m.notice == "blocked" { return nil }
        if let p = m.peerOut { return (peerOutStatus(p["status"]?.string), p["reason"]?.string ?? "") }
        // A script's result: its ```json block's title and summary.
        guard let t = m.text, let r = t.range(of: "```json\n([\\s\\S]*?)\n```", options: .regularExpression) else { return nil }
        let inner = t[r].dropFirst(8).dropLast(4)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [String: Any] else { return nil }
        func plain(_ v: Any?) -> String { if let s = v as? String { return s }; if let n = v as? NSNumber { return n.stringValue }; return "" }
        let title = String(plain(obj["title"]).prefix(120)), summary = String(plain(obj["summary"]).prefix(300))
        return title.isEmpty && summary.isEmpty ? nil : (title, summary)
    }
}

/// MessageList.vue withMentions / withOwner: an agent named with @ from the menu reads as a
/// tag that opens its chat (only a whole name, the longest first); an agent's @owner in a
/// group reads as @你.
enum MentionTags {
    /// New at each start: a link written in a message cannot pass for one of ours.
    static let key = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    static let scheme = "ccagent-mention-" + key
    /// A run of words in pieces, the tags with what they open.
    static func split(_ text: String, _ m: Message?) -> [(String, URL?)] {
        guard let m, text.contains("@"), m.mentionsOwner == true || m.mentions?.isEmpty == false else { return [(text, nil)] }
        var out: [(String, URL?)] = [(text, nil)]
        // The menu's tags are on the owner's messages, not on what agents write (withMentions).
        let list = m.role == "assistant" ? [] : (m.mentions ?? []).filter { ($0.id ?? "").count == 36 && !($0.title ?? "").isEmpty }
            .sorted { ($0.title ?? "").count > ($1.title ?? "").count }
        if !list.isEmpty {
            let alts = list.map { NSRegularExpression.escapedPattern(for: "@" + $0.title!) }.joined(separator: "|")
            out = cut(out, "(" + alts + ")(?![A-Za-z0-9_-])") { tag in
                let hit = list.first { "@" + $0.title! == tag }
                return (tag, "://" + (hit?.group == true ? "group" : "agent") + "/" + (hit?.id ?? ""))
            }
        }
        if m.mentionsOwner == true {
            out = cut(out, "(?i)(?<![A-Za-z0-9_@.])@(owner|你)(?![A-Za-z0-9_.-])") { _ in ("@" + L.t("你", "you"), "://owner") }
        }
        return out
    }
    /// Outside a group @owner does nothing, yet some agents open their own chat with it out of
    /// habit; the leading tag is left out of the bubble (MessageList.vue dropOwnerTag).
    static func dropOwnerTag(_ text: String) -> String {
        text.replacingOccurrences(of: "^\\s*@owner(?![A-Za-z0-9_.-])[ \\t]*[,，:：]?[ \\t]*", with: "", options: [.regularExpression, .caseInsensitive])
    }
    private static func cut(_ pieces: [(String, URL?)], _ pattern: String, _ tag: (String) -> (String, String)) -> [(String, URL?)] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return pieces }
        return pieces.flatMap { piece -> [(String, URL?)] in
            if piece.1 != nil { return [piece] }
            let ns = piece.0 as NSString
            var out: [(String, URL?)] = [], at = 0
            for r in re.matches(in: piece.0, range: NSRange(location: 0, length: ns.length)) {
                let (s, rest) = tag(ns.substring(with: r.range))
                if r.range.location > at { out.append((ns.substring(with: NSRange(location: at, length: r.range.location - at)), nil)) }
                out.append((s, URL(string: scheme + rest)))
                at = r.range.location + r.range.length
            }
            if at < ns.length { out.append((ns.substring(from: at), nil)) }
            return out
        }
    }
}

extension Message {
    static func placeholder(_ m: Message, text: String) -> Message {
        var c = m
        c.text = text
        return c
    }
}

/// The agent's typing bubble (TypingBubbles): three dots and what it is doing, with a stop.
struct TypingBubble: View {
    let avatar: String?
    var text: String = ""
    /// What the agent last said in its terminal this turn (progress.note), above the line.
    var note: String = ""
    var canStop = false
    var stopping = false
    var stop: () -> Void = {}
    @State private var width: CGFloat = 0

    var body: some View {
        // TypingBubbles draws no avatar: the bubble starts 6 past the list's edge, its two
        // round tail dots in front (Framework7 .message-typing).
        HStack(alignment: .bottom, spacing: 0) {
            FitContent { HStack(spacing: 8) {
                TimelineView(.animation) { t in
                    let s = t.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 4) {
                        ForEach(0..<3) { i in
                            Circle().fill(DP.text).frame(width: 9, height: 9).opacity(Self.dot(s - Double(i) * 0.15))
                        }
                    }
                }
                if !text.isEmpty || !note.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        if !note.isEmpty { Text(note).font(.system(size: 14)).lineSpacing(3.6).padding(.vertical, 1.8).foregroundStyle(DP.text).lineLimit(4) }
                        if !text.isEmpty { Text(text).font(.system(size: 13)).lineSpacing(1.4).padding(.vertical, 0.7).foregroundStyle(DP.text2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if canStop {
                    Button(action: stop) {
                        F7(stopping ? "hourglass" : "stop_fill", size: 10)
                            .frame(width: 24, height: 24).background(Circle().fill(DP.text.opacity(0.16))).foregroundStyle(DP.text)
                    }
                    .buttonStyle(.plain).disabled(stopping)
                    .accessibilityLabel(L.t("中斷這一輪", "Interrupt this reply"))
                }
            } }
            .frame(minHeight: 17)
            .padding(.vertical, 14).padding(.horizontal, 20)
            .background(RoundedRectangle(cornerRadius: 16).fill(DP.agentBubble))
            .background(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    Circle().fill(DP.agentBubble).frame(width: 11, height: 11).offset(x: -2)
                    Circle().fill(DP.agentBubble).frame(width: 6, height: 6).offset(x: -7, y: 4)
                }
            }
            .padding(.leading, 6)
            // At most 90 % of the list's width, as an answer.
            Spacer(minLength: max(16, (width - 32) * 0.1))
        }
        .padding(.horizontal, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L.t("Agent 正在回覆", "The agent is replying") + (text.isEmpty ? "" : "：" + text))
    }

    /// ios-message-typing-indicator: .35, down to .2 for the second quarter, back by the end of .9 s.
    private static func dot(_ t: Double) -> Double {
        let p = (t / 0.9).truncatingRemainder(dividingBy: 1)
        if p < 0.25 { return 0.35 - 0.15 * p / 0.25 }
        return p < 0.5 ? 0.2 : 0.2 + 0.15 * (p - 0.5) / 0.5
    }
}

struct PendingBubble: View {
    let pending: ConversationModel.PendingSend
    var retry: () -> Void
    var discard: () -> Void
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if !pending.text.isEmpty {
                Text(pending.text).font(.system(size: 17)).foregroundStyle(DP.userBubbleText)
                    .padding(.vertical, 14).padding(.horizontal, 20)
                    .background(BubbleShape(sent: true).fill(DP.userBubble))
                    .opacity(pending.failed == nil ? 0.7 : 1)
            }
            if !pending.attachments.isEmpty {
                Label("\(pending.attachments.count)", systemImage: "paperclip").font(.system(size: 13)).foregroundStyle(DP.text2)
            }
            if let f = pending.failed {
                Text(f).font(.system(size: 12)).foregroundStyle(DP.red)
                HStack(spacing: 6) {
                    Button(L.t("重送", "Retry"), action: retry).buttonStyle(TonalButton())
                    Button(L.t("捨棄", "Discard"), action: discard).buttonStyle(TonalButton(color: DP.red))
                }
            } else {
                HStack(spacing: 4) { ProgressView().controlSize(.mini); Text(L.t("傳送中", "Sending")) }
                    .font(.system(size: 11)).foregroundStyle(DP.text2).padding(.trailing, 14)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

// MARK: attachments

struct AttachmentGrid: View {
    @Environment(AppState.self) private var app
    let files: [Attachment]
    let agentId: String
    var sent = false
    /// Under a card of what went outside: names only.
    var outbound = false
    @State private var preview: PreviewFile?
    @State private var undrawn: Set<String> = []

    private func open(_ f: Attachment) {
        var p = PreviewFile(f, agentId: agentId)
        p.group = files.filter { $0.removed != true }.map { PreviewFile($0, agentId: agentId) }
        preview = p
    }

    var body: some View {
        // MessageList.vue: the pictures above (one at its own proportions, 200 high; more in a
        // grid of 240), then a chip for every file, the pictures' too, side by side while they fit.
        let pics = outbound ? [] : files.filter { $0.isPicture && $0.removed != true && !undrawn.contains($0.id) }
        VStack(alignment: sent ? .trailing : .leading, spacing: 8) {
            if pics.count == 1 {
                let f = pics[0], own = app.client.url("conversations/\(f.conversationId ?? agentId)/attachments/\(f.id)")
                // A HEIC as the server's JPEG, else itself; one nobody can draw keeps its chip alone.
                picture(f) {
                    SizedPicture(url: f.isHeic ? own.appendingPathComponent("picture") : own, fallback: f.isHeic ? own : nil) { if f.isHeic { undrawn.insert(f.id) } }
                }
            } else if pics.count > 1 {
                LazyVGrid(columns: [GridItem(.fixed(118), spacing: 4), GridItem(.fixed(118), spacing: 4)], spacing: 4) {
                    ForEach(pics.prefix(4)) { f in
                        picture(f) {
                            let own = app.client.url("conversations/\(f.conversationId ?? agentId)/attachments/\(f.id)")
                            AuthImage(url: f.ext == "svg" ? own : own.appendingPathComponent("thumb"), fallback: f.ext == "svg" ? nil : own, failed: { if f.isHeic { undrawn.insert(f.id) } }) { F7("photo", size: 20).foregroundStyle(DP.text2) }
                                .frame(width: 118, height: 118).clipped()
                        }
                        .background(DP.card)
                        .overlay { if f.id == pics[min(3, pics.count - 1)].id && pics.count > 4 { Text("+\(pics.count - 4)").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.45)).allowsHitTesting(false) } }
                    }
                }
                .frame(width: 240).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            FlowLayout(spacing: 8, trailing: sent) {
                ForEach(files) { f in AttachmentChip(file: f, agentId: agentId, nameOnly: outbound) { open(f) } }
            }
        }
        .attachmentPreview($preview)
    }

    private func picture<V: View>(_ f: Attachment, @ViewBuilder _ label: () -> V) -> some View {
        Button { open(f) } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(L.t("預覽", "Preview") + " " + (f.name ?? ""))
    }
}

/// One file under its message: its name opens it, the arrow saves it.
struct AttachmentChip: View {
    @Environment(AppState.self) private var app
    let file: Attachment
    let agentId: String
    var nameOnly = false
    let open: () -> Void

    var body: some View {
        if file.removed == true {
            HStack(spacing: 8) {
                F7("trash", size: 18)
                Text(L.t("已刪除的檔案：", "Deleted file: ") + (file.name ?? "")).font(.system(size: 14)).italic().frame(minHeight: 18.2)
            }
            .foregroundStyle(DP.text2)
            .padding(.vertical, 8).padding(.leading, 10).padding(.trailing, 10)
            .dpCard(24)
        } else {
            HStack(spacing: 8) {
                Button(action: open) {
                    HStack(spacing: 8) {
                        F7(icon, size: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(file.name ?? "").font(.system(size: 14)).multilineTextAlignment(.leading).frame(minHeight: 18.2)
                            if let s = file.size { Text(PreviewFile(id: "", name: "", size: s).sizeText).font(.system(size: 11.67)).foregroundStyle(DP.text2).frame(minHeight: 15.2) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel((file.name ?? "") + ", " + PreviewFile(id: "", name: "", size: file.size ?? 0).sizeText)
                if !nameOnly { Button { FileSaver.save(PreviewFile(file, agentId: agentId), app) } label: {
                    F7("arrow_down_circle", size: 22).foregroundStyle(DP.text2).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, 2).padding(.vertical, -4)
                .accessibilityLabel(L.t("下載", "Download") + " " + (file.name ?? "")) }
            }
            .foregroundStyle(DP.text)
            .padding(.vertical, 8).padding(.leading, 10).padding(.trailing, 8)
            .dpCard(24)
        }
    }

    private var icon: String {
        nameOnly ? "doc" : kindIcon
    }
    private var kindIcon: String {
        switch PreviewFile(id: "", name: file.name ?? "", size: 0).kind { case .audio: "music_note"; case .video: "film"; default: "doc" }
    }
}

/// .message-picture alone: 200 high, as wide as its proportions give (never past the room
/// there is), rounded 12; a grey tile while it loads, so the list does not move.
struct SizedPicture: View {
    @Environment(AppState.self) private var app
    let url: URL
    var fallback: URL? = nil
    var failed: () -> Void = {}
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                let w = 200 * image.size.width / max(1, image.size.height)
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(minWidth: 0, maxWidth: w).frame(height: 200).clipped()
            } else {
                Color.clear.frame(width: 200, height: 200)
            }
        }
        .background(DP.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: url) {
            for u in [url, fallback].compactMap({ $0 }) {
                if let i = await ImageCache.load(u, app) { image = i; return }
                if Task.isCancelled { return }
            }
            failed()
        }
    }
}

// MARK: cards that ask

struct PermissionCard: View {
    let request: PermissionRequest
    var answer: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L.t("要允許這個動作嗎？", "Allow this action?"), systemImage: "hand.raised").font(.system(size: 13, weight: .semibold)).foregroundStyle(DP.orange)
            if let t = request.tool_name { Text(t).font(.system(size: 15, weight: .semibold, design: .monospaced)) }
            if let d = request.description, !d.isEmpty { Text(d).font(.system(size: 14)) }
            if let p = request.input_preview, !p.isEmpty {
                ScrollView(.horizontal) { Text(p).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
                    .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(DP.text.opacity(0.08)))
            }
            if let e = request.expiresAt { Text(L.t("期限 ", "Expires ") + Date(timeIntervalSince1970: e / 1000).formatted(date: .omitted, time: .shortened)).font(.system(size: 12)).foregroundStyle(DP.text2) }
            HStack(spacing: 8) {
                Button(L.t("允許", "Allow")) { answer(true) }.buttonStyle(TonalButton(color: DP.green))
                Button(L.t("拒絕", "Deny")) { answer(false) }.buttonStyle(TonalButton(color: DP.red))
            }
        }
        .askCard(DP.orange)
    }
}

/// TerminalPromptCard.vue: what the terminal asks, its numbered choices, Esc.
struct TerminalChoiceCard: View {
    let prompt: TerminalPrompt
    /// An answer is on its way.
    var busy = false
    var choose: (Int?) async -> Void
    /// Set when the chat can show its Claude terminal (TerminalPromptCard.vue canOpen).
    var openTerminal: (() -> Void)? = nil
    private func go(_ i: Int?) { Task { await choose(i) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(prompt.title ?? L.t("終端機在等你選擇", "The terminal is waiting for your choice"), systemImage: "terminal").font(.system(size: 13, weight: .semibold)).foregroundStyle(DP.orange)
            if let b = prompt.body, !b.isEmpty { Text(b).font(.system(size: 14)) }
            ForEach(Array((prompt.options ?? []).enumerated()), id: \.offset) { i, o in
                Button { go(i) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(i + 1). " + (o.label ?? "")).font(.system(size: 15))
                        if let d = o.detail, !d.isEmpty { Text(d).font(.system(size: 12)).foregroundStyle(DP.text2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(prompt.selected == i ? DP.text.opacity(0.16) : DP.text.opacity(0.07)))
                    .foregroundStyle(DP.text)
                }
                .buttonStyle(.plain).disabled(busy)
            }
            HStack(spacing: 10) {
                Button(L.t("取消（Esc）", "Cancel (Esc)")) { go(nil) }.buttonStyle(TonalButton()).disabled(busy)
                if let openTerminal { Button(L.t("開啟終端機", "Open the terminal"), action: openTerminal).buttonStyle(TonalButton()) }
            }
        }
        .askCard(DP.orange)
    }
}

extension View {
    func askCard(_ c: Color) -> some View {
        padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(c.opacity(0.09)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(c.opacity(0.45)))
            .padding(.horizontal, 16)
    }
}
