import Foundation
import Observation

/// Messages on their way or not sent, per chat, while the app runs; emptied with the drafts.
@MainActor @Observable final class PendingSends {
    static let shared = PendingSends()
    var byId: [String: [ConversationModel.PendingSend]] = [:]
}

/// One agent's chat: the message window, sending, cards and long operations.
@MainActor @Observable
final class ConversationModel {
    let id: String
    var detail: AgentDetail?
    /// `version` counts its changes: what is made from them is made again only then.
    var messages: [Message] = [] { didSet { version &+= 1 } }
    @ObservationIgnored private(set) var version = 0
    var hasOlder = false
    var hasNewer = false
    var loadingOlder = false
    private(set) var loadingNewer = false
    /// The page showing: only then does a read mark what came as read.
    var onScreen = true
    var error: String?
    /// What went wrong with something just asked for (start, interrupt, a permission…): said in
    /// a dialog. A failed read is not: the next one follows by itself.
    var problem: String?
    var notice: String?
    /// A long operation in flight (start, restart, compact, rotate), with its label.
    var operation: String?
    /// The generation it began at: past it, the new session is on its way (agentActivity.js).
    private(set) var operationGeneration: Int?
    /// Kept outside the page: one that failed is still there on coming back (its words are nowhere else).
    var pending: [PendingSend] {
        get { PendingSends.shared.byId[id] ?? [] }
        set { PendingSends.shared.byId[id] = newValue.isEmpty ? nil : newValue }
    }
    var commands = SlashCommands()
    private var loadingCommands: Task<Void, Never>?
    var scrollTarget: String?
    private var opened = false
    /// The terminal menu whose answer is on its way (its key): one answer at a time, wherever its card shows.
    private(set) var choosing: String?
    /// The server the window shown came from: its messages, both its ends and the snapshots kept
    /// are that server's, and only it is asked for more of them or told what is pressed in them.
    @ObservationIgnored private var seenOn: APIClient?
    /// Before the first view of another server is used, what the one left gave starts again: its
    /// pages do not stay under the new one's, and none of its message ids is asked of the new
    /// one. What went wrong with something asked for in the window left goes with it (its
    /// question is not put over the new server's view), and so does what a server said before
    /// any view of it came (`heard`). What waits to be sent, and what is typed, is not this
    /// window's and is left alone.
    private func from(_ c: APIClient) {
        guard seenOn !== c else { return }
        if seenOn != nil || (heard != nil && heard !== c) {
            messages = []; hasOlder = false; hasNewer = false; scrollTarget = nil
            lastSnap = nil; pageLanded = 0; olderLanded = 0; error = nil; notice = nil; problem = nil
            commands = SlashCommands()
        }
        seenOn = c
    }
    /// The server whose view shows, nil before any has come: what is read off this window (its
    /// agent's diagnostics) is that server's, and whoever asks about it keeps this to say so.
    var shownFrom: APIClient? { seenOn }
    /// The server that last gave this chat a word (`error`, `notice`, `problem`) or its
    /// commands. It matters before any view has come: there is no window to start again then,
    /// but what one server said is not kept for another's view, nor beside another's words.
    @ObservationIgnored private var heard: APIClient?
    /// `c` is about to give a word, or its commands.
    private func hear(_ c: APIClient) {
        if seenOn == nil, let h = heard, h !== c { error = nil; notice = nil; problem = nil; commands = SlashCommands() }
        heard = c
    }
    /// What shows can be asked more of, or acted on, at this server: it came from it, or nothing has come yet.
    private func mine(_ c: APIClient) -> Bool { seenOn == nil || seenOn === c }

    struct PendingSend: Identifiable, Equatable {
        let id = UUID().uuidString
        let requestId: String
        let text: String
        let attachments: [UploadedFile]
        let replyTo: String?
        let mentions: [String]
        var failed: String?
        /// The address of the server whose window it was written in: it is sent there only (the
        /// message it replies to and its files are that server's).
        var origin: String? = nil
    }

    init(id: String) { self.id = id }

    var agent: Agent? { detail?.agent }

    // MARK: loading

    /// Two things are kept apart. Snapshots of the whole view (a load, an action's reply) are
    /// numbered as they are asked: one answered after a later one was used, or after a page
    /// was put in at either end, is older than what shows and is dropped, its error too. Where
    /// the reader is going (a jump, back to the latest) counts on its own: only the last asked
    /// is followed, and background reads never cancel it.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var used = 0
    @ObservationIgnored private var navs = 0
    private func ask() -> Int { asked += 1; return asked }
    /// Still news: nothing asked after it has been used.
    private func fresh(_ n: Int) -> Bool { n > used }
    private func take(_ n: Int) -> Bool { guard n > used else { return false }; used = n; return true }
    /// The window changed under the snapshots asked before the page was (`upTo`): none of them
    /// may cut it back. One asked while the page was on its way is newer and still counts.
    private func windowMoved(upTo n: Int) { used = max(used, n) }
    /// The last snapshot used, with its number: a newer-end page that reaches the end puts in
    /// what it carried that the page did not (it came while the reader was further up).
    @ObservationIgnored private var lastSnap: (n: Int, d: AgentDetail)?
    /// A read to catch up after a reply that could not be shown (a newer snapshot had been), or
    /// after an action: one at a time. `catchUpFrom` is the first snapshot number that covers
    /// what is owed; a read on its way that was asked before it is followed by one more.
    @ObservationIgnored private var catchingUp = false
    /// The snapshot count when a newer-end page last reached the end: a snapshot asked while it
    /// was on its way (after `windowMoved`) and answered after it landed is put in as one used
    /// during the page is, so a shorter one that came back later does not cut the page.
    @ObservationIgnored private var pageLanded = 0
    /// The same when a page of older messages last went in.
    @ObservationIgnored private var olderLanded = 0
    @ObservationIgnored private var catchUpFrom = 0
    @ObservationIgnored private var catchWaiters: [CheckedContinuation<Void, Never>] = []
    /// The server the catch-up now running reads, and which run it is: one asked for on another
    /// server is not answered by it.
    @ObservationIgnored private weak var catchingOn: APIClient?
    @ObservationIgnored private var catchRun = 0

    /// `via`: the server a catch-up began on; once another is chosen nothing is asked of it.
    func load(_ app: AppState, limit: Int = 30, via: APIClient? = nil) async {
        let c = via ?? app.client
        guard c === app.client else { return }
        var q: [String: String?] = ["limit": String(limit), "viewing": onScreen ? "1" : nil]
        if !opened || (seenOn != nil && seenOn !== c) { q["open"] = "1" }
        let n = ask()
        do {
            let d: AgentDetail = try await c.get("conversations/\(id)", query: q)
            // Another server chosen meanwhile: this chat's answer is the one left's.
            guard c === app.client, take(n) else { return }
            opened = true
            error = nil
            useSnapshot(n, d, app)
        } catch let e as APIError where e.isSignedOut {
            // Signed out on a server left since: the one chosen is not asked whether it still is.
            if c === app.client { app.sessionEnded() }
        } catch let e as APIError where e.code == "CATCHING" { if c === app.client, fresh(n) { hear(c); notice = L.t("正在讀取對話紀錄…", "Reading the transcript…") } }
        catch { if c === app.client, fresh(n) { hear(c); self.error = msg(error) } }
    }

    func jump(_ app: AppState, to messageId: String) async {
        // Already here: only scrolled to, so what is loaded stays (agent-chat.js showMessage).
        navs += 1
        let nav = navs
        // What shows is still another server's (this one's view has not come): the message asked
        // for is one of that window's, so it is not asked of this one. This server's own view is
        // read, and the message is gone to only if it is there.
        if let s = seenOn, s !== app.client {
            await catchUp(app)
            if nav == navs, seenOn === app.client, messages.contains(where: { $0.id == messageId }) { scrollTarget = messageId }
            return
        }
        if messages.contains(where: { $0.id == messageId }) { scrollTarget = messageId; return }
        let n = ask(), c = app.client
        do {
            let d: AgentDetail = try await c.get("conversations/\(id)", query: ["limit": "30", "around": messageId, "viewing": "1"])
            // Another jump, or back to the latest, asked since: that one is where the reader goes.
            // Another server chosen meanwhile: the page is the one left's, its error too.
            guard nav == navs, c === app.client else { return }
            // Asked for by the reader: used, whatever came meanwhile; reads asked before it are older.
            used = max(used, n)
            from(c)
            detail = d
            messages = d.messages
            hasOlder = d.hasOlder
            hasNewer = d.hasNewer
            scrollTarget = messageId
        } catch { if nav == navs, c === app.client { hear(c); self.error = msg(error) } }
    }

    /// Back to the newest, whatever was loaded (agent-chat.js toLatest).
    func toLatest(_ app: AppState) async {
        navs += 1
        let nav = navs
        guard hasNewer else { await catchUp(app); return }
        let n = ask(), c = app.client
        do {
            let d: AgentDetail = try await c.get("conversations/\(id)", query: ["limit": "30", "open": "1", "viewing": "1"])
            guard nav == navs, c === app.client else { return }
            used = max(used, n)
            from(c)
            hasNewer = false
            messages = []
            apply(d, mergeNewest: false)
        } catch { if nav == navs, c === app.client { fail(error, on: c) } }
    }

    /// A window of this many at most: every message held costs a little at each change, so the far
    /// end of what is being read is let go of and comes again when it is scrolled to.
    static let held = 90
    /// A page is put in a few at a time: thirty long ones at once hold the finger up.
    private static let step = 3
    /// Newer messages have just been put at the end: what is read does not move.
    var growing: Bool { grown > 0 }
    private var grown = 0
    /// When a page was last put in: the list moves what is read for a moment after that.
    @ObservationIgnored private var put = Date.distantPast
    /// Where a message is in the window, with the window's height; without a list nothing is asked.
    @ObservationIgnored var place: ((String) -> (frame: CGRect, window: CGFloat)?)?

    /// One page at a time, at either end: what is put in joins what is there.
    private var busy: Bool { loadingOlder || loadingNewer }

    func loadOlder(_ app: AppState) async {
        // The end asked from is this server's own: one of a server left is not asked of it.
        guard hasOlder, !busy, let first = messages.first, mine(app.client) else { return }
        let c = app.client
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let d: AgentDetail = try await c.get("conversations/\(id)", query: ["limit": "30", "before": first.id])
            // Another server chosen meanwhile: the page is the one left's.
            guard app.serves(c), mine(c) else { return }
            let known = Set(messages.map(\.id))
            var page = d.messages.filter { !known.contains($0.id) }, head = first.id
            while !page.isEmpty {
                // Another window meanwhile (a jump, back to the latest), or another server: what
                // is left of the page is not put in. Nor when the whole chat has been shown since:
                // nothing was before its first message, so what the page has was removed.
                guard app.serves(c), mine(c), hasOlder, messages.first?.id == head else { return }
                messages.insert(contentsOf: page.suffix(Self.step), at: 0); olderLanded = asked
                page.removeLast(min(Self.step, page.count))
                head = messages[0].id
                put = Date()
                // The first wait is over once these are laid out, the second lets the finger in between.
                for _ in 0..<3 where !page.isEmpty { try? await Task.sleep(for: .milliseconds(12)) }
            }
            guard app.serves(c), mine(c), hasOlder, messages.first?.id == head else { return }
            hasOlder = d.hasOlder
            // Only the older end moved: a read of the newest end asked before it still counts.
            settle()
        } catch { if c === app.client { self.error = msg(error) } }
    }

    /// Back at the bottom the pages read further up are let go of.
    func trim() {
        guard messages.count > Self.held, !hasNewer, !busy, scrollTarget == nil else { return }
        messages.removeFirst(messages.count - 60)
        hasOlder = true
    }

    /// Not more than `held`: the end further from what is read goes, if it is a screen away at least.
    func letGo() {
        let over = messages.count - Self.held
        guard over > 0, !busy, scrollTarget == nil, Date().timeIntervalSince(put) > 0.55 else { return }
        guard let place, let top = place(messages[over - 1].id), let end = place(messages[Self.held].id) else { return }
        let far = max(top.window, 800), above = -top.frame.maxY, below = end.frame.minY - end.window
        if below >= above, below > far {
            messages.removeLast(over)
            hasNewer = true
        } else if above > far {
            messages.removeFirst(over)
            hasOlder = true
        }
    }

    /// Once the list stands still; a later scroll asks again.
    private func settle() {
        Task { try? await Task.sleep(for: .milliseconds(600)); letGo() }
    }

    func loadNewer(_ app: AppState) async {
        guard hasNewer, !busy, let last = messages.last, mine(app.client) else { return }
        let before = asked, c = app.client
        loadingNewer = true
        defer { loadingNewer = false }
        do {
            let d: AgentDetail = try await c.get("conversations/\(id)", query: ["limit": "30", "after": last.id])
            guard app.serves(c), mine(c), hasNewer, messages.last?.id == last.id else { return }
            let known = Set(messages.map(\.id))
            var page = d.messages.filter { !known.contains($0.id) }, end = last.id
            grown += 1
            defer { Task { try? await Task.sleep(for: .milliseconds(600)); grown -= 1 } }
            while !page.isEmpty {
                guard app.serves(c), mine(c), hasNewer, messages.last?.id == end else { return }
                messages += page.prefix(Self.step)
                page.removeFirst(min(Self.step, page.count))
                end = messages[messages.count - 1].id
                put = Date()
                for _ in 0..<3 where !page.isEmpty { try? await Task.sleep(for: .milliseconds(12)) }
            }
            guard app.serves(c), mine(c), messages.last?.id == end else { return }
            hasNewer = d.hasNewer
            windowMoved(upTo: before)
            if !hasNewer { pageLanded = asked }
            dropShownPending()
            // At the end now: a snapshot used while the page was on its way may carry more.
            if !hasNewer, let s = lastSnap, s.n > before { putInAtEnd(s.d, app) }
            settle()
        } catch { if c === app.client { self.error = msg(error) } }
    }

    /// Keep older pages the reader already loaded; replace the newest window.
    /// A message on its way stays in `pending` until it shows: reading an old window, the
    /// snapshot that has it changes nothing on screen, so the pending one stays too.
    /// `crossed`: asked before an older page went in and answered after it. Where it starts with
    /// the same message as what shows, the page brought nothing it lacks.
    func apply(_ d: AgentDetail, mergeNewest: Bool, crossed: Bool = false) {
        detail = d
        defer { dropShownPending() }
        if hasNewer && mergeNewest { return } // reading an old window: leave it
        if d.complete, !crossed || messages.first?.id == d.messages.first?.id {
            // Every message of the chat: one held here from before it and not among them was
            // removed on the server, the first ones too.
            if messages != d.messages { messages = d.messages }
            hasOlder = false
            return
        }
        if let firstNew = d.messages.first, let at = messages.firstIndex(where: { $0.id == firstNew.id }) {
            // Read again and the same: nothing is drawn again.
            if !messages[at...].elementsEqual(d.messages) { messages.replaceSubrange(at..., with: d.messages) }
        } else if messages.isEmpty {
            messages = d.messages
            hasOlder = d.hasOlder
        } else if !d.messages.isEmpty {
            // The new window does not reach what we hold: start again from it. It did not say it
            // is the whole chat, so what was held is still asked for when scrolled to.
            messages = d.messages
            hasOlder = true
        }
    }

    /// A whole view taken as snapshot `n` (a read, or an action's reply): one asked while a
    /// newer-end page was on its way and answered after the page reached the end goes in only
    /// where it adds to the page, so a shorter one does not cut what the page put in.
    private func useSnapshot(_ n: Int, _ d: AgentDetail, _ app: AppState) {
        from(app.client)
        lastSnap = (n, d)
        if n <= pageLanded && !hasNewer { detail = d; putInAtEnd(d, app); return }
        let crossed = n <= olderLanded
        apply(d, mergeNewest: true, crossed: crossed)
        // The whole chat, without what the older page has just brought: which of the two is the
        // later cannot be told. The page stays, and the chat is read once more.
        guard crossed, d.complete, !hasNewer, messages.first?.id != d.messages.first?.id else { return }
        oweRead()
        let c = app.client
        Task { await runCatchUp(app, c) }
    }

    /// Messages sent from here that now show are no longer pending.
    private func dropShownPending() {
        let shown = Set(messages.compactMap(\.requestId))
        if pending.contains(where: { shown.contains($0.requestId) }) { pending.removeAll { shown.contains($0.requestId) } }
    }

    /// A snapshot used while a newer-end page was on its way, once the page reached the end.
    /// Its messages go in only where they add to the page: the same as the page from where they
    /// meet, nothing changes; the snapshot holding the page's and more is put in from there;
    /// otherwise (the page holds one the snapshot lacks: one came after it, or went before it)
    /// which is the later cannot be told, so the chat is read once more; the page stays until then.
    private func putInAtEnd(_ d: AgentDetail, _ app: AppState) {
        let theirs = Set(d.messages.map(\.id))
        // A snapshot of the whole chat meets the page at its very start.
        let meet = d.complete ? 0 : d.messages.first.flatMap { f in messages.firstIndex { $0.id == f.id } }
        // Shown whole, nothing is before it: an older page still on its way has nothing to add.
        if let at = meet, messages[at...].elementsEqual(d.messages) { if d.complete { hasOlder = false }; dropShownPending(); return }
        if let at = meet, !messages[at...].contains(where: { !theirs.contains($0.id) }) {
            messages.replaceSubrange(at..., with: d.messages)
            if d.complete { hasOlder = false }
            dropShownPending()
            return
        }
        oweRead()
        let c = app.client
        Task { await runCatchUp(app, c) }
    }

    /// Read once more after an action (or a reply that could not be shown), so what shows is not
    /// left behind it. Reads asked for at once are one read; one asked while a read is on its way
    /// that began before is followed by another.
    /// The reads stay with the server they were owed by (`c`): once another is chosen the
    /// catch-up ends, and everyone waiting on it goes on.
    func catchUp(_ app: AppState) async { oweRead(); await runCatchUp(app, app.client) }
    private func oweRead() { catchUpFrom = max(catchUpFrom, asked + 1) }
    private func runCatchUp(_ app: AppState, _ c: APIClient) async {
        // Owed by a server left since it was asked for: nothing is read, and a read now on its
        // way for the one chosen is left alone.
        guard c === app.client else { return }
        // Reads asked for at once on one server are one read.
        if catchingUp, catchingOn === c { await withCheckedContinuation { catchWaiters.append($0) }; return }
        // A read still out on a server left answers nobody here: those who waited on it go on,
        // and this server's own read is made (the one left ends by itself, shown nowhere).
        let left = catchWaiters; catchWaiters = []
        for w in left { w.resume() }
        catchRun += 1
        let run = catchRun
        catchingUp = true; catchingOn = c
        var covered = false
        while !covered, c === app.client, run == catchRun {
            let n = asked + 1
            await load(app, via: c)
            covered = catchUpFrom <= n
        }
        guard run == catchRun else { return }
        catchingUp = false; catchingOn = nil
        let w = catchWaiters; catchWaiters = []
        for c in w { c.resume() }
    }

    /// A request whose answer is the whole view (a profile saved or applied, the picture
    /// changed): numbered before it is sent, so an answer that comes after a newer read was
    /// shown does not take the page back, and the chat is read once more instead (as an
    /// action's is). `belongs`: whether this answer is for this chat at all.
    func viewReply(_ app: AppState, belongs: (JSONValue) -> Bool = { _ in true }, _ request: () async throws -> JSONValue) async throws -> JSONValue {
        let n = ask(), c = app.client
        let v = try await request()
        // Only a whole view takes its number's place (an answer that is not one leaves reads alone);
        // one from a server left since neither shows nor has this chat read on the new one.
        if c === app.client, belongs(v), whole(v) != nil { applyReply(app, v, asked: n) }
        return v
    }

    /// A whole view handed in from outside with no request of this model's behind it: numbered
    /// as it comes. A reply to a request goes through viewReply, numbered before it was sent.
    func applyAgentReply(_ app: AppState, _ v: JSONValue) {
        guard let d = whole(v) else { return }
        let n = ask(); _ = take(n); from(app.client); lastSnap = (n, d)
        apply(d, mergeNewest: true)
    }
    /// A whole view of this chat: its own id, with its messages. An answer that carries less (a
    /// part of the agent, which would read as a chat with no messages) or is another chat's is
    /// not one: it is not shown, and what shows stays until the next read.
    private func whole(_ v: JSONValue) -> AgentDetail? {
        guard v["id"]?.string == id, v["messages"]?.array != nil else { return nil }
        return Self.detail(of: v)
    }
    private static func detail(of v: JSONValue) -> AgentDetail? {
        guard let data = try? JSONEncoder().encode(v) else { return nil }
        return try? JSONDecoder().decode(AgentDetail.self, from: data)
    }
    /// An answer that carries the whole view, asked as snapshot `n`: shown only if nothing newer
    /// has been. When a newer one was, that one may have been read before this action took
    /// effect: the chat is read once more (unless a read is already on its way), so what shows
    /// is not left behind the action.
    @discardableResult
    private func applyReply(_ app: AppState, _ v: JSONValue, asked n: Int) -> Bool {
        if take(n) {
            if let d = whole(v) { useSnapshot(n, d, app) }
            return true
        }
        oweRead()
        let c = app.client
        Task { await runCatchUp(app, c) }
        return false
    }

    // MARK: sending

    func send(_ app: AppState, text: String, attachments: [UploadedFile], replyTo: String?, mentions: [String]) async {
        let p = PendingSend(requestId: UUID().uuidString.lowercased(), text: text, attachments: attachments, replyTo: replyTo, mentions: mentions,
                            origin: (seenOn ?? app.client).config.origin)
        pending.append(p)
        await deliver(app, p)
    }

    func retry(_ app: AppState, _ p: PendingSend) async {
        guard let i = pending.firstIndex(of: p) else { return }
        pending[i].failed = nil
        await deliver(app, pending[i])
    }

    func discard(_ p: PendingSend) { pending.removeAll { $0.id == p.id } }

    private func deliver(_ app: AppState, _ p: PendingSend) async {
        var body: [String: Any] = ["text": p.text, "requestId": p.requestId]
        if !p.attachments.isEmpty { body["attachmentIds"] = p.attachments.map(\.id) }
        if let r = p.replyTo { body["replyTo"] = r }
        if !p.mentions.isEmpty { body["mentions"] = p.mentions }
        let c = app.client
        // Written in another server's window: not sent to this one. It stays, marked, with its words.
        guard p.origin == nil || p.origin == c.config.origin else {
            if let i = pending.firstIndex(where: { $0.id == p.id }) { pending[i].failed = L.t("這則訊息是在另一台伺服器的對話裡寫的，沒有送出。", "Written in a chat on another server; not sent.") }
            return
        }
        do {
            _ = try await c.call("POST", "conversations/\(id)/messages", json: JSONBody(body))
            // Delivered to a server left since: the chat there is not read on the one chosen.
            if c === app.client { await toLatest(app) }
        } catch {
            if let i = pending.firstIndex(where: { $0.id == p.id }) { pending[i].failed = msg(error) }
        }
    }

    // MARK: actions

    /// A short action whose reply is the full view. It is pressed in what shows: with another
    /// server's window still showing, nothing is sent to the one chosen.
    /// `once`: sent one time only, whatever the server answers (a 429 with a wait included):
    /// sending it again is for the person to ask.
    @discardableResult
    func action(_ app: AppState, _ name: String, _ body: JSONBody = [:], once: Bool = false) async -> Bool {
        let c = app.client
        guard mine(c) else { return false }
        let n = ask()
        do {
            let v = try await c.call("POST", "conversations/\(id)/\(name)", json: body, retries: once ? 0 : 1)
            // Another server chosen meanwhile: the answer is the one left's; nothing is shown or read.
            guard c === app.client else { return false }
            // Done either way; its view of the chat is shown only if no newer one has been.
            applyReply(app, v, asked: n)
            if let w = v["warning"]?.string { hear(c); notice = w }
            return true
        } catch { if c === app.client { fail(error, on: c) }; return false }
    }

    /// The newest message shown that a busy agent has not read yet (MessageList.vue lastWaiting), nil
    /// when none waits or the server does not say.
    var waitingId: String? {
        let ids = Set((detail?.raw["waitingNow"]?.array ?? []).compactMap(\.string))
        return ids.isEmpty ? nil : messages.last { ids.contains($0.id) }?.id
    }
    /// 立即送出 is on its way, or its messages still show as waiting a moment after.
    private(set) var sendingNow = false

    /// Everything that waits is read at once (MessageList.vue sendNow): asked once, never again by itself.
    func sendNow(_ app: AppState) async {
        let c = app.client
        guard !sendingNow, app.user?.isAdmin == true, waitingId != nil, seenOn === c else { return }
        sendingNow = true
        defer { sendingNow = false }
        // The server's view after it may still list them: what follows is read, not sent, again.
        if await action(app, "send-now", once: true) { try? await Task.sleep(for: .milliseconds(2500)) }
        if c === app.client, waitingId != nil { await catchUp(app) }
    }

    func interrupt(_ app: AppState) async { await action(app, "interrupt") }

    /// Start, restart, compact or hand over, then wait until ready (agentOperation.js settleOperation).
    func operate(_ app: AppState, _ kind: String, body: JSONBody = [:]) async {
        guard operation == nil, mine(app.client) else { return }
        operation = kind
        operationGeneration = agent?.generation
        defer { operation = nil; operationGeneration = nil }
        let until = Date().addingTimeInterval(120), c = app.client
        do {
            var n = ask()
            var v = try await c.call("POST", "conversations/\(id)/\(kind)", json: body)
            // The last view shown came from a read of the chat itself: nothing more to read after.
            var readAndShown = false
            while true {
                // Another server chosen meanwhile: the wait is over, nothing of the one left is shown.
                guard c === app.client else { return }
                // The wait follows this answer's agent; the chat shows it only if nothing newer came.
                let shown = applyReply(app, v, asked: n)
                readAndShown = readAndShown && shown
                let a = Self.detail(of: v)?.agent ?? detail?.agent
                if let ph = a?.phase, ["error", "stopped", "awaiting-workspace", "awaiting-confirmation"].contains(ph) {
                    throw APIError(status: 0, message: (a?.lastError?.isEmpty == false ? a!.lastError! : L.t("Agent 尚未就緒，請稍後重新確認。", "The agent is not ready. Please try again shortly.")), code: nil, retryAfter: nil, body: nil)
                }
                if a?.phase == "ready", a?.connected == true, a?.pendingRotation != true, a?.compacting != true {
                    if let e = a?.lastError, !e.isEmpty { hear(c); notice = e }
                    break
                }
                if Date() > until { throw APIError(status: 0, message: L.t("操作等待逾時，請查看此 Agent 狀態後再操作。", "Operation wait timed out. Check this agent before trying again."), code: nil, retryAfter: nil, body: nil) }
                try await Task.sleep(for: .milliseconds(700))
                n = ask()
                guard c === app.client else { return }
                v = try await c.get("conversations/\(id)", query: ["limit": "30"], as: JSONValue.self, timeout: 15)
                readAndShown = true
            }
            if !readAndShown, c === app.client { await catchUp(app) }
        } catch { if c === app.client { fail(error, on: c) } }
    }

    /// Asked for and answered at once: the counts come with the answer, whatever the agent is
    /// doing (agent-chat.js importHistory).
    func importHistory(_ app: AppState) async {
        guard mine(app.client) else { return }
        let n = ask(), c = app.client
        do {
            let v = try await c.call("POST", "conversations/\(id)/import-history")
            guard c === app.client else { return }
            applyReply(app, v, asked: n)
            let added = v["imported"]?["added"]?.int ?? 0, removed = v["imported"]?["removed"]?.int ?? 0
            let parts = [added > 0 ? L.t("已補上 session 裡的對話", "Earlier turns added") + "（\(added)）" : nil, removed > 0 ? L.t("已移除不是對話的內容", "Start-up notes removed") + "（\(removed)）" : nil].compactMap { $0 }
            app.say(parts.isEmpty ? L.t("沒有可補的對話", "Nothing to add") : parts.joined(separator: "，"))
            await catchUp(app)
        } catch { if c === app.client { fail(error, on: c) } }
    }

    func stop(_ app: AppState) async { let c = app.client; await action(app, "stop"); if c === app.client { await catchUp(app) } }

    func answerPermission(_ app: AppState, _ p: PermissionRequest, allow: Bool) async {
        await action(app, "permission", ["request_id": p.request_id ?? "", "generation": p.generation ?? 0, "behavior": allow ? "allow" : "deny"])
    }

    /// Only for the menu showing, on the server it came from: a card drawn before another took its
    /// place sends nothing.
    func chooseTerminal(_ app: AppState, key: String, index: Int?) async {
        guard choosing != key, agent?.terminalPrompt?.key == key, seenOn === app.client else { return }
        choosing = key
        defer { if choosing == key { choosing = nil } }
        if let index { await action(app, "terminal-choice", ["key": key, "index": index], once: true) }
        else { await action(app, "terminal-choice", ["key": key, "cancel": true], once: true) }
    }

    func peerDraft(_ app: AppState, messageId: String, send: Bool) async {
        let c = app.client
        // The draft is one of the window's messages: asked only of the server it came from.
        guard mine(c) else { return }
        do { _ = try await c.call("POST", "conversations/\(id)/peer-draft/\(messageId)", json: ["send": send]); await load(app, via: c) }
        catch { if c === app.client { fail(error, on: c) } }
    }

    /// nil when it did not run; else whether it opens a card in the chat (/login) rather than the terminal.
    func runCommand(_ app: AppState, _ command: String) async -> Bool? {
        guard mine(app.client) else { return nil }
        let n = ask(), c = app.client
        do {
            let v = try await c.call("POST", "conversations/\(id)/command", json: ["command": command])
            // Another server chosen meanwhile: the answer is the one left's; nothing is shown or read.
            guard c === app.client else { return nil }
            applyReply(app, v, asked: n)
            await toLatest(app)
            let card = v["command"]?["card"]
            return card.map { $0.bool ?? !$0.isNull } ?? false
        } catch { if c === app.client { fail(error, on: c) }; return nil }
    }

    func loadCommands(_ app: AppState) async {
        if commands.fresh { return }
        if let t = loadingCommands { await t.value; return }
        let t = Task {
            let c = app.client
            // Another server chosen meanwhile: the list is the one left's.
            if let r: CommandsReply = try? await c.get("conversations/\(id)/commands"), c === app.client { hear(c); commands = SlashCommands(items: r.all, lists: r.lists, at: Date()) }
        }
        loadingCommands = t
        await t.value
        loadingCommands = nil
    }

    func checklist(_ app: AppState, _ body: JSONBody) async { await action(app, "checklist", body) }
    /// `c`: the server that refused.
    func fail(_ e: Error, on c: APIClient) {
        if (e as? APIError)?.isSignedOut == true || e is CancellationError { return }
        hear(c)
        error = msg(e); problem = msg(e)
    }

    /// The text is read off the view that shows, so it goes to the server that view came from
    /// and to no other. `asked`: the server whose view showed when the report was asked for
    /// (nil: what shows now). It is sent only while that view still shows and that server is
    /// the one in use: asked in a window left since, nothing is sent, neither to the server
    /// chosen (the data is not its own) nor to the one left (the person is no longer there).
    /// It is sent one time only, whatever the server answers (a 429 with a wait included): a
    /// second sending by itself could leave after the person has gone. An answer that comes
    /// after the window changed says nothing here, done or failed: true is a report sent whose
    /// window still shows.
    func sendDiagnostics(_ app: AppState, text: String, asked: APIClient? = nil) async -> Bool {
        guard let c = asked ?? seenOn, c === seenOn, app.serves(c) else { return false }
        // What a first request waits for before it leaves (the server's token) is waited for
        // here, and the window is looked at once more after it: the request then leaves
        // without waiting for anything (`waits: false`).
        await c.ensureCSRF()
        guard c === seenOn, app.serves(c) else { return false }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        do {
            _ = try await c.call("POST", "diagnostic-reports", json: ["conversationId": id, "text": text, "build": "ios-" + build], retries: 0, waits: false)
            guard c === seenOn, c === app.client else { return false }
            notice = L.t("已送出診斷報告", "Diagnostic report sent")
            return true
        } catch {
            if c === seenOn, c === app.client { self.error = msg(error) }
            return false
        }
    }

    func msg(_ e: Error) -> String { (e as? APIError)?.message ?? e.localizedDescription }
}
